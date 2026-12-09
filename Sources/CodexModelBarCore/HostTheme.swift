import Foundation

/// Visual appearance polarity resolved for a tracked desktop host window.
public enum HostThemeMode: String, Codable, Equatable, Hashable, Sendable {
    case light
    case dark
}

/// User-facing appearance override stored in Preferences.
public enum ThemeOverridePreference: String, Codable, Equatable, CaseIterable, Sendable {
    case auto
    case light
    case dark

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Match Host App)"
        case .light: return "Always Light"
        case .dark: return "Always Dark"
        }
    }
}

/// Resolved appearance and optional sampled chrome hex for one host app.
public struct HostThemeProfile: Equatable, Hashable, Sendable {
    public var host: TargetHostApp
    public var mode: HostThemeMode
    public var surfaceHex: String?
    public var source: String

    public init(host: TargetHostApp, mode: HostThemeMode, surfaceHex: String? = nil, source: String) {
        self.host = host
        self.mode = mode
        self.surfaceHex = surfaceHex
        self.source = source
    }
}

/// Pure, permission-free theme resolvers reading host app configuration files.
public enum HostThemeResolver {
    /// Parses `#RGB`, `#RRGGBB`, or `#RRGGBBAA` into normalized 0...1 RGB components.
    public static func rgbComponents(hex: String) -> (r: Double, g: Double, b: Double)? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        if cleaned.count == 3 || cleaned.count == 4 {
            cleaned = cleaned.prefix(3).map { "\($0)\($0)" }.joined()
        } else if cleaned.count == 8 {
            cleaned = String(cleaned.prefix(6))
        }
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return (r, g, b)
    }

    /// Relative luminance on `[0, 1]` using ITU-R BT.709 coefficients.
    public static func relativeLuminance(hex: String) -> Double? {
        guard let (r, g, b) = rgbComponents(hex: hex) else { return nil }
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// Hosts without a readable theme file (zCode) follow the macOS appearance.
    public static func resolveSystemTheme(host: TargetHostApp, systemIsDark: Bool) -> HostThemeProfile {
        HostThemeProfile(
            host: host,
            mode: systemIsDark ? .dark : .light,
            surfaceHex: systemIsDark ? "#191919" : "#FFFFFF",
            source: "\(host.rawValue):system"
        )
    }

    /// Resolves Claude Desktop's active theme from `~/Library/Application Support/Claude/config.json`.
    public static func resolveClaudeTheme(configJSON: Data?, systemIsDark: Bool) -> HostThemeProfile {
        let fallbackMode: HostThemeMode = systemIsDark ? .dark : .light
        guard let configJSON,
              let root = (try? JSONSerialization.jsonObject(with: configJSON)) as? [String: Any] else {
            return HostThemeProfile(
                host: .claudeDesktop,
                mode: fallbackMode,
                surfaceHex: fallbackMode == .dark ? "#191919" : "#FFFFFF",
                source: "system-fallback"
            )
        }

        let rawMode = (root["userThemeMode"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "system"

        let mode: HostThemeMode
        let source: String
        switch rawMode {
        case "light":
            mode = .light
            source = "claude-config:light"
        case "dark":
            mode = .dark
            source = "claude-config:dark"
        default:
            mode = systemIsDark ? .dark : .light
            source = "claude-config:system"
        }

        var surfaceHex: String?
        if let placeholders = root["bootPlaceholderColors"] as? [String: Any],
           let bucket = placeholders[mode == .dark ? "dark" : "light"] as? [String: Any],
           let page = bucket["page"] as? [String: Any],
           let hex = hexFromRGBDictionary(page) {
            surfaceHex = hex
        }
        if surfaceHex == nil {
            surfaceHex = mode == .dark ? "#191919" : "#FFFFFF"
        }
        return HostThemeProfile(host: .claudeDesktop, mode: mode, surfaceHex: surfaceHex, source: source)
    }

    /// Resolves Antigravity IDE / VS Code theme from `state.vscdb` (`colorThemeData`) or `settings.json`.
    public static func resolveAntigravityTheme(
        targetHost: TargetHostApp = .antigravityIDE,
        settingsJSON: Data?,
        colorThemeDataJSON: Data?,
        systemIsDark: Bool
    ) -> HostThemeProfile {
        // 1. Live active theme snapshot in Antigravity IDE's globalStorage/state.vscdb (`colorThemeData`).
        if let colorThemeDataJSON,
           let root = (try? JSONSerialization.jsonObject(with: colorThemeDataJSON)) as? [String: Any] {
            let colors = root["colors"] as? [String: Any]
            let surfaceCandidate = (colors?["editor.background"] as? String)
                ?? (colors?["sideBar.background"] as? String)
                ?? (colors?["titleBar.activeBackground"] as? String)
            if let surfaceCandidate, let luma = relativeLuminance(hex: surfaceCandidate) {
                let mode: HostThemeMode = luma < 0.45 ? .dark : .light
                return HostThemeProfile(
                    host: targetHost,
                    mode: mode,
                    surfaceHex: normalizeHex(surfaceCandidate),
                    source: "antigravity-vscdb:luminance"
                )
            }
            let themeID = (root["id"] as? String)?.lowercased() ?? ""
            if themeID.hasPrefix("vs-dark") || themeID.hasPrefix("hc-black") {
                return HostThemeProfile(host: targetHost, mode: .dark, surfaceHex: "#1F1F1F", source: "antigravity-vscdb:id")
            }
            if themeID.hasPrefix("vs ") || themeID == "vs" || themeID.hasPrefix("hc-light") {
                return HostThemeProfile(host: targetHost, mode: .light, surfaceHex: "#FFFFFF", source: "antigravity-vscdb:id")
            }
            let label = ((root["settingsId"] as? String) ?? (root["label"] as? String) ?? "").lowercased()
            if let inferred = inferMode(fromThemeName: label) {
                return HostThemeProfile(
                    host: targetHost,
                    mode: inferred,
                    surfaceHex: inferred == .dark ? "#1F1F1F" : "#FFFFFF",
                    source: "antigravity-vscdb:name"
                )
            }
        }

        // 2. Fallback to User/settings.json (`window.autoDetectColorScheme` or `workbench.colorTheme`).
        if let settingsJSON,
           let settings = (try? JSONSerialization.jsonObject(with: settingsJSON)) as? [String: Any] {
            if let autoDetect = settings["window.autoDetectColorScheme"] as? Bool, autoDetect {
                let mode: HostThemeMode = systemIsDark ? .dark : .light
                let preferredKey = mode == .dark ? "workbench.preferredDarkColorTheme" : "workbench.preferredLightColorTheme"
                let themeName = settings[preferredKey] as? String
                let resolvedMode = themeName.flatMap { inferMode(fromThemeName: $0.lowercased()) } ?? mode
                return HostThemeProfile(
                    host: targetHost,
                    mode: resolvedMode,
                    surfaceHex: resolvedMode == .dark ? "#1F1F1F" : "#FFFFFF",
                    source: "antigravity-settings:auto"
                )
            }
            if let colorTheme = settings["workbench.colorTheme"] as? String,
               let inferred = inferMode(fromThemeName: colorTheme.lowercased()) {
                return HostThemeProfile(
                    host: targetHost,
                    mode: inferred,
                    surfaceHex: inferred == .dark ? "#1F1F1F" : "#FFFFFF",
                    source: "antigravity-settings:name"
                )
            }
        }

        // 3. Antigravity IDE defaults to Dark Modern even on Light macOS.
        return HostThemeProfile(
            host: targetHost,
            mode: .dark,
            surfaceHex: "#1F1F1F",
            source: "antigravity-default"
        )
    }

    /// Resolves OpenAI Codex Desktop theme from `~/.codex/config.toml` and UserDefaults.
    public static func resolveCodexTheme(
        configTOML: String?,
        userDefaultsTheme: String?,
        systemIsDark: Bool
    ) -> HostThemeProfile {
        var mode: HostThemeMode = systemIsDark ? .dark : .light
        var source = "codex-system"

        if let rawDefault = userDefaultsTheme?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawDefault.isEmpty {
            if rawDefault.contains("dark") {
                mode = .dark
                source = "codex-defaults:dark"
            } else if rawDefault.contains("light") {
                mode = .light
                source = "codex-defaults:light"
            }
        } else if let configTOML {
            if let explicit = topLevelTOMLTheme(in: configTOML) {
                if explicit == "dark" {
                    mode = .dark
                    source = "codex-config:dark"
                } else if explicit == "light" {
                    mode = .light
                    source = "codex-config:light"
                }
            }
        }

        let section = mode == .dark ? "[desktop.appearanceDarkChromeTheme]" : "[desktop.appearanceLightChromeTheme]"
        let surface = configTOML.flatMap { surfaceHex(inSection: section, toml: $0) }
            ?? (mode == .dark ? "#181818" : "#FFFFFF")
        return HostThemeProfile(host: .codex, mode: mode, surfaceHex: surface, source: source)
    }

    // MARK: - Private helpers

    private static func hexFromRGBDictionary(_ dict: [String: Any]) -> String? {
        guard let r = (dict["red"] as? NSNumber)?.intValue,
              let g = (dict["green"] as? NSNumber)?.intValue,
              let b = (dict["blue"] as? NSNumber)?.intValue else {
            return nil
        }
        return String(
            format: "#%02X%02X%02X",
            max(0, min(255, r)),
            max(0, min(255, g)),
            max(0, min(255, b))
        )
    }

    private static func normalizeHex(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.hasPrefix("#") { return trimmed }
        return "#\(trimmed)"
    }

    private static func inferMode(fromThemeName name: String) -> HostThemeMode? {
        if name.contains("light") || name.contains("day") || name.contains("white") || name.contains("solarized light") {
            return .light
        }
        if name.contains("dark") || name.contains("night") || name.contains("black")
            || name.contains("monokai") || name.contains("dracula") || name.contains("abyss") {
            return .dark
        }
        return nil
    }

    private static func topLevelTOMLTheme(in toml: String) -> String? {
        for rawLine in toml.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { break } // Top-level keys appear before the first [section].
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "theme" || key == "appearance" || key == "color_scheme" || key == "colorscheme" {
                let val = line[line.index(after: eq)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    .lowercased()
                return val
            }
        }
        return nil
    }

    private static func surfaceHex(inSection sectionHeader: String, toml: String) -> String? {
        var insideSection = false
        for rawLine in toml.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                insideSection = (line == sectionHeader)
                continue
            }
            guard insideSection, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "surface" {
                let rawVal = line[line.index(after: eq)...]
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if rawVal.hasPrefix("#"), rgbComponents(hex: rawVal) != nil {
                    return normalizeHex(rawVal)
                }
            }
        }
        return nil
    }
}
