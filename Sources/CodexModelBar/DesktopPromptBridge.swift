import AppKit
import ApplicationServices
import CodexModelBarCore
import CodexNativeControls

/// Reads the live prompt composer and conversation context, and safely replaces drafts
/// in both OpenAI Codex and Claude Desktop (Claude Code) without ever submitting the prompt.
enum DesktopPromptBridge {
    enum DraftReplaceResult {
        case replaced(previousText: String)
        case draftChanged(currentText: String)
        case cancelledForTyping
        case failed(String)
    }

    /// Reads the complete unsent prompt, current model/effort, usage indicator, workspace context, attachments, and optional conversation context.
    /// Must run on `AX.queue`.
    static func readPromptSnapshot(
        host: TargetHostApp,
        windowBounds: CGRect?,
        pid: pid_t,
        models: [CodexModel],
        includeContext: Bool,
        contextLimit: Int? = 24_000,
        includeAttachments: Bool = true,
        includeConversationImages: Bool = false
    ) -> PromptSnapshot? {
        AX.enableWebAccessibility(pid: pid)
        guard let window = targetWindow(pid: pid, matching: windowBounds) else { return nil }

        switch host {
        case .codex:
            var located = CodexUI.Cache.current(window: window, models: models, forceRefresh: true)
            if located.composer == nil {
                located.composer = CodexUI.focusedSpeedInput(in: window)
            }
            if located.composer == nil {
                // Chromium lazily populates AXWebArea right after AXManualAccessibility is enabled.
                if let ready = CodexControlWait.poll(timeout: 0.9, {
                    var cand = CodexUI.Cache.current(window: window, models: models, forceRefresh: true)
                    if cand.composer == nil {
                        cand.composer = CodexUI.focusedSpeedInput(in: window)
                    }
                    return cand.composer != nil ? cand : nil
                }) {
                    located = ready
                }
            }
            guard let composer = located.composer else { return nil }
            let promptText = readFullComposerText(composer)
            let effectiveLimit = contextLimit ?? PromptMediaHelpers.recommendedEvaluationContextLimit(forDraft: promptText)
            let buttonTitle = located.modelButton.map(AX.title) ?? ""
            let selection = CurrentModelMatcher.selection(forButtonTitle: buttonTitle, among: models)
            let displayName = models.first { $0.id == selection.modelID }?.displayName ?? selection.modelID
            let sessionTitle = AX.title(window).trimmingCharacters(in: .whitespacesAndNewlines)
            let context = includeContext ? readCodexConversationContext(near: composer, maxChars: effectiveLimit) : nil
            let workspace = AttachmentExtractor.extractWorkspaceContext(host: .codex, window: window)
            let attachments = includeAttachments
                ? AttachmentExtractor.extractAttachments(
                    host: .codex,
                    window: window,
                    composer: composer,
                    includeConversationImages: includeConversationImages
                )
                : []
            logSnapshot(host: .codex, promptText: promptText, context: context, attachments: attachments)
            return PromptSnapshot(
                host: .codex,
                promptText: promptText,
                currentModelID: selection.modelID,
                currentModelDisplayName: displayName,
                currentEffort: selection.effort,
                usageNotice: nil,
                sessionTitle: sessionTitle.isEmpty ? nil : sessionTitle,
                conversationContext: context,
                workspaceContext: workspace,
                attachments: attachments
            )

        case .claudeDesktop:
            var located = ClaudeDesktopUI.locate(in: window)
            if located.composer == nil {
                if let ready = CodexControlWait.poll(timeout: 0.9, {
                    let cand = ClaudeDesktopUI.locate(in: window)
                    return cand.composer != nil ? cand : nil
                }) {
                    located = ready
                }
            }
            guard let composer = located.composer else { return nil }
            let promptText = readFullComposerText(composer)
            let effectiveLimit = contextLimit ?? PromptMediaHelpers.recommendedEvaluationContextLimit(forDraft: promptText)
            let buttonTitle = located.modelButton.map(AX.title) ?? ""
            let selection = ClaudeModelParsing.selection(forButtonTitle: buttonTitle, among: models)
            let displayName = models.first { $0.id == selection.modelID }?.displayName ?? selection.modelID
            let usageText = located.usageButton.map(AX.title)
            let context = includeContext ? ClaudeDesktopUI.readConversationContext(in: window, excluding: composer, maxChars: effectiveLimit) : nil
            let workspace = AttachmentExtractor.extractWorkspaceContext(host: .claudeDesktop, window: window)
            let attachments = includeAttachments
                ? AttachmentExtractor.extractAttachments(
                    host: .claudeDesktop,
                    window: window,
                    composer: composer,
                    includeConversationImages: includeConversationImages
                )
                : []
            logSnapshot(host: .claudeDesktop, promptText: promptText, context: context, attachments: attachments)
            return PromptSnapshot(
                host: .claudeDesktop,
                promptText: promptText,
                currentModelID: selection.modelID,
                currentModelDisplayName: displayName,
                currentEffort: selection.effort,
                usageNotice: (usageText?.isEmpty == false) ? usageText : nil,
                sessionTitle: located.sessionTitle,
                conversationContext: context,
                workspaceContext: workspace,
                attachments: attachments
            )

        case .antigravityIDE:
            var located = AntigravityIDEUI.locate(in: window)
            if located.composer == nil {
                if let ready = CodexControlWait.poll(timeout: 0.9, {
                    let cand = AntigravityIDEUI.locate(in: window)
                    return cand.composer != nil ? cand : nil
                }) {
                    located = ready
                }
            }
            guard let composer = located.composer else { return nil }
            let promptText = readFullComposerText(composer)
            let effectiveLimit = contextLimit ?? PromptMediaHelpers.recommendedEvaluationContextLimit(forDraft: promptText)
            let buttonLabel = located.modelButton.map(AntigravityIDEUI.modelButtonLabel) ?? ""
            let selection = AntigravityModelParsing.selection(forButtonDescription: buttonLabel, among: models)
            let displayName = models.first { $0.id == selection.modelID }?.displayName ?? selection.modelID
            let context = includeContext ? AntigravityIDEUI.readConversationContext(near: composer, maxChars: effectiveLimit) : nil
            let workspace = AttachmentExtractor.extractWorkspaceContext(host: .antigravityIDE, window: window)
            let attachments = includeAttachments
                ? AttachmentExtractor.extractAttachments(
                    host: .antigravityIDE,
                    window: window,
                    composer: composer,
                    includeConversationImages: includeConversationImages
                )
                : []
            logSnapshot(host: .antigravityIDE, promptText: promptText, context: context, attachments: attachments)
            return PromptSnapshot(
                host: .antigravityIDE,
                promptText: promptText,
                currentModelID: selection.modelID,
                currentModelDisplayName: displayName,
                currentEffort: selection.effort,
                usageNotice: nil,
                sessionTitle: located.sessionTitle,
                conversationContext: context,
                workspaceContext: workspace,
                attachments: attachments
            )
        }
    }

    private static func logSnapshot(
        host: TargetHostApp,
        promptText: String,
        context: String?,
        attachments: [PromptAttachment]
    ) {
        let imgCount = attachments.filter { $0.kind == .image }.count
        let fileCount = attachments.filter { $0.kind == .file }.count
        let imageBytes = attachments.reduce(0) { $0 + ($1.imageData?.count ?? 0) }
        Log.info("prompt-snapshot host=\(host.shortLabel.lowercased()) chars=\(promptText.count) contextChars=\(context?.count ?? 0) images=\(imgCount) files=\(fileCount) imageBytes=\(imageBytes)")
    }

    /// Reads the real text inside an AXTextArea, normalizing Chromium/ProseMirror placeholder quirks.
    static func readFullComposerText(_ composer: AXUIElement) -> String {
        let title = AX.title(composer)
        let placeholder = AX.string(composer, "AXPlaceholderValue")
        let directValue: String? = AX.attribute(composer, kAXValueAttribute)
        var cleaned = ClaudeModelParsing.cleanComposerText(value: directValue, title: title, placeholder: placeholder)
        if cleaned.isEmpty {
            // Some rich-text nodes store paragraphs in child AXStaticText elements.
            let childrenText = AX.all(in: composer, limit: 300) { AX.role($0) == kAXStaticTextRole as String }
                .map { AX.string($0, kAXValueAttribute) }
                .joined(separator: "\n")
            if !childrenText.isEmpty {
                cleaned = ClaudeModelParsing.cleanComposerText(value: childrenText, title: title, placeholder: placeholder)
            }
        }
        return cleaned
    }

    /// Replaces the composer draft safely via Cmd+A -> Cmd+V (preserving user clipboard), never submitting.
    /// Must run on `AX.queue`.
    static func replaceDraft(
        with newText: String,
        expectedOriginal: String?,
        force: Bool,
        host: TargetHostApp,
        windowBounds: CGRect?,
        app: NSRunningApplication,
        models: [CodexModel]
    ) -> DraftReplaceResult {
        let pid = app.processIdentifier
        let started = ProcessInfo.processInfo.systemUptime
        guard !Keyboard.userInteracted(since: started) else { return .cancelledForTyping }
        AX.enableWebAccessibility(pid: pid)

        if let windowBounds {
            CodexWindowTracker.raise(windowAt: windowBounds, pid: pid)
        }
        guard let window = targetWindow(pid: pid, matching: windowBounds) else {
            return .failed("Target window is unavailable")
        }

        let composer: AXUIElement?
        switch host {
        case .codex:
            let located = CodexUI.Cache.current(window: window, models: models, forceRefresh: true)
            composer = located.composer ?? CodexUI.focusedSpeedInput(in: window)
        case .claudeDesktop:
            composer = ClaudeDesktopUI.locate(in: window).composer
        case .antigravityIDE:
            composer = AntigravityIDEUI.locate(in: window).composer
        }
        guard let composer else {
            return .failed("Could not locate the active prompt composer")
        }

        let currentText = readFullComposerText(composer)
        if !force, let expectedOriginal,
           normalizeLineEndings(currentText) != normalizeLineEndings(expectedOriginal) {
            return .draftChanged(currentText: currentText)
        }

        guard CodexInputFocus.activate(app, canFocus: { !Keyboard.userInteracted(since: started) }) else {
            return .failed("Could not activate \(host.shortLabel)")
        }

        guard focusComposer(composer, pid: pid, since: started) else {
            return Keyboard.userInteracted(since: started) ? .cancelledForTyping : .failed("Could not focus prompt input")
        }

        let selectAllKey = letterKeyCode("a", flags: .maskCommand) ?? 0
        if newText.isEmpty {
            if currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Log.info("draft-replace host=\(host.rawValue) already-empty")
                return .replaced(previousText: currentText)
            }
            guard Keyboard.pressUnlessInteracted(selectAllKey, flags: .maskCommand, pid: pid, since: started) else {
                return .cancelledForTyping
            }
            usleep(45_000)
            guard Keyboard.pressUnlessInteracted(Keyboard.backspace, pid: pid, since: started) else {
                return .cancelledForTyping
            }
            var cleared = CodexControlWait.until(timeout: 0.7) {
                normalizeLineEndings(readFullComposerText(composer)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if !cleared {
                let status = AXUIElementSetAttributeValue(composer, kAXValueAttribute as CFString, "" as CFString)
                if status == .success {
                    cleared = CodexControlWait.until(timeout: 0.35) {
                        normalizeLineEndings(readFullComposerText(composer)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                }
            }
            guard cleared else {
                return .failed("Could not verify cleared prompt text in \(host.shortLabel)")
            }
            Log.info("draft-replace host=\(host.rawValue) before-chars=\(currentText.count) after-chars=0")
            return .replaced(previousText: currentText)
        }

        let snapshot = capturePasteboard()
        let changeCountAfterWrite = writePasteboardString(newText)

        let pasteKey = letterKeyCode("v", flags: .maskCommand) ?? 9

        guard Keyboard.pressUnlessInteracted(selectAllKey, flags: .maskCommand, pid: pid, since: started) else {
            restorePasteboardIfUnchanged(snapshot, expectedChangeCount: changeCountAfterWrite)
            return .cancelledForTyping
        }
        usleep(45_000)
        guard Keyboard.pressUnlessInteracted(pasteKey, flags: .maskCommand, pid: pid, since: started) else {
            restorePasteboardIfUnchanged(snapshot, expectedChangeCount: changeCountAfterWrite)
            return .cancelledForTyping
        }

        let expectedNormalized = normalizeLineEndings(newText).trimmingCharacters(in: .whitespacesAndNewlines)
        var verified = CodexControlWait.until(timeout: 0.7) {
            let live = normalizeLineEndings(readFullComposerText(composer)).trimmingCharacters(in: .whitespacesAndNewlines)
            return live == expectedNormalized
        }

        if !verified {
            // Fallback for hosts/fields where AXValue is directly settable.
            let status = AXUIElementSetAttributeValue(composer, kAXValueAttribute as CFString, newText as CFString)
            if status == .success {
                verified = CodexControlWait.until(timeout: 0.35) {
                    let live = normalizeLineEndings(readFullComposerText(composer)).trimmingCharacters(in: .whitespacesAndNewlines)
                    return live == expectedNormalized
                }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            restorePasteboardIfUnchanged(snapshot, expectedChangeCount: changeCountAfterWrite)
        }

        guard verified else {
            return .failed("Could not verify replaced prompt text in \(host.shortLabel)")
        }
        Log.info("draft-replace host=\(host.rawValue) before-chars=\(currentText.count) after-chars=\(newText.count)")
        return .replaced(previousText: currentText)
    }

    // MARK: - Helpers

    static func targetWindow(pid: pid_t, matching bounds: CGRect?) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        if let bounds, let windows: [AXUIElement] = AX.attribute(app, kAXWindowsAttribute) {
            if let match = windows.first(where: {
                CodexWindowTracker.axFrame($0).map { CodexWindowTracker.sameFrame($0, bounds) } ?? false
            }) {
                return match
            }
        }
        return AX.focusedWindow(pid: pid)
    }

    private static func focusComposer(_ composer: AXUIElement, pid: pid_t, since started: TimeInterval) -> Bool {
        if AX.isFocused(composer), AX.keyboardOwnerPID() == pid { return true }
        _ = AXUIElementSetAttributeValue(composer, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if CodexControlWait.until(timeout: 0.3, {
            !Keyboard.userInteracted(since: started)
                && AX.keyboardOwnerPID() == pid
                && (AX.isFocused(composer) || CodexUI.composerHasFocus(composer, pid: pid))
        }) {
            return true
        }
        guard !Keyboard.userInteracted(since: started) else { return false }
        _ = AX.press(composer)
        return CodexControlWait.until(timeout: 0.4) {
            !Keyboard.userInteracted(since: started)
                && AX.keyboardOwnerPID() == pid
                && (AX.isFocused(composer) || CodexUI.composerHasFocus(composer, pid: pid))
        }
    }

    private static func readCodexConversationContext(near composer: AXUIElement, maxChars: Int) -> String? {
        guard let root = ConversationExcerpt.ancestor(of: composer, matching: { node in
            AX.string(node, kAXSubroleAttribute) == "AXLandmarkRegion"
                && (AX.string(node, kAXDescriptionAttribute) == "Conversation" || AX.title(node) == "Conversation")
        }) else { return nil }
        return ConversationExcerpt.read(from: root, excluding: composer, maxChars: maxChars)
    }

    private static func normalizeLineEndings(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n")
    }

    private static func letterKeyCode(_ letter: String, flags: CGEventFlags) -> CGKeyCode? {
        if Thread.isMainThread {
            return CodexShortcuts.letterKeyCode(letter, flags: flags)
        }
        return DispatchQueue.main.sync {
            CodexShortcuts.letterKeyCode(letter, flags: flags)
        }
    }

    private struct PasteboardSnapshot {
        let items: [[NSPasteboard.PasteboardType: Data]]
    }

    private static func capturePasteboard() -> PasteboardSnapshot {
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            let items: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
                var dict: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type) {
                        dict[type] = data
                    }
                }
                return dict
            }
            return PasteboardSnapshot(items: items)
        }
    }

    private static func writePasteboardString(_ text: String) -> Int {
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            return pb.changeCount
        }
    }

    private static func restorePasteboardIfUnchanged(_ snapshot: PasteboardSnapshot, expectedChangeCount: Int) {
        let work = {
            let pb = NSPasteboard.general
            guard pb.changeCount == expectedChangeCount else { return }
            pb.clearContents()
            let restoredItems: [NSPasteboardItem] = snapshot.items.compactMap { dict in
                guard !dict.isEmpty else { return nil }
                let item = NSPasteboardItem()
                for (type, data) in dict {
                    item.setData(data, forType: type)
                }
                return item
            }
            if !restoredItems.isEmpty {
                pb.writeObjects(restoredItems)
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}
