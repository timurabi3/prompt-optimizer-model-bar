import Foundation

/// Canonical aliases and migration helpers for Gemini / Antigravity model identifiers.
public enum GeminiModelAliases {
    private static let effortSuffixes: [(suffix: String, level: GeminiReasoningLevel)] = [
        ("-xhigh", .xhigh),
        ("-medium", .medium),
        ("-high", .high),
        ("-low", .low),
    ]

    private static let retiredAntigravityBaseModels: Set<String> = [
        "gemini-3.8-flash",
        "gemini-3.7-flash",
        "gemini-3.6-flash",
        "gemini-flash",
        "gemini-4-argon",
    ]

    public static func splitGeminiEffortSuffix(_ modelID: String) -> (base: String, effort: GeminiReasoningLevel?) {
        let cleaned = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = cleaned.lowercased()
        for entry in effortSuffixes where lower.hasSuffix(entry.suffix) {
            let base = String(cleaned.dropLast(entry.suffix.count))
            return (base, entry.level)
        }
        return (cleaned, nil)
    }

    public static func isRetiredAntigravityModel(_ modelID: String) -> Bool {
        let (base, _) = splitGeminiEffortSuffix(modelID)
        return retiredAntigravityBaseModels.contains(base.lowercased())
    }

    public static func canonicalBaseModel(_ baseModel: String) -> String {
        let cleaned = baseModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        let (base, _) = splitGeminiEffortSuffix(cleaned)
        if retiredAntigravityBaseModels.contains(base.lowercased()) {
            return "gemini-4-hydrogen"
        }
        return base
    }

    public static func migrateConfiguration(
        _ config: GeminiTaskConfiguration,
        isOptimization: Bool = false
    ) -> (config: GeminiTaskConfiguration, didMigrate: Bool) {
        var updated = config
        var didChange = false

        if updated.provider == .deepseek && ["deepseek-chat", "deepseek-reasoner"].contains(updated.model.lowercased()) {
            updated.model = "deepseek-flash"
            didChange = true
        } else if updated.provider == .gemini, isRetiredAntigravityModel(updated.model) {
            let (_, explicitEffort) = splitGeminiEffortSuffix(updated.model)
            updated.model = "gemini-4-hydrogen"
            if let explicitEffort {
                updated.reasoningLevel = explicitEffort
            }
            didChange = true
        }

        let minRecommended = updated.recommendedMinimumTimeoutSeconds(isOptimization: isOptimization)
        if updated.timeoutSeconds >= 30 && updated.timeoutSeconds < minRecommended {
            updated.timeoutSeconds = minRecommended
            didChange = true
        }

        return (updated, didChange)
    }
}

/// Reasoning depth level passed to Gemini during evaluation or prompt optimization.
public enum GeminiReasoningLevel: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case low
    case medium
    case high
    case xhigh

    public var displayName: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "XHigh"
        }
    }

    /// Maps a base Gemini family ID plus desired reasoning level to an Antigravity/proxy model ID.
    /// Retired fast Antigravity models (`gemini-3.8-flash`, `gemini-4-argon`, `gemini-flash`) remap cleanly to `gemini-4-hydrogen`.
    /// Models whose ceiling is `high` (such as `gemini-4-carbon`) clamp `.xhigh` cleanly to `-high`.
    public func resolvedModelID(baseModel: String) -> String {
        let cleaned = baseModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "gemini-4-hydrogen-medium" }
        let lower = cleaned.lowercased()

        if lower.hasPrefix("gemini-pro-orchestrator") {
            return cleaned
        }

        let (strippedBase, explicitEffort) = GeminiModelAliases.splitGeminiEffortSuffix(cleaned)
        if GeminiModelAliases.isRetiredAntigravityModel(cleaned) {
            let level = explicitEffort ?? self
            return "gemini-4-hydrogen-\(level.rawValue)"
        }

        // If the user explicitly picked an already-suffixed or non-Gemini model ID, respect it (clamping Carbon xhigh -> high).
        if let explicitEffort {
            if strippedBase.lowercased().contains("carbon") && explicitEffort == .xhigh {
                return "\(strippedBase)-high"
            }
            return cleaned
        }

        let effectiveLevel: GeminiReasoningLevel = lower.contains("carbon") && self == .xhigh
            ? .high
            : self

        if lower.hasPrefix("gemini-4-") {
            return "\(cleaned)-\(effectiveLevel.rawValue)"
        }
        return cleaned
    }
}

/// Transport mechanism for calling Gemini without reinventing credential flows.
public enum GeminiTransportKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// Tries reachable local OpenAI-compatible proxy -> Antigravity `agy acp` -> Keychain Gemini API.
    case auto
    /// Uses authorized Antigravity CLI (`~/.gemini/bin/agy acp`) directly via Google One / Ultra login.
    case agyACP
    /// Uses a local or custom OpenAI-compatible HTTP endpoint (`/v1/chat/completions`).
    case openAICompatible
    /// Uses Google's Generative Language REST API with an API key stored in macOS Keychain.
    case geminiAPI

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Local Proxy → Antigravity CLI → API Key)"
        case .agyACP: return "Antigravity CLI (agy acp)"
        case .openAICompatible: return "Local / Custom OpenAI Proxy"
        case .geminiAPI: return "Google Gemini API (Keychain)"
        }
    }
}

/// Selectable upstream/local AI provider for Model Evaluation and Prompt Optimization.
public enum AdvisorProvider: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case gemini
    case openai
    case anthropic
    case openrouter
    case deepseek
    case ollama
    case customOpenAI

    public var displayName: String {
        switch self {
        case .gemini: return "Google Gemini (Antigravity CLI / Proxy / API)"
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic Claude"
        case .openrouter: return "OpenRouter"
        case .deepseek: return "DeepSeek"
        case .ollama: return "Ollama (Local)"
        case .customOpenAI: return "Custom OpenAI-Compatible"
        }
    }

    public var shortName: String {
        switch self {
        case .gemini: return "Gemini"
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .openrouter: return "OpenRouter"
        case .deepseek: return "DeepSeek"
        case .ollama: return "Ollama"
        case .customOpenAI: return "Custom API"
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .gemini: return "http://127.0.0.1:8099/v1"
        case .openai: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .ollama: return "http://127.0.0.1:11434/v1"
        case .customOpenAI: return "http://127.0.0.1:8082/v1"
        }
    }

    public var defaultEvalModel: String {
        switch self {
        case .gemini: return "gemini-4-hydrogen"
        case .openai: return "gpt-4.1-mini"
        case .anthropic: return "claude-haiku-4-5"
        case .openrouter: return "google/gemini-2.5-flash"
        case .deepseek: return "deepseek-flash"
        case .ollama: return "qwen2.5-coder:7b"
        case .customOpenAI: return "default"
        }
    }

    public var defaultOptModel: String {
        switch self {
        case .gemini: return "gemini-4-neon"
        case .openai: return "gpt-4.1"
        case .anthropic: return "claude-sonnet-4-6"
        case .openrouter: return "anthropic/claude-sonnet-4.5"
        case .deepseek: return "deepseek-v4-pro"
        case .ollama: return "qwen2.5-coder:14b"
        case .customOpenAI: return "default"
        }
    }

    public var curatedModels: [String] {
        switch self {
        case .gemini:
            return [
                "gemini-4-hydrogen",
                "gemini-4-carbon",
                "gemini-4-neon",
                "gemini-pro-orchestrator-neon",
                "gemini-pro-orchestrator",
                "gemini-pro-orchestrator-argon",
                "gemini-2.5-flash",
                "gemini-2.5-pro",
            ]
        case .openai:
            return [
                "gpt-4.1-mini",
                "gpt-4.1",
                "gpt-4o-mini",
                "gpt-4o",
                "o4-mini",
                "o3",
                "gpt-5-mini",
                "gpt-5",
            ]
        case .anthropic:
            return [
                "claude-haiku-4-5",
                "claude-sonnet-4-5",
                "claude-sonnet-4-6",
                "claude-opus-4-6",
                "claude-3-5-haiku-latest",
                "claude-3-7-sonnet-latest",
            ]
        case .openrouter:
            return [
                "google/gemini-2.5-flash",
                "google/gemini-2.5-pro",
                "anthropic/claude-haiku-4.5",
                "anthropic/claude-sonnet-4.5",
                "openai/gpt-4.1-mini",
                "openai/gpt-4.1",
                "deepseek/deepseek-chat-v3-0324",
                "deepseek/deepseek-r1",
            ]
        case .deepseek:
            return [
                "deepseek-flash",
                "deepseek-v4-pro",
            ]
        case .ollama:
            return [
                "qwen2.5-coder:7b",
                "qwen2.5-coder:14b",
                "llama3.3:70b",
                "deepseek-r1:14b",
                "gemma3:12b",
            ]
        case .customOpenAI:
            return []
        }
    }

    public var supportsTransportSelector: Bool { self == .gemini }

    public var supportsReasoningEffort: Bool {
        self == .gemini || self == .openai
    }

    public var requiresAPIKey: Bool {
        switch self {
        case .openai, .anthropic, .openrouter, .deepseek:
            return true
        case .gemini, .ollama, .customOpenAI:
            return false
        }
    }

    public var apiKeyLabel: String {
        switch self {
        case .gemini: return "Google Gemini API Key"
        case .openai: return "OpenAI API Key"
        case .anthropic: return "Anthropic API Key"
        case .openrouter: return "OpenRouter API Key"
        case .deepseek: return "DeepSeek API Key"
        case .ollama: return "None Required (Local)"
        case .customOpenAI: return "Custom API Bearer Token (Optional)"
        }
    }

    public static let keyConfigurableProviders: [AdvisorProvider] = [
        .gemini, .openai, .anthropic, .openrouter, .deepseek, .customOpenAI,
    ]

    public static func supportsOpenAIReasoningEffort(modelID: String) -> Bool {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = lower.split(separator: "/").last.map(String.init) ?? lower
        return ["o1", "o3", "o4", "gpt-5", "gpt-6"].contains { base.hasPrefix($0) }
    }

    public static func omitsTemperature(modelID: String) -> Bool {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = lower.split(separator: "/").last.map(String.init) ?? lower
        return ["o1", "o3", "o4"].contains { base.hasPrefix($0) }
    }
}

public typealias AdvisorTaskConfiguration = GeminiTaskConfiguration

/// Independent configuration for either Model Evaluation or Prompt Optimization.
public struct GeminiTaskConfiguration: Codable, Equatable, Hashable, Sendable {
    public var provider: AdvisorProvider
    public var transport: GeminiTransportKind
    public var model: String
    public var reasoningLevel: GeminiReasoningLevel
    public var endpointURL: String
    public var timeoutSeconds: Double

    private enum CodingKeys: String, CodingKey {
        case provider
        case transport
        case model
        case reasoningLevel
        case endpointURL
        case timeoutSeconds
    }

    public init(
        provider: AdvisorProvider = .gemini,
        transport: GeminiTransportKind,
        model: String,
        reasoningLevel: GeminiReasoningLevel,
        endpointURL: String,
        timeoutSeconds: Double
    ) {
        self.provider = provider
        self.transport = transport
        self.model = model
        self.reasoningLevel = reasoningLevel
        self.endpointURL = endpointURL
        self.timeoutSeconds = timeoutSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.provider = try container.decodeIfPresent(AdvisorProvider.self, forKey: .provider) ?? .gemini
        self.transport = try container.decode(GeminiTransportKind.self, forKey: .transport)
        self.model = try container.decode(String.self, forKey: .model)
        self.reasoningLevel = try container.decode(GeminiReasoningLevel.self, forKey: .reasoningLevel)
        self.endpointURL = try container.decode(String.self, forKey: .endpointURL)
        self.timeoutSeconds = try container.decode(Double.self, forKey: .timeoutSeconds)
    }

    public var resolvedModelID: String {
        if provider == .gemini {
            return reasoningLevel.resolvedModelID(baseModel: model)
        }
        let cleaned = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? provider.defaultEvalModel : cleaned
    }

    public var effectiveEndpointURL: String {
        let cleaned = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? provider.defaultEndpoint : cleaned
    }

    /// Fixed deep-orchestration Gemini models ignore low/medium/high effort flags upstream.
    public var isFixedReasoningModel: Bool {
        provider == .gemini
            && model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("gemini-pro-orchestrator")
    }

    /// True when the selected provider, model, or effort commonly thinks past 45 seconds.
    public var isHeavyReasoningSelection: Bool {
        if isFixedReasoningModel { return true }
        let resolvedLower = resolvedModelID.lowercased()
        if ["neon", "opus", "fable", "deepseek-v4", "deepseek-r1"].contains(where: { resolvedLower.contains($0) }) {
            return true
        }
        if AdvisorProvider.supportsOpenAIReasoningEffort(modelID: resolvedModelID) {
            return true
        }
        if provider == .ollama {
            return true
        }
        return provider.supportsReasoningEffort && (reasoningLevel == .high || reasoningLevel == .xhigh)
    }

    /// Recommended minimum timeout floor based on task, model family, and reasoning depth.
    public func recommendedMinimumTimeoutSeconds(isOptimization: Bool = false) -> Double {
        if isFixedReasoningModel {
            return isOptimization ? 180 : 120
        }
        if isHeavyReasoningSelection {
            if reasoningLevel == .xhigh {
                return isOptimization ? 180 : 120
            }
            return isOptimization ? 120 : 90
        }
        return isOptimization ? 120 : 45
    }

    /// Scales standard timeouts (>= 30s) up to the model floor and prompt size while preserving short test timeouts (< 30s).
    public func effectiveTimeoutSeconds(promptCharacterCount: Int = 0, isOptimization: Bool = false) -> Double {
        guard timeoutSeconds >= 30 else { return timeoutSeconds }
        let base = max(timeoutSeconds, recommendedMinimumTimeoutSeconds(isOptimization: isOptimization))
        let extra = promptCharacterCount > 8_000
            ? min(120.0, Double(promptCharacterCount - 8_000) / 400.0)
            : 0.0
        return min(300.0, base + extra)
    }

    /// Evaluation uses Gemini 4 Hydrogen (Medium) for fast, calibrated complexity judgment and routing.
    public static let defaultEvaluation = GeminiTaskConfiguration(
        provider: .gemini,
        transport: .auto,
        model: "gemini-4-hydrogen",
        reasoningLevel: .medium,
        endpointURL: "http://127.0.0.1:8099/v1",
        timeoutSeconds: 45
    )

    /// Optimization prioritizes intelligence & quality (Gemini 4 Neon XHigh via Antigravity CLI / proxy).
    public static let defaultOptimization = GeminiTaskConfiguration(
        provider: .gemini,
        transport: .auto,
        model: "gemini-4-neon",
        reasoningLevel: .xhigh,
        endpointURL: "http://127.0.0.1:8099/v1",
        timeoutSeconds: 120
    )

    public static let knownBaseModels: [(id: String, label: String)] = [
        ("gemini-4-neon", "Gemini 4 Neon (Flagship Quality)"),
        ("gemini-4-hydrogen", "Gemini 4 Hydrogen (Fast Reasoning)"),
        ("gemini-4-carbon", "Gemini 4 Carbon (Balanced)"),
        ("gemini-pro-orchestrator-neon", "Orchestrator (Neon)"),
        ("gemini-2.5-pro", "Gemini 2.5 Pro (API)"),
        ("gemini-2.5-flash", "Gemini 2.5 Flash (API)"),
    ]
}

public enum RecommendationConfidence: String, Codable, Equatable, Hashable, Sendable {
    case high = "High"
    case medium = "Medium"
    case low = "Low"

    public init(parsing value: String) {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "high": self = .high
        case "low": self = .low
        default: self = .medium
        }
    }
}

/// Structured AI model + reasoning effort recommendation returned by Gemini.
public struct ModelRecommendation: Codable, Equatable, Sendable {
    public var recommendedModelID: String
    public var recommendedModelName: String
    public var reasoningEffort: String
    public var complexityScore: Int
    public var confidence: RecommendationConfidence
    public var explanation: String
    public var keyFactors: [String]
    public var usageImpact: String?
    public var evaluatedByModel: String
    public var latencySeconds: Double

    public init(
        recommendedModelID: String,
        recommendedModelName: String,
        reasoningEffort: String,
        complexityScore: Int,
        confidence: RecommendationConfidence,
        explanation: String,
        keyFactors: [String] = [],
        usageImpact: String? = nil,
        evaluatedByModel: String = "",
        latencySeconds: Double = 0
    ) {
        self.recommendedModelID = recommendedModelID
        self.recommendedModelName = recommendedModelName
        self.reasoningEffort = reasoningEffort
        self.complexityScore = min(10, max(1, complexityScore))
        self.confidence = confidence
        self.explanation = explanation
        self.keyFactors = keyFactors
        self.usageImpact = usageImpact
        self.evaluatedByModel = evaluatedByModel
        self.latencySeconds = latencySeconds
    }
}

/// Structured prompt optimization output returned by Gemini.
public struct PromptOptimizationResult: Codable, Equatable, Sendable {
    public var optimizedPrompt: String
    public var changesSummary: [String]
    public var originalPrompt: String
    public var optimizedByModel: String
    public var latencySeconds: Double

    public init(
        optimizedPrompt: String,
        changesSummary: [String] = [],
        originalPrompt: String,
        optimizedByModel: String = "",
        latencySeconds: Double = 0
    ) {
        self.optimizedPrompt = optimizedPrompt
        self.changesSummary = changesSummary
        self.originalPrompt = originalPrompt
        self.optimizedByModel = optimizedByModel
        self.latencySeconds = latencySeconds
    }
}
