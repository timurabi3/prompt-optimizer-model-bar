import Foundation

/// Desktop host application currently tracked by the floating toolbar.
public enum TargetHostApp: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case codex
    case claudeDesktop
    case antigravityIDE

    public var bundleID: String {
        switch self {
        case .codex: return "com.openai.codex"
        case .claudeDesktop: return "com.anthropic.claudefordesktop"
        case .antigravityIDE: return "com.google.antigravity-ide"
        }
    }

    public var bundleIDs: [String] {
        switch self {
        case .codex: return ["com.openai.codex"]
        case .claudeDesktop: return ["com.anthropic.claudefordesktop"]
        case .antigravityIDE: return ["com.google.antigravity-ide", "com.google.antigravity"]
        }
    }

    public var supportsSpeedControl: Bool {
        self == .codex
    }

    public var displayName: String {
        switch self {
        case .codex: return "OpenAI Codex"
        case .claudeDesktop: return "Claude Code"
        case .antigravityIDE: return "Antigravity IDE"
        }
    }

    public var shortLabel: String {
        switch self {
        case .codex: return "Codex"
        case .claudeDesktop: return "Claude Code"
        case .antigravityIDE: return "Antigravity"
        }
    }
}

/// Read-only snapshot of the active desktop composer and accessible conversation context.
public struct PromptSnapshot: Equatable, Sendable {
    public var host: TargetHostApp
    public var promptText: String
    public var currentModelID: String?
    public var currentModelDisplayName: String?
    public var currentEffort: String?
    public var usageNotice: String?
    public var sessionTitle: String?
    public var conversationContext: String?
    public var capturedAt: Date

    public init(
        host: TargetHostApp,
        promptText: String,
        currentModelID: String? = nil,
        currentModelDisplayName: String? = nil,
        currentEffort: String? = nil,
        usageNotice: String? = nil,
        sessionTitle: String? = nil,
        conversationContext: String? = nil,
        capturedAt: Date = Date()
    ) {
        self.host = host
        self.promptText = promptText
        self.currentModelID = currentModelID
        self.currentModelDisplayName = currentModelDisplayName
        self.currentEffort = currentEffort
        self.usageNotice = usageNotice
        self.sessionTitle = sessionTitle
        self.conversationContext = conversationContext
        self.capturedAt = capturedAt
    }

    public var hasNonEmptyPrompt: Bool {
        !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
