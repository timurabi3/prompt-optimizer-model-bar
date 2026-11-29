import Foundation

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
    /// Models whose ceiling is `high` (such as `gemini-3.8-flash`) clamp `.xhigh` cleanly to `-high`.
    public func resolvedModelID(baseModel: String) -> String {
        let cleaned = baseModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "gemini-3.8-flash-medium" }
        let lower = cleaned.lowercased()

        // If the user explicitly picked an already-suffixed or non-Gemini model ID, respect it verbatim.
        for suffix in ["-low", "-medium", "-high", "-xhigh"] where lower.hasSuffix(suffix) {
            return cleaned
        }
        if lower.hasPrefix("gemini-pro-orchestrator") {
            return cleaned
        }

        let effectiveLevel: GeminiReasoningLevel = (lower.contains("3.8-flash") || lower.contains("carbon") || lower.contains("argon")) && self == .xhigh
            ? .high
            : self

        if lower == "gemini-flash" {
            return "gemini-3.8-flash-\(effectiveLevel.rawValue)"
        }
        if lower.hasPrefix("gemini-4-") || lower.hasPrefix("gemini-3.8-flash") {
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

/// Independent configuration for either Model Evaluation or Prompt Optimization.
public struct GeminiTaskConfiguration: Codable, Equatable, Hashable, Sendable {
    public var transport: GeminiTransportKind
    public var model: String
    public var reasoningLevel: GeminiReasoningLevel
    public var endpointURL: String
    public var timeoutSeconds: Double

    public init(
        transport: GeminiTransportKind,
        model: String,
        reasoningLevel: GeminiReasoningLevel,
        endpointURL: String,
        timeoutSeconds: Double
    ) {
        self.transport = transport
        self.model = model
        self.reasoningLevel = reasoningLevel
        self.endpointURL = endpointURL
        self.timeoutSeconds = timeoutSeconds
    }

    public var resolvedModelID: String {
        reasoningLevel.resolvedModelID(baseModel: model)
    }

    /// Evaluation prioritizes accuracy with low latency (~2.7s via zcode-google-proxy).
    public static let defaultEvaluation = GeminiTaskConfiguration(
        transport: .auto,
        model: "gemini-3.8-flash",
        reasoningLevel: .medium,
        endpointURL: "http://127.0.0.1:8099/v1",
        timeoutSeconds: 45
    )

    /// Optimization prioritizes intelligence & quality (Gemini 4 Neon XHigh via Antigravity CLI / proxy).
    public static let defaultOptimization = GeminiTaskConfiguration(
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
        ("gemini-4-argon", "Gemini 4 Argon (Lightweight)"),
        ("gemini-3.8-flash", "Gemini 3.8 Flash (Ultra-Low Latency)"),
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
