import AppKit
import ApplicationServices
import CodexModelBarCore
import CodexNativeControls

/// Accessibility adapter for the official Claude Desktop app's Claude Code interface.
enum ClaudeDesktopUI {
    struct Located {
        var composer: AXUIElement?
        var modelButton: AXUIElement?
        var usageButton: AXUIElement?
        var sessionTitle: String?
    }

    /// True when `window` currently displays Claude Desktop's Claude Code interface (not plain Claude chat).
    static func isClaudeCodeWindow(_ window: AXUIElement) -> Bool {
        claudeCodeCheckDiagnostic(window).isCode
    }

    /// Evaluates whether `window` is in Claude Code mode along with a zero-PII diagnostic reason.
    static func claudeCodeCheckDiagnostic(_ window: AXUIElement) -> (isCode: Bool, reason: String) {
        var stack = [window]
        var visited = 0
        var sawUnselectedCodeRadio = false
        var hasPromptComposer = false
        var hasModelButton = false

        while let node = stack.popLast() {
            visited += 1
            if visited > 4_000 { break }

            let role = AX.role(node)
            let subrole = AX.string(node, kAXSubroleAttribute)
            let title = AX.title(node)

            // Skip deep transcript trees while checking active workspace mode.
            if role == "AXGroup" && title == "Chat messages" {
                continue
            }

            if subrole == "AXLandmarkComplementary" {
                if let sidebarResult = inspectSidebarChrome(node) {
                    return sidebarResult
                }
                continue
            }

            if role == kAXRadioButtonRole as String {
                let label = modeLabel(node)
                if label == "Code" {
                    if isRadioSelected(node) {
                        return (true, "code-radio-selected")
                    }
                    sawUnselectedCodeRadio = true
                } else if (label == "Claude" || label == "Chat" || label == "Cowork"), isRadioSelected(node) {
                    return (false, "non-code-radio(\(label))")
                }
            }

            if role == kAXPopUpButtonRole as String {
                let desc = AX.string(node, kAXDescriptionAttribute)
                if title.hasPrefix("Model:") || desc.hasPrefix("Model:") {
                    hasModelButton = true
                } else {
                    let combined = title + " " + desc
                    if combined.contains("Sonnet") || combined.contains("Opus")
                        || combined.contains("Haiku") || combined.contains("Fable") {
                        hasModelButton = true
                    }
                }
            }

            if role == kAXTextAreaRole as String {
                let ph = AX.string(node, "AXPlaceholderValue")
                let classes = (AX.attribute(node, "AXDOMClassList") as [String]?) ?? []
                if title == "Prompt" || ph.contains("Type /") || classes.contains("ProseMirror") || classes.contains("tiptap") {
                    hasPromptComposer = true
                }
            }

            if hasPromptComposer && hasModelButton && !sawUnselectedCodeRadio {
                return (true, "composer+model")
            }

            stack.append(contentsOf: AX.children(node).reversed())
        }

        if sawUnselectedCodeRadio {
            return (false, "code-radio-unselected(visited=\(visited))")
        }
        if hasPromptComposer && hasModelButton {
            return (true, "composer+model")
        }
        return (false, "not-claude-code(visited=\(visited),prompt=\(hasPromptComposer),model=\(hasModelButton))")
    }

    private static func inspectSidebarChrome(_ sidebarRoot: AXUIElement) -> (isCode: Bool, reason: String)? {
        var stack = [sidebarRoot]
        var visited = 0
        var sawUnselectedCodeRadio = false

        while let node = stack.popLast() {
            visited += 1
            if visited > 120 { break }

            let role = AX.role(node)
            if role == kAXListRole as String || role == kAXTableRole as String || role == kAXOutlineRole as String {
                continue
            }
            if role == kAXRadioButtonRole as String {
                let label = modeLabel(node)
                if label == "Code" {
                    if isRadioSelected(node) {
                        return (true, "code-radio-selected")
                    }
                    sawUnselectedCodeRadio = true
                } else if (label == "Claude" || label == "Chat" || label == "Cowork"), isRadioSelected(node) {
                    return (false, "non-code-radio(\(label))")
                }
            }
            stack.append(contentsOf: AX.children(node).reversed())
        }

        return sawUnselectedCodeRadio ? (false, "code-radio-unselected") : nil
    }

    private static func modeLabel(_ node: AXUIElement) -> String {
        let title = AX.title(node).trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        return AX.string(node, kAXDescriptionAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isRadioSelected(_ node: AXUIElement) -> Bool {
        if let num: NSNumber = AX.attribute(node, kAXValueAttribute) {
            return num.intValue == 1
        }
        if let intVal: Int = AX.attribute(node, kAXValueAttribute) {
            return intVal == 1
        }
        if let boolVal: Bool = AX.attribute(node, kAXValueAttribute) {
            return boolVal
        }
        return false
    }

    /// Locates the active Claude Code prompt composer, model selector button, usage pill, and session title.
    static func locate(in window: AXUIElement) -> Located {
        var located = Located()
        var stack = [window]
        var visited = 0
        var fallbackTextAreas: [AXUIElement] = []

        while let node = stack.popLast() {
            visited += 1
            if visited > 6_000 { break }

            let role = AX.role(node)
            let subrole = AX.string(node, kAXSubroleAttribute)
            let title = AX.title(node)

            // Skip sidebar and message transcript history for fast composer discovery.
            if subrole == "AXLandmarkComplementary" { continue }
            if role == "AXGroup" && title == "Chat messages" { continue }

            if role == kAXButtonRole as String, located.sessionTitle == nil,
               title.hasSuffix(", rename session") {
                located.sessionTitle = String(title.dropLast(", rename session".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }

            if role == kAXPopUpButtonRole as String {
                let desc = AX.string(node, kAXDescriptionAttribute)
                if title.hasPrefix("Model:") || desc.hasPrefix("Model:") {
                    located.modelButton = node
                } else if title.hasPrefix("Usage:") || desc.hasPrefix("Usage:") {
                    located.usageButton = node
                }
            }

            if role == kAXTextAreaRole as String {
                let ph = AX.string(node, "AXPlaceholderValue")
                let classes = (AX.attribute(node, "AXDOMClassList") as [String]?) ?? []
                if title == "Prompt" || ph.contains("Type /") || classes.contains("ProseMirror") || classes.contains("tiptap") {
                    if AX.isFocused(node) || located.composer == nil {
                        located.composer = node
                    }
                } else {
                    fallbackTextAreas.append(node)
                }
            }

            stack.append(contentsOf: AX.children(node).reversed())
        }

        if located.composer == nil {
            located.composer = fallbackTextAreas.first(where: AX.isFocused) ?? fallbackTextAreas.last
        }
        return located
    }

    static func readSelection(in window: AXUIElement, models: [CodexModel]) -> CurrentSelection {
        let located = locate(in: window)
        let title = located.modelButton.map(AX.title) ?? ""
        return ClaudeModelParsing.selection(forButtonTitle: title, among: models)
    }

    /// Reads visible recent conversation context from Claude Code's `Chat messages` group (bounded).
    static func readConversationContext(in window: AXUIElement, maxChars: Int = 2_400) -> String? {
        guard let chatGroup = AX.first(in: window, limit: 3_000, where: { node in
            AX.role(node) == "AXGroup" && AX.title(node) == "Chat messages"
        }) else {
            return nil
        }

        let articles = AX.all(in: chatGroup, limit: 4_000, where: { node in
            AX.string(node, kAXSubroleAttribute) == "AXDocumentArticle"
        })

        var snippets: [String] = []
        if !articles.isEmpty {
            for article in articles.suffix(5) {
                let text = collectReadableText(in: article, nodeLimit: 350, charLimit: 600)
                if !text.isEmpty { snippets.append(text) }
            }
        } else {
            let text = collectReadableText(in: chatGroup, nodeLimit: 900, charLimit: maxChars)
            if !text.isEmpty { snippets.append(text) }
        }

        let joined = snippets.joined(separator: "\n---\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return nil }
        if joined.count > maxChars {
            return String(joined.suffix(maxChars))
        }
        return joined
    }

    static func collectReadableText(in root: AXUIElement, nodeLimit: Int, charLimit: Int) -> String {
        var stack = [root]
        var visited = 0
        var pieces: [String] = []
        var totalChars = 0

        while let node = stack.popLast() {
            visited += 1
            if visited > nodeLimit || totalChars >= charLimit { break }
            let role = AX.role(node)
            if role == kAXStaticTextRole as String {
                let text = AX.string(node, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, text != "Copy", text != "Fork from here", text != "Read aloud" {
                    pieces.append(text)
                    totalChars += text.count + 1
                }
            }
            stack.append(contentsOf: AX.children(node).reversed())
        }
        return pieces.joined(separator: " ")
    }

    static func menuItems(in window: AXUIElement) -> [AXUIElement] {
        AX.all(in: window, limit: 6_000) { node in
            AX.role(node) == kAXMenuItemRole as String
        }
    }
}

/// Switches Claude Desktop's active Claude Code model and reasoning effort via its native `Model:` popover.
/// Never submits the composer prompt.
final class ClaudeDesktopModelSwitcher {
    enum Result {
        case switched(CurrentSelection)
        case alreadyCurrent(CurrentSelection)
        case cancelledForTyping
        case failed(String)
    }

    private(set) var isBusy = false

    func apply(
        modelID: String?,
        effort: String?,
        allModels: [CodexModel],
        claudeApp: NSRunningApplication,
        windowBounds: CGRect?,
        completion: @escaping (Result) -> Void
    ) {
        guard !isBusy else {
            completion(.failed("Another Claude Desktop switch is in progress"))
            return
        }
        isBusy = true
        let requestedAt = ProcessInfo.processInfo.systemUptime
        let pid = claudeApp.processIdentifier

        AX.enqueueAction {
            let outcome = Self.performApply(
                targetModelID: modelID,
                targetEffort: effort,
                allModels: allModels,
                claudeApp: claudeApp,
                pid: pid,
                windowBounds: windowBounds,
                started: requestedAt
            )
            DispatchQueue.main.async {
                self.isBusy = false
                completion(outcome)
            }
        }
    }

    private static func performApply(
        targetModelID: String?,
        targetEffort: String?,
        allModels: [CodexModel],
        claudeApp: NSRunningApplication,
        pid: pid_t,
        windowBounds: CGRect?,
        started: TimeInterval
    ) -> Result {
        guard !Keyboard.userInteracted(since: started) else { return .cancelledForTyping }
        AX.enableWebAccessibility(pid: pid)

        if let windowBounds {
            CodexWindowTracker.raise(windowAt: windowBounds, pid: pid)
        }
        guard CodexInputFocus.activate(claudeApp, canFocus: { !Keyboard.userInteracted(since: started) }) else {
            return fail("Could not activate Claude Desktop")
        }
        guard let window = AX.focusedWindow(pid: pid) else {
            return fail("No focused Claude Desktop window")
        }
        guard let modelButton = ClaudeDesktopUI.locate(in: window).modelButton else {
            return fail("Claude Code Model button not found")
        }

        let initialSelection = ClaudeModelParsing.selection(forButtonTitle: AX.title(modelButton), among: allModels)
        let needsModelSwitch = targetModelID != nil && targetModelID != initialSelection.modelID
        let needsEffortSwitch = targetEffort != nil && targetEffort != initialSelection.effort

        if !needsModelSwitch && !needsEffortSwitch {
            return .alreadyCurrent(initialSelection)
        }

        // Step 1: Switch model if needed.
        if let targetModelID, needsModelSwitch {
            guard ensureMenuOpen(button: modelButton, in: window, pid: pid, since: started) else {
                return Keyboard.userInteracted(since: started) ? .cancelledForTyping : fail("Could not open Claude Model menu")
            }
            let items = ClaudeDesktopUI.menuItems(in: window)
            guard let targetItem = items.first(where: { item in
                CurrentModelMatcher.model(forTitle: AX.title(item), among: allModels)?.id == targetModelID
            }) else {
                closePopoverIfOpen(in: window, pid: pid)
                let name = allModels.first { $0.id == targetModelID }?.displayName ?? targetModelID
                return fail("\(name) is unavailable in Claude's Model menu")
            }
            guard !Keyboard.userInteracted(since: started), AX.press(targetItem) else {
                closePopoverIfOpen(in: window, pid: pid)
                return Keyboard.userInteracted(since: started) ? .cancelledForTyping : fail("Failed pressing model item")
            }
            _ = CodexControlWait.until(timeout: 1.2) {
                guard let btn = ClaudeDesktopUI.locate(in: window).modelButton else { return false }
                return ClaudeModelParsing.selection(forButtonTitle: AX.title(btn), among: allModels).modelID == targetModelID
            }
            // Wait for Step 1's popover to finish dismissing (or close it cleanly) so Step 2 opens a fresh menu for the new model.
            if !CodexControlWait.until(timeout: 0.45, { ClaudeDesktopUI.menuItems(in: window).isEmpty }) {
                closePopoverIfOpen(in: window, pid: pid)
                _ = CodexControlWait.until(timeout: 0.5) {
                    ClaudeDesktopUI.menuItems(in: window).isEmpty
                }
            }
            usleep(160_000)
        }

        // Step 2: Switch reasoning effort if requested.
        if let targetEffort {
            let currentBtn = ClaudeDesktopUI.locate(in: window).modelButton ?? modelButton
            let afterModelSelection = ClaudeModelParsing.selection(forButtonTitle: AX.title(currentBtn), among: allModels)
            if afterModelSelection.effort != targetEffort {
                guard ensureMenuOpen(button: currentBtn, in: window, pid: pid, since: started) else {
                    closePopoverIfOpen(in: window, pid: pid)
                    return Keyboard.userInteracted(since: started) ? .cancelledForTyping : fail("Could not reopen Claude Model menu for effort")
                }
                let items = ClaudeDesktopUI.menuItems(in: window)
                guard let effortTrigger = items.first(where: { AX.title($0).lowercased().hasPrefix("effort") }) else {
                    closePopoverIfOpen(in: window, pid: pid)
                    return fail("Effort control unavailable for this model in Claude")
                }
                guard !Keyboard.userInteracted(since: started), AX.press(effortTrigger) else {
                    closePopoverIfOpen(in: window, pid: pid)
                    return .cancelledForTyping
                }

                let desiredLabel = ClaudeModelParsing.claudeMenuLabel(forEffortSlug: targetEffort).lowercased()
                let effortOption = CodexControlWait.poll(timeout: 1.2) { () -> AXUIElement? in
                    let subItems = ClaudeDesktopUI.menuItems(in: window)
                    return subItems.first { item in
                        let title = AX.title(item).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        return title == desiredLabel || title.hasPrefix(desiredLabel + " ")
                    }
                }
                guard let effortOption else {
                    closePopoverIfOpen(in: window, pid: pid)
                    return fail("Effort '\(CurrentModelMatcher.label(forEffort: targetEffort))' not listed in Claude menu")
                }
                guard !Keyboard.userInteracted(since: started), AX.press(effortOption) else {
                    closePopoverIfOpen(in: window, pid: pid)
                    return .cancelledForTyping
                }
                _ = CodexControlWait.until(timeout: 1.2) {
                    guard let btn = ClaudeDesktopUI.locate(in: window).modelButton else { return false }
                    return ClaudeModelParsing.selection(forButtonTitle: AX.title(btn), among: allModels).effort == targetEffort
                }
            }
        }

        closePopoverIfOpen(in: window, pid: pid)
        let finalButton = ClaudeDesktopUI.locate(in: window).modelButton ?? modelButton
        let finalSelection = ClaudeModelParsing.selection(forButtonTitle: AX.title(finalButton), among: allModels)
        if let targetModelID, finalSelection.modelID != targetModelID {
            let expectedName = allModels.first { $0.id == targetModelID }?.displayName ?? targetModelID
            return fail("Claude Desktop did not switch to \(expectedName)")
        }
        if let targetEffort, finalSelection.effort != targetEffort {
            return fail("Claude Desktop did not switch effort to \(CurrentModelMatcher.label(forEffort: targetEffort))")
        }
        Log.info("claude-model-switch result model=\(finalSelection.modelID ?? "none") effort=\(finalSelection.effort ?? "none")")
        return .switched(finalSelection)
    }

    private static func fail(_ reason: String) -> Result {
        Log.info("claude-model-switch failed reason=\(reason)")
        return .failed(reason)
    }

    private static func ensureMenuOpen(button: AXUIElement, in window: AXUIElement, pid: pid_t, since started: TimeInterval) -> Bool {
        if ClaudeDesktopUI.menuItems(in: window).contains(where: { AX.title($0).lowercased().hasPrefix("effort") }) {
            return true
        }
        for attempt in 0..<2 {
            if Keyboard.userInteracted(since: started) { return false }
            let target = (attempt == 0) ? button : (ClaudeDesktopUI.locate(in: window).modelButton ?? button)
            guard AX.press(target) else {
                usleep(120_000)
                continue
            }
            if CodexControlWait.until(timeout: 0.85, {
                !Keyboard.userInteracted(since: started) && !ClaudeDesktopUI.menuItems(in: window).isEmpty
            }) {
                return true
            }
            usleep(100_000)
        }
        return false
    }

    private static func closePopoverIfOpen(in window: AXUIElement, pid: pid_t) {
        if !ClaudeDesktopUI.menuItems(in: window).isEmpty {
            _ = Keyboard.pressUnlessTyping(Keyboard.escape, pid: pid)
            usleep(80_000)
        }
        if !ClaudeDesktopUI.menuItems(in: window).isEmpty {
            _ = Keyboard.pressUnlessTyping(Keyboard.escape, pid: pid)
        }
    }
}
