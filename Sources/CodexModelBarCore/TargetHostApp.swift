import Foundation

/// Desktop host application currently tracked by the floating toolbar.
public enum TargetHostApp: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case codex
    case claudeDesktop
    /// Antigravity IDE (`com.google.antigravity-ide`).
    case antigravityIDE
    /// The standalone Antigravity app (`com.google.antigravity`), tracked separately from the IDE.
    case antigravity
    /// zCode, the GLM coding agent desktop app (`dev.zcode.app`).
    case zcode

    public var bundleID: String {
        switch self {
        case .codex: return "com.openai.codex"
        case .claudeDesktop: return "com.anthropic.claudefordesktop"
        case .antigravityIDE: return "com.google.antigravity-ide"
        case .antigravity: return "com.google.antigravity"
        case .zcode: return "dev.zcode.app"
        }
    }

    public var bundleIDs: [String] { [bundleID] }

    public var supportsSpeedControl: Bool {
        self == .codex
    }

    /// Antigravity IDE and Antigravity share one Agent panel (`Message input`, `Select model`) and one model catalog.
    public var usesAntigravityAgentPanel: Bool {
        self == .antigravityIDE || self == .antigravity
    }

    /// Standalone Google Antigravity Desktop 2.0 ignores `AXManualAccessibility` alone and requires
    /// `AXEnhancedUserInterface` on its Electron application element before Chromium publishes `AXWebArea`.
    public var prefersEnhancedWebAccessibility: Bool {
        self == .antigravity
    }

    /// The host whose model catalog and benchmark profiles apply to this app.
    public var catalogHost: TargetHostApp {
        self == .antigravity ? .antigravityIDE : self
    }

    public var displayName: String {
        switch self {
        case .codex: return "OpenAI Codex"
        case .claudeDesktop: return "Claude Code"
        case .antigravityIDE: return "Antigravity IDE"
        case .antigravity: return "Antigravity"
        case .zcode: return "zCode (GLM)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .codex: return "Codex"
        case .claudeDesktop: return "Claude Code"
        case .antigravityIDE: return "Antigravity IDE"
        case .antigravity: return "Antigravity"
        case .zcode: return "zCode"
        }
    }

    /// Label of this app's prompt bar switch in Settings.
    public var promptBarSettingTitle: String {
        switch self {
        case .codex: return "Codex"
        case .claudeDesktop: return "Claude"
        case .antigravityIDE: return "Antigravity IDE"
        case .antigravity: return "Antigravity"
        case .zcode: return "zCode (GLM)"
        }
    }
}

/// Which supported apps show the floating prompt bar. Every app is on until the user turns it off,
/// so an app added later starts enabled and an unreadable saved value never hides a bar.
public struct PromptBarSettings: Equatable, Sendable {
    public private(set) var disabledHosts: Set<TargetHostApp>

    public init(disabledHosts: Set<TargetHostApp> = []) {
        self.disabledHosts = disabledHosts
    }

    public func isEnabled(_ host: TargetHostApp) -> Bool {
        !disabledHosts.contains(host)
    }

    public mutating func setEnabled(_ enabled: Bool, for host: TargetHostApp) {
        if enabled {
            disabledHosts.remove(host)
        } else {
            disabledHosts.insert(host)
        }
    }

    /// Stored as the raw values of the disabled apps; unknown values are ignored.
    public var storedValue: [String] {
        disabledHosts.map(\.rawValue).sorted()
    }

    public init(storedValue: [String]?) {
        self.init(disabledHosts: Set((storedValue ?? []).compactMap(TargetHostApp.init(rawValue:))))
    }
}

/// Origin of an attachment detected in the host desktop app.
public enum PromptAttachmentSource: String, Codable, Equatable, Hashable, Sendable {
    case composer
    case conversation
}

/// Kind of attachment captured from the active composer or conversation.
public enum PromptAttachmentKind: String, Codable, Equatable, Hashable, Sendable {
    case image
    case file
}

/// Non-text attachment (staged image, chat media, or file context chip) captured alongside a draft.
public struct PromptAttachment: Codable, Equatable, Hashable, Sendable {
    public var kind: PromptAttachmentKind
    public var source: PromptAttachmentSource
    public var label: String
    public var mimeType: String?
    public var imageData: Data?
    public var width: Int?
    public var height: Int?

    public var hasImagePayload: Bool {
        kind == .image && !(imageData?.isEmpty ?? true)
    }

    public init(
        kind: PromptAttachmentKind,
        source: PromptAttachmentSource,
        label: String,
        mimeType: String? = nil,
        imageData: Data? = nil,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.kind = kind
        self.source = source
        self.label = label
        self.mimeType = mimeType
        self.imageData = imageData
        self.width = width
        self.height = height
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
    public var workspaceContext: String?
    public var attachments: [PromptAttachment]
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
        workspaceContext: String? = nil,
        attachments: [PromptAttachment] = [],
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
        self.workspaceContext = workspaceContext
        self.attachments = attachments
        self.capturedAt = capturedAt
    }

    public var hasNonEmptyPrompt: Bool {
        !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var imageAttachmentsWithData: [PromptAttachment] {
        attachments.filter(\.hasImagePayload)
    }

    public var fileAttachments: [PromptAttachment] {
        attachments.filter { $0.kind == .file }
    }

    public var hasVisualAttachments: Bool {
        attachments.contains { $0.kind == .image }
    }
}

/// Pure helpers for media sniffing, URI parsing, attachment selection, and context sizing.
public enum PromptMediaHelpers {
    public static func sniffImageMimeType(from data: Data, fallback: String = "image/png") -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "image/jpeg"
        }
        if bytes.count >= 4, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "image/png"
        }
        if bytes.count >= 4, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return "image/gif"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "image/webp"
        }
        return fallback
    }

    public static func decodeDataURIImage(_ rawURI: String) -> (mimeType: String, data: Data)? {
        let trimmed = rawURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("data:image/"),
              let commaIndex = trimmed.firstIndex(of: ",") else {
            return nil
        }
        let header = String(trimmed[..<commaIndex])
        guard header.lowercased().contains(";base64") else { return nil }
        let afterScheme = header.dropFirst("data:".count)
        let declaredMime = afterScheme.split(separator: ";").first.map { String($0).lowercased() } ?? "image/png"
        let base64Part = String(trimmed[trimmed.index(after: commaIndex)...])
        guard let data = Data(base64Encoded: base64Part, options: [.ignoreUnknownCharacters]),
              !data.isEmpty else {
            return nil
        }
        let realMime = sniffImageMimeType(from: data, fallback: declaredMime)
        return (realMime, data)
    }

    public static func localFileURL(fromAXURL raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("file://") {
            guard let url = URL(string: trimmed), url.isFileURL else { return nil }
            return url
        }
        if lower.hasPrefix("vscode-file://") {
            guard let components = URLComponents(string: trimmed),
                  !components.path.isEmpty,
                  components.path.hasPrefix("/") else {
                return nil
            }
            return URL(fileURLWithPath: components.path)
        }
        return nil
    }

    public static func promptReferencesVisualContext(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard !lower.isEmpty else { return false }

        let safeSubstrings = [
            "screenshot", "screen shot", "screen-shot",
            "bildschirmfoto", "angehängt", "angehangt",
            "ekran görüntü", "ekran goruntu", "görüntü", "goruntu",
            "fotoğraf", "fotograf", "diagram", "mockup", "wireframe",
            "attachment", "attached",
        ]
        if safeSubstrings.contains(where: { lower.contains($0) }) {
            return true
        }

        let exactTokens: Set<String> = [
            "image", "images", "picture", "pictures", "pic", "pics",
            "photo", "photos", "figure", "fig",
            "bild", "bilder", "bildes", "foto", "fotos", "anhang", "grafik", "abbildung",
            "resim", "resmi", "resimde", "resimdeki", "ekli", "eklenen", "ekteki", "ekran",
        ]
        let tokens = lower.components(separatedBy: CharacterSet.alphanumerics.inverted)
        return tokens.contains { exactTokens.contains($0) }
    }

    public static func selectAttachmentsForOptimization(
        from attachments: [PromptAttachment],
        promptText: String,
        maxVisionImages: Int = 4
    ) -> (visionImages: [PromptAttachment], metadataOnly: [PromptAttachment]) {
        guard maxVisionImages > 0 else { return ([], attachments) }
        let includeConversation = promptReferencesVisualContext(promptText)
        var visionImages: [PromptAttachment] = []
        var metadataOnly: [PromptAttachment] = []
        var conversationImagesAdded = 0

        for item in attachments where item.source == .composer && item.hasImagePayload {
            if visionImages.count < maxVisionImages {
                visionImages.append(item)
            } else {
                metadataOnly.append(item)
            }
        }

        for item in attachments where !(item.source == .composer && item.hasImagePayload) {
            if item.source == .conversation && item.hasImagePayload {
                if includeConversation && conversationImagesAdded < 2 && visionImages.count < maxVisionImages {
                    visionImages.append(item)
                    conversationImagesAdded += 1
                } else {
                    metadataOnly.append(item)
                }
            } else {
                metadataOnly.append(item)
            }
        }

        return (visionImages, metadataOnly)
    }

    public static func recommendedEvaluationContextLimit(forDraft draft: String) -> Int {
        let count = draft.trimmingCharacters(in: .whitespacesAndNewlines).count
        if count < 200 { return 10_000 }
        if count < 1_200 { return 5_000 }
        return 2_500
    }

    public static func parseAntigravityWorkspaceContext(windowTitle: String) -> String? {
        let trimmed = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let separator = trimmed.contains(" — ") ? " — " : (trimmed.contains(" - ") ? " - " : nil)
        guard let separator else {
            let lower = trimmed.lowercased()
            if lower == "antigravity" || lower == "antigravity ide" { return nil }
            return "Workspace: \(trimmed)"
        }
        var parts = trimmed.components(separatedBy: separator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if parts.count > 1, let last = parts.last?.lowercased(),
           last == "antigravity" || last == "antigravity ide" {
            parts.removeLast()
        }
        if parts.count >= 2 {
            return "Workspace: \(parts[0]) · Active tab: \(parts[1])"
        }
        if let single = parts.first {
            return "Workspace: \(single)"
        }
        return nil
    }
}
