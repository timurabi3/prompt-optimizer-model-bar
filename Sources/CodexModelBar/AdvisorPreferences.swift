import Foundation
import CodexModelBarCore

/// Non-secret user preferences for AI Model Evaluation and Prompt Optimization.
enum AdvisorPreferences {
    private static let evaluationKey = "advisor.evaluationConfig.v1"
    private static let optimizationKey = "advisor.optimizationConfig.v1"
    private static let agyBinaryKey = "advisor.agyBinaryPath.v1"
    private static let includeContextKey = "advisor.includeConversationContext.v1"
    private static let progressHistoryKey = "advisor.progressHistory.v1"
    private static let promptBarDisabledHostsKey = "advisor.promptBarDisabledHosts.v1"

    static var evaluationConfig: GeminiTaskConfiguration {
        get {
            guard let data = UserDefaults.standard.data(forKey: evaluationKey),
                  let decoded = try? JSONDecoder().decode(GeminiTaskConfiguration.self, from: data) else {
                return .defaultEvaluation
            }
            let migrated = GeminiModelAliases.migrateConfiguration(decoded, isOptimization: false)
            if migrated.didMigrate {
                if let encoded = try? JSONEncoder().encode(migrated.config) {
                    UserDefaults.standard.set(encoded, forKey: evaluationKey)
                }
                Log.info("advisor-prefs migrated evaluation config model=\(migrated.config.model) effort=\(migrated.config.reasoningLevel.rawValue) timeout-s=\(Int(migrated.config.timeoutSeconds))")
            }
            return migrated.config
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: evaluationKey)
            }
        }
    }

    static var optimizationConfig: GeminiTaskConfiguration {
        get {
            guard let data = UserDefaults.standard.data(forKey: optimizationKey),
                  let decoded = try? JSONDecoder().decode(GeminiTaskConfiguration.self, from: data) else {
                return .defaultOptimization
            }
            let migrated = GeminiModelAliases.migrateConfiguration(decoded, isOptimization: true)
            if migrated.didMigrate {
                if let encoded = try? JSONEncoder().encode(migrated.config) {
                    UserDefaults.standard.set(encoded, forKey: optimizationKey)
                }
                Log.info("advisor-prefs migrated optimization config model=\(migrated.config.model) effort=\(migrated.config.reasoningLevel.rawValue) timeout-s=\(Int(migrated.config.timeoutSeconds))")
            }
            return migrated.config
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: optimizationKey)
            }
        }
    }

    /// Measured request timings that pace the loading bar (timings and character counts only).
    static func progressHistory(in defaults: UserDefaults = .standard) -> AdvisorProgressHistory {
        guard let data = defaults.data(forKey: progressHistoryKey),
              let history = try? JSONDecoder().decode(AdvisorProgressHistory.self, from: data) else {
            return AdvisorProgressHistory()
        }
        return history
    }

    static func recordProgress(_ sample: AdvisorRunSample, for key: String, in defaults: UserDefaults = .standard) {
        var history = progressHistory(in: defaults)
        history.record(sample, for: key)
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: progressHistoryKey)
        }
    }

    /// Which supported apps show the floating prompt bar; all of them until the user turns one off.
    static var promptBarSettings: PromptBarSettings {
        get { promptBarSettings(in: .standard) }
        set { setPromptBarSettings(newValue, in: .standard) }
    }

    static func promptBarSettings(in defaults: UserDefaults) -> PromptBarSettings {
        PromptBarSettings(storedValue: defaults.stringArray(forKey: promptBarDisabledHostsKey))
    }

    static func setPromptBarSettings(_ settings: PromptBarSettings, in defaults: UserDefaults) {
        if settings.disabledHosts.isEmpty {
            defaults.removeObject(forKey: promptBarDisabledHostsKey)
        } else {
            defaults.set(settings.storedValue, forKey: promptBarDisabledHostsKey)
        }
    }

    static func isPromptBarEnabled(for host: TargetHostApp) -> Bool {
        promptBarSettings.isEnabled(host)
    }

    static func migrateIfNeeded() {
        _ = evaluationConfig
        _ = optimizationConfig
    }

    static var includeConversationContext: Bool {
        get {
            if UserDefaults.standard.object(forKey: includeContextKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: includeContextKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: includeContextKey)
        }
    }

    static var configuredAgyBinaryPath: String? {
        get {
            let stored = UserDefaults.standard.string(forKey: agyBinaryKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false) ? stored : nil
        }
        set {
            let cleaned = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let cleaned, !cleaned.isEmpty {
                UserDefaults.standard.set(cleaned, forKey: agyBinaryKey)
            } else {
                UserDefaults.standard.removeObject(forKey: agyBinaryKey)
            }
        }
    }

    /// Resolves the authorized Antigravity `agy` CLI binary path if installed on this Mac.
    static func resolvedAgyBinaryPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = []
        if let custom = configuredAgyBinaryPath {
            candidates.append((custom as NSString).expandingTildeInPath)
        }
        candidates.append(contentsOf: [
            "\(home)/.gemini/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ])
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func resetDefaults() {
        UserDefaults.standard.removeObject(forKey: evaluationKey)
        UserDefaults.standard.removeObject(forKey: optimizationKey)
        UserDefaults.standard.removeObject(forKey: agyBinaryKey)
        UserDefaults.standard.removeObject(forKey: includeContextKey)
        UserDefaults.standard.removeObject(forKey: promptBarDisabledHostsKey)
    }
}
