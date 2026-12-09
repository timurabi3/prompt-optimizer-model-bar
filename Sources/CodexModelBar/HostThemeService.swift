import AppKit
import SQLite3
import CodexModelBarCore

/// Permission-free service that continuously tracks each supported desktop app's light/dark theme
/// from its own configuration files and macOS system appearance, without needing Screen Recording access.
final class HostThemeService {
    var onThemeChange: ((TargetHostApp, HostThemeProfile) -> Void)?

    private var profiles: [TargetHostApp: HostThemeProfile] = [:]
    private var mtimes: [String: Date] = [:]
    private var lastSystemIsDark: Bool?
    private var lastOverride: ThemeOverridePreference?
    private var refreshTimer: Timer?
    private var themeObserver: NSObjectProtocol?

    private let home = FileManager.default.homeDirectoryForCurrentUser

    private var claudeConfigURL: URL {
        home.appendingPathComponent("Library/Application Support/Claude/config.json")
    }

    private var codexConfigURL: URL {
        home.appendingPathComponent(".codex/config.toml")
    }

    /// Each Antigravity app keeps its own VS Code profile; the IDE's is read first for the IDE and the app's first for the app.
    private func antigravityProfileDirectories(for host: TargetHostApp) -> [String] {
        host == .antigravity ? ["Antigravity", "Antigravity IDE"] : ["Antigravity IDE", "Antigravity"]
    }

    private func antigravityVSCDBURLs(for host: TargetHostApp) -> [URL] {
        antigravityProfileDirectories(for: host).map {
            home.appendingPathComponent("Library/Application Support/\($0)/User/globalStorage/state.vscdb")
        }
    }

    private func antigravitySettingsURLs(for host: TargetHostApp) -> [URL] {
        antigravityProfileDirectories(for: host).map {
            home.appendingPathComponent("Library/Application Support/\($0)/User/settings.json")
        }
    }

    init() {
        let initialDark = Self.currentSystemIsDark()
        lastSystemIsDark = initialDark
        lastOverride = Preferences.themeOverride
        refresh(force: true)
    }

    deinit {
        stop()
    }

    func start() {
        stop()
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refresh(force: true)
        }
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refresh(force: false)
        }
        refreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        refresh(force: true)
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let themeObserver {
            DistributedNotificationCenter.default().removeObserver(themeObserver)
            self.themeObserver = nil
        }
    }

    func profile(for host: TargetHostApp) -> HostThemeProfile {
        if let cached = profiles[host] { return cached }
        let resolved = resolveProfile(for: host, systemIsDark: Self.currentSystemIsDark(), override: Preferences.themeOverride)
        profiles[host] = resolved
        return resolved
    }

    func refresh(force: Bool = false) {
        let systemIsDark = Self.currentSystemIsDark()
        let override = Preferences.themeOverride
        let sysChanged = systemIsDark != lastSystemIsDark
        let overrideChanged = override != lastOverride
        lastSystemIsDark = systemIsDark
        lastOverride = override

        for host in TargetHostApp.allCases {
            let paths = watchedPaths(for: host)
            let filesChanged = didModifyAnyFile(paths: paths)
            guard force || sysChanged || overrideChanged || filesChanged || profiles[host] == nil else {
                continue
            }
            let updated = resolveProfile(for: host, systemIsDark: systemIsDark, override: override)
            if profiles[host] != updated {
                profiles[host] = updated
                Log.info("host-theme host=\(host.rawValue) mode=\(updated.mode.rawValue) surface=\(updated.surfaceHex ?? "none") source=\(updated.source)")
                onThemeChange?(host, updated)
            }
        }
    }

    // MARK: - Resolution

    private func resolveProfile(
        for host: TargetHostApp,
        systemIsDark: Bool,
        override: ThemeOverridePreference
    ) -> HostThemeProfile {
        var resolved: HostThemeProfile
        switch host {
        case .codex:
            let toml = try? String(contentsOf: codexConfigURL, encoding: .utf8)
            let defaultsTheme = Self.readCodexDefaultsTheme()
            resolved = HostThemeResolver.resolveCodexTheme(
                configTOML: toml,
                userDefaultsTheme: defaultsTheme,
                systemIsDark: systemIsDark
            )
        case .claudeDesktop:
            let data = try? Data(contentsOf: claudeConfigURL)
            resolved = HostThemeResolver.resolveClaudeTheme(configJSON: data, systemIsDark: systemIsDark)
        case .antigravityIDE, .antigravity:
            let colorData = Self.readAntigravityColorThemeJSON(dbURLs: antigravityVSCDBURLs(for: host))
            let settingsData = Self.firstExistingData(in: antigravitySettingsURLs(for: host))
            resolved = HostThemeResolver.resolveAntigravityTheme(
                targetHost: host,
                settingsJSON: settingsData,
                colorThemeDataJSON: colorData,
                systemIsDark: systemIsDark
            )
        case .zcode:
            resolved = HostThemeResolver.resolveSystemTheme(host: .zcode, systemIsDark: systemIsDark)
        }

        switch override {
        case .auto:
            return resolved
        case .light:
            return HostThemeProfile(
                host: host,
                mode: .light,
                surfaceHex: resolved.mode == .light ? resolved.surfaceHex : "#FFFFFF",
                source: "override:light"
            )
        case .dark:
            return HostThemeProfile(
                host: host,
                mode: .dark,
                surfaceHex: resolved.mode == .dark ? resolved.surfaceHex : "#1F1F1F",
                source: "override:dark"
            )
        }
    }

    private func watchedPaths(for host: TargetHostApp) -> [String] {
        switch host {
        case .codex:
            return [codexConfigURL.path]
        case .claudeDesktop:
            return [claudeConfigURL.path]
        case .antigravityIDE, .antigravity:
            var paths: [String] = []
            for dbURL in antigravityVSCDBURLs(for: host) {
                paths.append(dbURL.path)
                paths.append(dbURL.path + "-wal")
            }
            paths.append(contentsOf: antigravitySettingsURLs(for: host).map(\.path))
            return paths
        case .zcode:
            return []
        }
    }

    /// Reads the `colorThemeData` JSON from VS Code/Antigravity's `state.vscdb` safely via read-only SQLite.
    static func readAntigravityColorThemeJSON(dbURLs: [URL]) -> Data? {
        for url in dbURLs where FileManager.default.fileExists(atPath: url.path) {
            var db: OpaquePointer?
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
            guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, let db else {
                if let db { sqlite3_close(db) }
                continue
            }
            defer { sqlite3_close(db) }
            sqlite3_busy_timeout(db, 100)

            var stmt: OpaquePointer?
            let sql = "SELECT value FROM ItemTable WHERE key = 'colorThemeData' LIMIT 1;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                if let stmt { sqlite3_finalize(stmt) }
                continue
            }
            defer { sqlite3_finalize(stmt) }

            if sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) {
                let text = String(cString: cStr)
                return Data(text.utf8)
            }
        }
        return nil
    }

    static func firstExistingData(in urls: [URL]) -> Data? {
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url) {
                return data
            }
        }
        return nil
    }

    private func didModifyAnyFile(paths: [String]) -> Bool {
        var changed = false
        let fm = FileManager.default
        for path in paths {
            let modDate = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            if mtimes[path] != modDate {
                mtimes[path] = modDate
                changed = true
            }
        }
        return changed
    }

    private static func readCodexDefaultsTheme() -> String? {
        guard let domain = UserDefaults.standard.persistentDomain(forName: "com.openai.codex") else {
            return nil
        }
        for key in ["theme", "colorScheme", "appearance", "userThemeMode"] {
            if let val = domain[key] as? String, !val.isEmpty {
                return val
            }
        }
        return nil
    }

    private static func currentSystemIsDark() -> Bool {
        if let style = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") {
            return style.lowercased() == "dark"
        }
        return NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
