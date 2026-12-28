import AppKit
import ApplicationServices
import CodexModelBarCore
import CodexNativeControls

/// Reads the live prompt composer and conversation context, and safely replaces drafts
/// in OpenAI Codex, Claude Desktop (Claude Code), Antigravity IDE, Antigravity and zCode without ever submitting the prompt.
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
        AX.enableWebAccessibility(pid: pid, includeEnhancedUI: host.prefersEnhancedWebAccessibility)
        guard let window = targetWindow(pid: pid, matching: windowBounds) else { return nil }
        _ = AX.enableWebAccessibilityIfNeeded(pid: pid, window: window, preferEnhancedUI: host.prefersEnhancedWebAccessibility)
        let runningApp = NSRunningApplication(processIdentifier: pid)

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
            guard let composer = located.composer ?? locateFallbackComposer(in: window, pid: pid, host: .codex) else { return nil }
            let promptText = readFullComposerText(composer, pid: pid, app: runningApp, allowClipboardFallback: true)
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
                _ = AX.enableWebAccessibilityIfNeeded(pid: pid, window: window)
                if let ready = CodexControlWait.poll(timeout: 0.9, {
                    let cand = ClaudeDesktopUI.locate(in: window)
                    return cand.composer != nil ? cand : nil
                }) {
                    located = ready
                }
            }
            guard let composer = located.composer ?? locateFallbackComposer(in: window, pid: pid, host: .claudeDesktop) else { return nil }
            let promptText = readFullComposerText(composer, pid: pid, app: runningApp, allowClipboardFallback: true)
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

        case .antigravityIDE, .antigravity:
            var located = AntigravityIDEUI.locate(in: window, host: host)
            if located.composer == nil {
                // Standalone Antigravity Desktop 2.0 (and newer Chromium shells) can take a beat
                // to hydrate AXWebArea immediately after AXEnhancedUserInterface is enabled.
                AX.enableWebAccessibility(pid: pid, includeEnhancedUI: true)
                if let ready = CodexControlWait.poll(timeout: 1.2, {
                    let cand = AntigravityIDEUI.locate(in: window, host: host)
                    return cand.composer != nil ? cand : nil
                }) {
                    located = ready
                }
            }
            guard let composer = located.composer ?? locateFallbackComposer(in: window, pid: pid, host: host) else { return nil }
            let promptText = readFullComposerText(composer, pid: pid, app: runningApp, allowClipboardFallback: true)
            let effectiveLimit = contextLimit ?? PromptMediaHelpers.recommendedEvaluationContextLimit(forDraft: promptText)
            let buttonLabel = located.modelButton.map(AntigravityIDEUI.modelButtonLabel) ?? ""
            let selection = AntigravityModelParsing.selection(forButtonDescription: buttonLabel, among: models)
            let displayName = models.first { $0.id == selection.modelID }?.displayName ?? selection.modelID
            let context = includeContext ? AntigravityIDEUI.readConversationContext(near: composer, maxChars: effectiveLimit) : nil
            let workspace = AttachmentExtractor.extractWorkspaceContext(host: host, window: window)
            let attachments = includeAttachments
                ? AttachmentExtractor.extractAttachments(
                    host: host,
                    window: window,
                    composer: composer,
                    includeConversationImages: includeConversationImages
                )
                : []
            logSnapshot(host: host, promptText: promptText, context: context, attachments: attachments)
            return PromptSnapshot(
                host: host,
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

        case .zcode:
            var located = ZCodeUI.locate(in: window)
            if located.composer == nil {
                _ = AX.enableWebAccessibilityIfNeeded(pid: pid, window: window)
                if let ready = CodexControlWait.poll(timeout: 1.2, {
                    let cand = ZCodeUI.locate(in: window)
                    return cand.composer != nil ? cand : nil
                }) {
                    located = ready
                }
            }
            guard let composer = located.composer ?? locateFallbackComposer(in: window, pid: pid, host: .zcode) else { return nil }
            let promptText = readFullComposerText(composer, pid: pid, app: runningApp, allowClipboardFallback: true)
            let effectiveLimit = contextLimit ?? PromptMediaHelpers.recommendedEvaluationContextLimit(forDraft: promptText)
            let buttonLabel = located.modelButton.map(ZCodeUI.buttonLabel) ?? ""
            let selection = ZCodeModelParsing.selection(forButtonLabel: buttonLabel, among: models)
            let fallbackSplit = ZCodeModelParsing.splitEffort(from: buttonLabel)
            let displayName: String? = models.first { $0.id == selection.modelID }?.displayName
                ?? selection.modelID
                ?? (fallbackSplit.name.isEmpty ? nil : fallbackSplit.name)
            let resolvedEffort = selection.effort ?? fallbackSplit.effort
            let context = includeContext ? ZCodeUI.readConversationContext(near: composer, maxChars: effectiveLimit) : nil
            let workspace = ZCodeUI.workspaceContext(from: located.workspaceButton)
            let attachments = includeAttachments
                ? AttachmentExtractor.extractAttachments(
                    host: .zcode,
                    window: window,
                    composer: composer,
                    includeConversationImages: includeConversationImages
                )
                : []
            logSnapshot(host: .zcode, promptText: promptText, context: context, attachments: attachments)
            return PromptSnapshot(
                host: .zcode,
                promptText: promptText,
                currentModelID: selection.modelID,
                currentModelDisplayName: displayName,
                currentEffort: resolvedEffort,
                usageNotice: nil,
                sessionTitle: nil,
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

    /// Reads the real text inside an AXTextArea, normalizing Chromium/ProseMirror/Lexical placeholder quirks.
    /// Falls back through `AXValue` -> `AXStringForRange` -> child `AXStaticText` -> non-destructive clipboard copy
    /// when a custom webview reports non-empty length or hides `AXValue`.
    static func readFullComposerText(
        _ composer: AXUIElement,
        pid: pid_t? = nil,
        app: NSRunningApplication? = nil,
        allowClipboardFallback: Bool = false
    ) -> String {
        let title = AX.title(composer)
        let placeholder = AX.string(composer, "AXPlaceholderValue")
        var rawValue: AnyObject?
        let valueStatus = AXUIElementCopyAttributeValue(composer, kAXValueAttribute as CFString, &rawValue)
        let directValue = (valueStatus == .success) ? (rawValue as? String) : nil

        var cleaned = ClaudeModelParsing.cleanComposerText(value: directValue, title: title, placeholder: placeholder)
        if cleaned.isEmpty,
           let charCount: Int = AX.attribute(composer, kAXNumberOfCharactersAttribute),
           charCount > 0 {
            if let rangeText = readStringForRange(composer, length: charCount) {
                cleaned = ClaudeModelParsing.cleanComposerText(value: rangeText, title: title, placeholder: placeholder)
            }
        }
        if cleaned.isEmpty {
            // Some rich-text nodes store paragraphs in child AXStaticText elements.
            let childrenText = AX.all(in: composer, limit: 300) { AX.role($0) == kAXStaticTextRole as String }
                .map { AX.string($0, kAXValueAttribute) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            if !childrenText.isEmpty {
                cleaned = ClaudeModelParsing.cleanComposerText(value: childrenText, title: title, placeholder: placeholder)
            }
        }

        if cleaned.isEmpty, allowClipboardFallback, let pid, let app {
            let charCount: Int = AX.attribute(composer, kAXNumberOfCharactersAttribute) ?? 0
            // Trigger clipboard read fallback only when AXValue failed or the element claims text (>1 char)
            // that AXValue/AXStaticText could not expose (never hijack focus on genuinely empty 0-1 char drafts).
            let axValueUnavailable = (valueStatus != .success)
            if axValueUnavailable || charCount > 1 {
                if let copied = readComposerViaClipboard(composer, pid: pid, app: app) {
                    cleaned = ClaudeModelParsing.cleanComposerText(value: copied, title: title, placeholder: placeholder)
                }
            }
        }
        return cleaned
    }

    private static func readStringForRange(_ element: AXUIElement, length: Int) -> String? {
        guard length > 0 else { return nil }
        var range = CFRange(location: 0, length: min(length, 200_000))
        guard let axRange = AXValueCreate(.cfRange, &range) else { return nil }
        var result: AnyObject?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            axRange,
            &result
        )
        guard status == .success else { return nil }
        return result as? String
    }

    /// Non-destructive clipboard read (`Cmd+A` -> `Cmd+C`, preserving & restoring user pasteboard)
    /// used only when a custom webview composer hides its text from macOS Accessibility.
    private static func readComposerViaClipboard(
        _ composer: AXUIElement,
        pid: pid_t,
        app: NSRunningApplication
    ) -> String? {
        let started = ProcessInfo.processInfo.systemUptime
        guard !Keyboard.userInteracted(since: started) else { return nil }
        guard CodexInputFocus.activate(app, canFocus: { !Keyboard.userInteracted(since: started) }) else { return nil }
        guard focusComposer(composer, pid: pid, since: started) else { return nil }

        let snapshot = capturePasteboard()
        let sentinel = "__codex_model_bar_probe_\(UUID().uuidString)__"
        let beforeCount = writePasteboardString(sentinel)

        let selectAllKey = letterKeyCode("a", flags: .maskCommand) ?? 0
        let copyKey = letterKeyCode("c", flags: .maskCommand) ?? 8

        guard Keyboard.pressUnlessInteracted(selectAllKey, flags: .maskCommand, pid: pid, since: started) else {
            restorePasteboardIfUnchanged(snapshot, expectedChangeCount: beforeCount)
            return nil
        }
        usleep(60_000)
        guard Keyboard.pressUnlessInteracted(copyKey, flags: .maskCommand, pid: pid, since: started) else {
            restorePasteboardIfUnchanged(snapshot, expectedChangeCount: beforeCount)
            return nil
        }

        var copied: String?
        var afterCount = beforeCount
        _ = CodexControlWait.until(timeout: 0.45) {
            let (count, str) = readPasteboardString()
            if count != beforeCount {
                afterCount = count
                copied = (str == sentinel) ? nil : str
                return true
            }
            return false
        }

        // Collapse selection back to end with Right Arrow so we leave the user's caret clean.
        _ = Keyboard.pressUnlessInteracted(124, pid: pid, since: started)
        restorePasteboardIfUnchanged(snapshot, expectedChangeCount: afterCount)
        return copied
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
        AX.enableWebAccessibility(pid: pid, includeEnhancedUI: host.prefersEnhancedWebAccessibility)

        if let windowBounds {
            CodexWindowTracker.raise(windowAt: windowBounds, pid: pid)
        }
        guard let window = targetWindow(pid: pid, matching: windowBounds) else {
            return .failed("Target window is unavailable")
        }
        _ = AX.enableWebAccessibilityIfNeeded(pid: pid, window: window, preferEnhancedUI: host.prefersEnhancedWebAccessibility)

        guard let composer = locateComposerWithRetry(in: window, host: host, pid: pid, models: models) else {
            return .failed("Could not locate the active prompt composer")
        }

        let unreadable = DraftReplaceResult.failed("Could not verify the current draft. Check the composer and try again.")
        let moved = DraftReplaceResult.failed("The active composer changed. Review the draft and try again.")
        let clipboardChanged = DraftReplaceResult.failed("The clipboard changed. Check the draft before trying again.")

        // A missing AX value is not proof of an empty composer. Preserve the actual text for undo.
        func readDraft(_ field: AXUIElement) -> String? {
            let value: String? = AX.attribute(field, kAXValueAttribute)
            let count: Int? = AX.attribute(field, kAXNumberOfCharactersAttribute)
            if let value, count == 0,
               ClaudeModelParsing.cleanComposerText(value: value, title: AX.title(field),
                                                     placeholder: AX.string(field, "AXPlaceholderValue")).isEmpty {
                return ""
            }
            guard let count, count > (value?.utf16.count ?? 0) else { return value }
            guard count <= 200_000 else { return nil }
            if let text = readStringForRange(field, length: count), text.utf16.count == count {
                return text
            }
            let paragraphs = AX.all(in: field, limit: 300) { AX.role($0) == kAXStaticTextRole as String }
                .map { AX.string($0, kAXValueAttribute) }
                .joined(separator: "\n")
            return paragraphs.utf16.count == count ? paragraphs : nil
        }

        guard let currentText = readDraft(composer) else { return unreadable }
        if !force, let expectedOriginal,
           !ComposerText.matchesOriginalDraft(live: currentText, expected: expectedOriginal) {
            return .draftChanged(currentText: currentText)
        }

        guard CodexInputFocus.activate(app, canFocus: { !Keyboard.userInteracted(since: started) }) else {
            return .failed("Could not activate \(host.shortLabel)")
        }

        guard focusComposer(composer, pid: pid, since: started) else {
            return Keyboard.userInteracted(since: started) ? .cancelledForTyping : .failed("Could not focus prompt input")
        }

        func liveComposer() -> AXUIElement? {
            locateComposerOnce(in: window, host: host, pid: pid, models: models)
                ?? locateFallbackComposer(in: window, pid: pid, host: host)
        }

        // Even a confirmed overwrite is for one specific field and one observed value.
        // Recheck after focus changes, selection delays and verification timeouts.
        func interruption(clipboard: Int? = nil, requireFocus: Bool = true) -> DraftReplaceResult? {
            guard !Keyboard.userInteracted(since: started) else { return .cancelledForTyping }
            guard let live = liveComposer(), CFEqual(live, composer) else { return moved }
            guard let text = readDraft(live) else { return unreadable }
            guard text == currentText else { return .draftChanged(currentText: text) }
            guard AX.keyboardOwnerPID() == pid,
                  !requireFocus || AX.isFocused(live) || CodexUI.composerHasFocus(live, pid: pid) else { return moved }
            if let clipboard, !ownsPasteboard(clipboard, text: newText) { return clipboardChanged }
            return Keyboard.userInteracted(since: started) ? .cancelledForTyping : nil
        }

        func verified(within timeout: TimeInterval) -> Bool {
            CodexControlWait.until(timeout: timeout) {
                guard let field = liveComposer(), let text = readDraft(field) else { return false }
                if newText.isEmpty { return CFEqual(field, composer) && text.isEmpty }
                // Hosts can normalize pasted paragraphs. Never mistake the unchanged prior draft for success.
                if text == currentText { return ComposerText.matchesOriginalDraft(live: text, expected: newText) }
                return ComposerText.matchesReplacedDraft(live: text, expected: newText)
            }
        }

        if let stop = interruption() { return stop }
        let selectAllKey = letterKeyCode("a", flags: .maskCommand) ?? 0
        if newText.isEmpty {
            if currentText.isEmpty { return .replaced(previousText: currentText) }
            guard Keyboard.pressUnlessInteracted(selectAllKey, flags: .maskCommand, pid: pid, since: started) else {
                return .cancelledForTyping
            }
            usleep(75_000)
            if let stop = interruption() { return stop }
            guard Keyboard.pressUnlessInteracted(Keyboard.backspace, pid: pid, since: started) else {
                return .cancelledForTyping
            }
            if !verified(within: 0.8) {
                if let stop = interruption() { return stop }
                let status = AXUIElementSetAttributeValue(composer, kAXValueAttribute as CFString, "" as CFString)
                guard status == .success, verified(within: 0.35) else {
                    return .failed("Could not verify cleared prompt text in \(host.shortLabel)")
                }
            }
            return .replaced(previousText: currentText)
        }

        let snapshot = capturePasteboard()
        if let stop = interruption() { return stop }
        guard let revision = stageDraft(newText, replacing: snapshot) else { return clipboardChanged }
        defer {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                restorePasteboardIfUnchanged(snapshot, expectedChangeCount: revision, expectedText: newText)
            }
        }
        let pasteKey = letterKeyCode("v", flags: .maskCommand) ?? 9

        func performSelectAllAndPaste() -> DraftReplaceResult? {
            if let stop = interruption(clipboard: revision) { return stop }
            guard Keyboard.pressUnlessInteracted(selectAllKey, flags: .maskCommand, pid: pid, since: started) else {
                return .cancelledForTyping
            }
            usleep(75_000)
            if let stop = interruption(clipboard: revision) { return stop }
            return Keyboard.pressUnlessInteracted(pasteKey, flags: .maskCommand, pid: pid, since: started)
                ? nil : .cancelledForTyping
        }

        if let stop = performSelectAllAndPaste() { return stop }
        if !verified(within: 0.85) {
            if let stop = interruption(clipboard: revision, requireFocus: false) { return stop }
            if clickFocusComposer(composer, pid: pid, since: started) {
                if let stop = performSelectAllAndPaste() { return stop }
                if verified(within: 0.75) { return .replaced(previousText: currentText) }
            }

            if let stop = interruption(clipboard: revision) { return stop }
            let status = AXUIElementSetAttributeValue(composer, kAXValueAttribute as CFString, newText as CFString)
            guard status == .success, verified(within: 0.4) else {
                return .failed("Could not verify replaced prompt text in \(host.shortLabel)")
            }
        }
        return .replaced(previousText: currentText)
    }

    // MARK: - Helpers

    private static func locateComposerOnce(
        in window: AXUIElement,
        host: TargetHostApp,
        pid: pid_t,
        models: [CodexModel]
    ) -> AXUIElement? {
        switch host {
        case .codex:
            let located = CodexUI.Cache.current(window: window, models: models, forceRefresh: true)
            return located.composer ?? CodexUI.focusedSpeedInput(in: window)
        case .claudeDesktop:
            return ClaudeDesktopUI.locate(in: window).composer
        case .antigravityIDE, .antigravity:
            return AntigravityIDEUI.locate(in: window, host: host).composer
        case .zcode:
            return ZCodeUI.locate(in: window).composer
        }
    }

    private static func locateComposerWithRetry(
        in window: AXUIElement,
        host: TargetHostApp,
        pid: pid_t,
        models: [CodexModel]
    ) -> AXUIElement? {
        if let found = locateComposerOnce(in: window, host: host, pid: pid, models: models) {
            return found
        }
        AX.enableWebAccessibility(pid: pid, includeEnhancedUI: true)
        if let ready = CodexControlWait.poll(timeout: 0.9, {
            locateComposerOnce(in: window, host: host, pid: pid, models: models)
        }) {
            return ready
        }
        return locateFallbackComposer(in: window, pid: pid, host: host)
    }

    /// Last-resort generic composer locator for custom webviews or shifted DOM structures:
    /// prefers a focused `AXTextArea` inside `window`, otherwise picks the bottom-most visible
    /// non-code-editor `AXTextArea` in the main area.
    private static func locateFallbackComposer(
        in window: AXUIElement,
        pid: pid_t,
        host: TargetHostApp
    ) -> AXUIElement? {
        if let focused: AXUIElement = AX.attribute(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute) {
            var cur: AXUIElement? = focused
            var matchedInput: AXUIElement?
            var belongsToWindow = false
            for _ in 0..<40 {
                guard let node = cur else { break }
                if CFEqual(node, window) {
                    belongsToWindow = true
                    break
                }
                if matchedInput == nil, isAcceptableFallbackInput(node, host: host) {
                    matchedInput = node
                }
                cur = AX.parent(node)
            }
            if belongsToWindow, let matchedInput {
                return matchedInput
            }
        }

        var stack = [window]
        var visited = 0
        var best: (element: AXUIElement, y: CGFloat)?
        while let node = stack.popLast(), visited < 8_000 {
            visited += 1
            let subrole = AX.string(node, kAXSubroleAttribute)
            if subrole == "AXLandmarkComplementary" { continue }
            if subrole == "AXLandmarkNavigation" && AX.string(node, kAXDescriptionAttribute).caseInsensitiveCompare("Sidebar") == .orderedSame {
                continue
            }
            if host == .antigravityIDE && AX.string(node, "AXDOMIdentifier") == "workbench.parts.editor" {
                continue
            }
            if isAcceptableFallbackInput(node, host: host) {
                if AX.isFocused(node) { return node }
                if let frame = CodexWindowTracker.axFrame(node), frame.width >= 120, frame.height >= 20 {
                    if best == nil || frame.maxY > best!.y {
                        best = (node, frame.maxY)
                    }
                }
            }
            stack.append(contentsOf: AX.children(node).reversed())
        }
        return best?.element
    }

    private static func isAcceptableFallbackInput(_ node: AXUIElement, host: TargetHostApp) -> Bool {
        let role = AX.role(node)
        guard role == kAXTextAreaRole as String else { return false }
        let desc = AX.string(node, kAXDescriptionAttribute)
        if desc.hasPrefix("The editor is not accessible") { return false }
        let classes = ((AX.attribute(node, "AXDOMClassList") as [String]?) ?? []).map { $0.lowercased() }
        if classes.contains("native-edit-context") || classes.contains("inputarea") {
            return false
        }
        return true
    }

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
        if (AX.isFocused(composer) || CodexUI.composerHasFocus(composer, pid: pid)), AX.keyboardOwnerPID() == pid {
            return true
        }
        _ = AXUIElementSetAttributeValue(composer, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if CodexControlWait.until(timeout: 0.3, {
            !Keyboard.userInteracted(since: started)
                && AX.keyboardOwnerPID() == pid
                && (AX.isFocused(composer) || CodexUI.composerHasFocus(composer, pid: pid))
        }) {
            return true
        }
        guard !Keyboard.userInteracted(since: started) else { return false }
        if AX.press(composer), CodexControlWait.until(timeout: 0.3, {
            !Keyboard.userInteracted(since: started)
                && AX.keyboardOwnerPID() == pid
                && (AX.isFocused(composer) || CodexUI.composerHasFocus(composer, pid: pid))
        }) {
            return true
        }
        return clickFocusComposer(composer, pid: pid, since: started)
    }

    /// Synthetic click inside the composer's AX frame when AXFocused/AXPress are ignored by a webview.
    /// Restores the mouse cursor position immediately.
    private static func clickFocusComposer(_ composer: AXUIElement, pid: pid_t, since started: TimeInterval) -> Bool {
        guard !Keyboard.userInteracted(since: started),
              let frame = CodexWindowTracker.axFrame(composer),
              frame.width >= 10, frame.height >= 10 else {
            return false
        }
        let savedCursor = CGEvent(source: nil)?.location
        let clickPoint = CGPoint(x: frame.midX, y: frame.midY)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: clickPoint, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(20_000)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: clickPoint, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        if let savedCursor {
            CGWarpMouseCursorPosition(savedCursor)
        }
        return CodexControlWait.until(timeout: 0.45) {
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
        let changeCount: Int
        let items: [[NSPasteboard.PasteboardType: Data]]
    }

    private static func capturePasteboard() -> PasteboardSnapshot {
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            let changeCount = pb.changeCount
            let items: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
                var dict: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type) {
                        dict[type] = data
                    }
                }
                return dict
            }
            return PasteboardSnapshot(changeCount: changeCount, items: items)
        }
    }

    private static func stageDraft(_ text: String, replacing snapshot: PasteboardSnapshot) -> Int? {
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            guard pb.changeCount == snapshot.changeCount else { return nil }
            let cleared = pb.clearContents()
            guard pb.changeCount == cleared, pb.setString(text, forType: .string) else {
                restorePasteboardIfUnchanged(snapshot, expectedChangeCount: cleared)
                return nil
            }
            let revision = pb.changeCount
            guard pb.string(forType: .string) == text, pb.changeCount == revision else { return nil }
            return revision
        }
    }

    private static func ownsPasteboard(_ revision: Int, text: String) -> Bool {
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            return pb.changeCount == revision && pb.string(forType: .string) == text && pb.changeCount == revision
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

    private static func readPasteboardString() -> (changeCount: Int, value: String?) {
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            return (pb.changeCount, pb.string(forType: .string))
        }
    }

    private static func restorePasteboardIfUnchanged(
        _ snapshot: PasteboardSnapshot, expectedChangeCount: Int, expectedText: String? = nil
    ) {
        let work = {
            let pb = NSPasteboard.general
            guard pb.changeCount == expectedChangeCount else { return }
            if let expectedText, pb.string(forType: .string) != expectedText || pb.changeCount != expectedChangeCount {
                return
            }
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
