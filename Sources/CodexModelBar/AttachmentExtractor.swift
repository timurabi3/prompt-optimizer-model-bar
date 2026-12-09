import AppKit
import ApplicationServices
import CodexModelBarCore
import CodexNativeControls
import ImageIO

/// Extracts active workspace/tab context and non-text attachments (images & file chips)
/// from macOS Accessibility trees of Antigravity IDE, Antigravity, zCode, OpenAI Codex Desktop, and Claude Desktop.
enum AttachmentExtractor {
    private static let maxLocalFileBytes = 20 * 1024 * 1024
    private static let maxVisionEdge = 1280
    private static let maxVisionBytes = 512_000

    private static let knownCodeOrDocExtensions: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "py", "go", "rs", "java", "kt", "c", "cc", "cpp", "h", "hpp", "m", "mm",
        "json", "yaml", "yml", "toml", "xml", "plist", "md", "txt", "log", "csv", "sql", "sh", "zsh", "bash",
        "html", "css", "scss", "rb", "php", "cs", "dart", "pdf", "env", "conf", "ini", "lock",
    ]

    private static let ignoredChipLabels: Set<String> = [
        "add context", "add files and more", "change permissions", "dictate", "send",
        "cancel", "cancel (⌃c)", "hinzufügen", "reset usage", "upgrade", "select model",
    ]

    static func extractWorkspaceContext(host: TargetHostApp, window: AXUIElement) -> String? {
        switch host {
        case .zcode:
            return ZCodeUI.workspaceContext(from: ZCodeUI.locate(in: window).workspaceButton)

        case .antigravityIDE, .antigravity:
            let title = AX.title(window).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.hasSuffix("..."), !title.hasSuffix("…"),
               let parsed = PromptMediaHelpers.parseAntigravityWorkspaceContext(windowTitle: title), !parsed.isEmpty {
                return parsed
            }
            // Standalone Antigravity Desktop truncates AXWindow titles with `...` while AXWebArea carries the full title.
            if let webAreaTitle = AX.all(in: window, limit: 80, where: { AX.role($0) == "AXWebArea" })
                .map({ AX.title($0).trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty }),
               let parsed = PromptMediaHelpers.parseAntigravityWorkspaceContext(windowTitle: webAreaTitle),
               !parsed.isEmpty {
                return parsed
            }
            if let parsed = PromptMediaHelpers.parseAntigravityWorkspaceContext(windowTitle: title), !parsed.isEmpty {
                return parsed
            }
            return documentContext(from: window)

        case .codex:
            var stack = [window]
            var visited = 0
            while let node = stack.popLast(), visited < 600 {
                visited += 1
                let subrole = AX.string(node, kAXSubroleAttribute)
                if subrole == "AXLandmarkRegion" && AX.string(node, kAXDescriptionAttribute) == "Conversation" {
                    continue
                }
                let role = AX.role(node)
                if role == kAXTextAreaRole as String { continue }

                for candidate in [AX.title(node), AX.string(node, kAXDescriptionAttribute)] {
                    let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.hasPrefix("Project: "), trimmed.count > "Project: ".count {
                        return trimmed
                    }
                }
                if role != kAXStaticTextRole as String {
                    stack.append(contentsOf: AX.children(node).reversed())
                }
            }
            return documentContext(from: window)

        case .claudeDesktop:
            if let doc = documentContext(from: window) {
                return doc
            }
            let title = AX.title(window).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty && title.lowercased() != "claude" {
                return title
            }
            return nil
        }
    }

    static func extractAttachments(
        host: TargetHostApp,
        window: AXUIElement,
        composer: AXUIElement,
        includeConversationImages: Bool
    ) -> [PromptAttachment] {
        var collected: [PromptAttachment] = []
        var seenSignatures = Set<String>()

        if let container = locateComposerContainer(host: host, composer: composer) {
            scanComposerContainer(
                container,
                excluding: composer,
                into: &collected,
                seenSignatures: &seenSignatures
            )
        }

        if includeConversationImages,
           let chatRoot = locateConversationRoot(host: host, window: window, composer: composer) {
            let chatImages = scanConversationImages(
                in: chatRoot,
                excluding: composer,
                seenSignatures: &seenSignatures,
                maxImages: 3
            )
            collected.append(contentsOf: chatImages)
        }

        return collected
    }

    // MARK: - Workspace & Container Locators

    private static func documentContext(from window: AXUIElement) -> String? {
        let doc = AX.string(window, kAXDocumentAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !doc.isEmpty else { return nil }
        if let url = PromptMediaHelpers.localFileURL(fromAXURL: doc) {
            return "File: \(url.lastPathComponent)"
        }
        return doc
    }

    private static func locateComposerContainer(host: TargetHostApp, composer: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = composer
        var fallback: AXUIElement?

        for level in 1...8 {
            guard let parent = current.flatMap(AX.parent) else { break }
            current = parent
            let subrole = AX.string(parent, kAXSubroleAttribute)
            if subrole == "AXLandmarkRegion" {
                break
            }
            let classes = ((AX.attribute(parent, "AXDOMClassList") as [String]?) ?? []).map { $0.lowercased() }
            switch host {
            case .zcode:
                // zCode's composer card (`rounded-2xl bg-input`) holds the staged files and the toolbar.
                if classes.contains("bg-input") {
                    return parent
                }
            case .antigravityIDE, .antigravity:
                if classes.contains(where: { $0.contains("surface-composer") }) {
                    if classes.contains(where: { $0.contains("surface-composer-card") }) {
                        return parent
                    }
                    fallback = parent
                }
            case .claudeDesktop:
                if classes.contains(where: { $0.contains("bg-surface-popover") || $0.contains("approval-dock") }) {
                    return parent
                }
            case .codex:
                break
            }
            if level == 3 && fallback == nil {
                fallback = parent
            }
        }
        return fallback ?? current
    }

    private static func locateConversationRoot(
        host: TargetHostApp,
        window: AXUIElement,
        composer: AXUIElement
    ) -> AXUIElement? {
        switch host {
        case .antigravityIDE, .antigravity, .zcode:
            return ConversationExcerpt.ancestor(of: composer, matching: { AX.role($0) == "AXWebArea" })
        case .codex:
            return ConversationExcerpt.ancestor(of: composer, matching: { node in
                AX.string(node, kAXSubroleAttribute) == "AXLandmarkRegion"
                    && (AX.string(node, kAXDescriptionAttribute) == "Conversation" || AX.title(node) == "Conversation")
            })
        case .claudeDesktop:
            return AX.first(in: window, limit: 3_000) { node in
                AX.role(node) == "AXGroup" && AX.title(node) == "Chat messages"
            }
        }
    }

    // MARK: - Composer & Chat Scanning

    private static func scanComposerContainer(
        _ container: AXUIElement,
        excluding composer: AXUIElement,
        into results: inout [PromptAttachment],
        seenSignatures: inout Set<String>
    ) {
        var stack = [container]
        var visited = 0

        while let node = stack.popLast(), visited < 200 {
            visited += 1
            if CFEqual(node, composer) { continue }

            let role = AX.role(node)
            if role == kAXImageRole as String {
                if let attachment = buildImageAttachment(from: node, source: .composer, allowSmallURLImage: true) {
                    let sig = attachmentSignature(attachment, rawURL: rawURLAttribute(node))
                    if seenSignatures.insert(sig).inserted {
                        results.append(attachment)
                    }
                }
                continue
            }

            if role == kAXButtonRole as String || role == "AXLink" || role == "AXGroup" || role == kAXStaticTextRole as String {
                if let fileChip = detectFileChip(from: node) {
                    let sig = "file:\(fileChip.label.lowercased())"
                    if seenSignatures.insert(sig).inserted {
                        results.append(fileChip)
                    }
                }
            }

            stack.append(contentsOf: AX.children(node).reversed())
        }
    }

    private static func scanConversationImages(
        in chatRoot: AXUIElement,
        excluding composer: AXUIElement,
        seenSignatures: inout Set<String>,
        maxImages: Int
    ) -> [PromptAttachment] {
        var stack = [chatRoot]
        var visited = 0
        var newestFirst: [PromptAttachment] = []

        while let node = stack.popLast(), visited < 2_500, newestFirst.count < maxImages {
            visited += 1
            if CFEqual(node, composer) { continue }
            let role = AX.role(node)
            if role == kAXTextAreaRole as String { continue }

            if role == kAXImageRole as String {
                if let attachment = buildImageAttachment(from: node, source: .conversation, allowSmallURLImage: false) {
                    let sig = attachmentSignature(attachment, rawURL: rawURLAttribute(node))
                    if seenSignatures.insert(sig).inserted {
                        newestFirst.append(attachment)
                    }
                }
                continue
            }

            // Push in forward order so popLast() traverses newest chat nodes first.
            stack.append(contentsOf: AX.children(node))
        }

        return newestFirst.reversed()
    }

    // MARK: - Image & File Extraction

    private static func buildImageAttachment(
        from node: AXUIElement,
        source: PromptAttachmentSource,
        allowSmallURLImage: Bool
    ) -> PromptAttachment? {
        let classes = (AX.attribute(node, "AXDOMClassList") as [String]?) ?? []
        if classes.contains(where: { $0.contains("ModelPickerTriggerInlineModeIcon") }) {
            return nil
        }

        let rawURL = rawURLAttribute(node)
        let desc = AX.string(node, kAXDescriptionAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
        let title = AX.title(node).trimmingCharacters(in: .whitespacesAndNewlines)
        let frame = CodexWindowTracker.axFrame(node)
        let maxDim = frame.map { max($0.width, $0.height) } ?? 0
        let minDim = frame.map { min($0.width, $0.height) } ?? 0

        let lowerDesc = desc.lowercased()
        let isExplicitMediaDesc = lowerDesc.contains("uploaded")
            || lowerDesc.contains("screenshot")
            || lowerDesc.contains("attachment")
            || lowerDesc.contains("attached")
            || lowerDesc.contains("media")
            || lowerDesc.contains("preview")
            || lowerDesc.contains("image")

        // Skip tiny UI icons and small rounded user avatars (`28x28` rounded-full in Antigravity).
        if classes.contains(where: { $0 == "rounded-full" }) && maxDim > 0 && maxDim <= 40 {
            return nil
        }
        if source == .conversation {
            if !isExplicitMediaDesc && maxDim > 0 && maxDim < 40 {
                return nil
            }
            if rawURL.isEmpty && !isExplicitMediaDesc && minDim < 40 {
                return nil
            }
        } else {
            let hasImageURL = !rawURL.isEmpty
            if !allowSmallURLImage && minDim < 36 {
                return nil
            }
            if !hasImageURL && minDim < 36 && !isExplicitMediaDesc {
                return nil
            }
            if maxDim > 0 && maxDim <= 28 && !hasImageURL {
                return nil
            }
        }

        let label = preferredImageLabel(desc: desc, title: title, rawURL: rawURL, source: source)

        if let decoded = PromptMediaHelpers.decodeDataURIImage(rawURL) {
            let resized = resizeImageForVision(decoded.data, mimeType: decoded.mimeType)
            return PromptAttachment(
                kind: .image,
                source: source,
                label: label,
                mimeType: resized.mimeType,
                imageData: resized.data,
                width: resized.width,
                height: resized.height
            )
        }

        if let fileURL = PromptMediaHelpers.localFileURL(fromAXURL: rawURL),
           let data = readBoundedImageFile(at: fileURL) {
            let sniffed = PromptMediaHelpers.sniffImageMimeType(from: data, fallback: mimeTypeForFileExtension(fileURL.pathExtension))
            let resized = resizeImageForVision(data, mimeType: sniffed)
            return PromptAttachment(
                kind: .image,
                source: source,
                label: fileURL.lastPathComponent.isEmpty ? label : fileURL.lastPathComponent,
                mimeType: resized.mimeType,
                imageData: resized.data,
                width: resized.width,
                height: resized.height
            )
        }

        // Metadata-only fallback for `blob:` URLs or preview AXImage nodes without accessible raw bytes.
        let isBlob = rawURL.lowercased().hasPrefix("blob:")
        if isBlob || minDim >= 36 || isExplicitMediaDesc {
            let w = frame.map { Int($0.width.rounded()) }
            let h = frame.map { Int($0.height.rounded()) }
            return PromptAttachment(
                kind: .image,
                source: source,
                label: label,
                mimeType: nil,
                imageData: nil,
                width: (w ?? 0) > 0 ? w : nil,
                height: (h ?? 0) > 0 ? h : nil
            )
        }

        return nil
    }

    private static func detectFileChip(from node: AXUIElement) -> PromptAttachment? {
        let rawURL = rawURLAttribute(node)
        if let fileURL = PromptMediaHelpers.localFileURL(fromAXURL: rawURL), !isImageExtension(fileURL.pathExtension) {
            let name = fileURL.lastPathComponent
            if !name.isEmpty {
                return PromptAttachment(kind: .file, source: .composer, label: name)
            }
        }

        for candidate in [AX.title(node), AX.string(node, kAXDescriptionAttribute)] {
            let cleaned = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, cleaned.count <= 140 else { continue }
            let lower = cleaned.lowercased()
            if ignoredChipLabels.contains(lower) || lower.hasPrefix("select model") || lower.hasPrefix("model:") {
                continue
            }
            if lower.hasPrefix("remove ") || lower.hasPrefix("detach ") {
                let prefixLen = lower.hasPrefix("remove ") ? "remove ".count : "detach ".count
                let target = String(cleaned.dropFirst(prefixLen))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if looksLikeFileName(target) {
                    return PromptAttachment(kind: .file, source: .composer, label: target)
                }
            } else if looksLikeFileName(cleaned) {
                return PromptAttachment(kind: .file, source: .composer, label: cleaned)
            }
        }
        return nil
    }

    private static func looksLikeFileName(_ text: String) -> Bool {
        guard !text.contains("\n"), !text.contains(" ") || text.contains("/") else { return false }
        let last = (text as NSString).lastPathComponent
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return false }
        let ext = String(last[last.index(after: dot)...]).lowercased()
        return knownCodeOrDocExtensions.contains(ext)
    }

    private static func isImageExtension(_ ext: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains(ext.lowercased())
    }

    private static func mimeTypeForFileExtension(_ ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        default: return "image/png"
        }
    }

    private static func preferredImageLabel(
        desc: String,
        title: String,
        rawURL: String,
        source: PromptAttachmentSource
    ) -> String {
        if !desc.isEmpty { return desc }
        if !title.isEmpty { return title }
        if let fileURL = PromptMediaHelpers.localFileURL(fromAXURL: rawURL), !fileURL.lastPathComponent.isEmpty {
            return fileURL.lastPathComponent
        }
        return source == .composer ? "Attached composer image" : "Conversation image"
    }

    private static func rawURLAttribute(_ node: AXUIElement) -> String {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, kAXURLAttribute as CFString, &val) == .success,
              let val else {
            return ""
        }
        if let url = val as? URL { return url.absoluteString }
        if let str = val as? String { return str }
        return ""
    }

    private static func readBoundedImageFile(at url: URL) -> Data? {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let fileSize = values.fileSize,
              fileSize > 0, fileSize <= maxLocalFileBytes else {
            return nil
        }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    private static func attachmentSignature(_ attachment: PromptAttachment, rawURL: String) -> String {
        if let data = attachment.imageData, !data.isEmpty {
            let prefix = data.prefix(24).base64EncodedString()
            let suffix = data.suffix(24).base64EncodedString()
            return "img:\(data.count):\(prefix):\(suffix)"
        }
        if !rawURL.isEmpty {
            return "url:\(rawURL.prefix(120))"
        }
        return "meta:\(attachment.source.rawValue):\(attachment.label.lowercased())"
    }

    static func resizeImageForVision(
        _ data: Data,
        mimeType: String,
        maxEdge: Int = maxVisionEdge,
        maxBytes: Int = maxVisionBytes
    ) -> (data: Data, mimeType: String, width: Int?, height: Int?) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return (data, mimeType, nil, nil)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let origW = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let origH = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        let origMax = max(origW ?? 0, origH ?? 0)

        let supportsDirect = mimeType == "image/png" || mimeType == "image/jpeg"
        if supportsDirect && data.count <= maxBytes && (origMax == 0 || origMax <= maxEdge) {
            return (data, mimeType, origW, origH)
        }

        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return (data, mimeType, origW, origH)
        }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        if mimeType == "image/png",
           let pngData = rep.representation(using: .png, properties: [:]),
           pngData.count <= maxBytes {
            return (pngData, "image/png", cgImage.width, cgImage.height)
        }

        for quality in [0.82, 0.65] {
            if let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]),
               jpegData.count <= maxBytes || quality == 0.65 {
                return (jpegData, "image/jpeg", cgImage.width, cgImage.height)
            }
        }

        return (data, mimeType, origW, origH)
    }
}
