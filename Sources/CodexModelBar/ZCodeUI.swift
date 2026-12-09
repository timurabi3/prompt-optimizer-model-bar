import AppKit
import ApplicationServices
import CoreGraphics
import CodexModelBarCore
import CodexNativeControls

/// Accessibility adapter for zCode (`dev.zcode.app`), the GLM coding agent desktop app.
///
/// Observed in zCode 4.1.2: the composer is an `AXTextArea` ("Ask ZCode anything, @ to add context, / …"). The toolbar
/// under it lists `Add context`, `Switch mode` and then the model button, an `AXPopUpButton` whose description is
/// `"<model> <effort>"` (`GLM-5.3-Flash Max`). Pressing it opens a `Select model` group (linked element) holding a
/// `Provider` popup, a `Models` list and an `Effort` slider.
enum ZCodeUI {
    struct Located {
        var composer: AXUIElement?
        var modelButton: AXUIElement?
        var workspaceButton: AXUIElement?
    }

    private static let nodeLimit = 12_000

    private static let nonModelPopupLabels: Set<String> = [
        "add context", "switch mode", "choose workspace", "choose app",
        "help", "more", "fork", "hooks", "filter view", "show files",
    ]

    /// Locates the composer, the model button and the workspace button in one walk,
    /// skipping the Projects/Tasks sidebar (`AXLandmarkComplementary`) so long project lists
    /// never exhaust the node budget before reaching the active composer.
    static func locate(in window: AXUIElement) -> Located {
        var located = Located()
        var composerRank = -1 // 4: focused in main, 3: focused, 2: known placeholder/composer card, 1: any text area
        var sawModeButton = false

        var pid: pid_t = 0
        if AXUIElementGetPid(window, &pid) == .success,
           let focused: AXUIElement = AX.attribute(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute),
           let focusedComposer = focusedTextArea(of: focused, in: window) {
            located.composer = focusedComposer
            composerRank = 4
            if let nearbyModel = findModelButtonNear(composer: focusedComposer) {
                located.modelButton = nearbyModel
            }
        }

        var stack = [window]
        var visited = 0

        while let node = stack.popLast() {
            visited += 1
            if visited > nodeLimit { break }

            let role = AX.role(node)
            let subrole = AX.string(node, kAXSubroleAttribute)
            if subrole == "AXLandmarkComplementary" { continue }

            if role == kAXTextAreaRole as String {
                let placeholder = AX.string(node, "AXPlaceholderValue").lowercased()
                let isKnownPlaceholder = placeholder.hasPrefix("ask ")
                    || placeholder.hasPrefix("reply")
                    || placeholder.hasPrefix("keep typing")
                    || placeholder.contains("follow-up")
                    || placeholder.hasPrefix("type ")
                    || placeholder.contains("zcode")
                let rank: Int
                if AX.isFocused(node) {
                    rank = 3
                } else if isKnownPlaceholder || isInsideComposerCard(node) {
                    rank = 2
                } else {
                    rank = 1
                }
                if rank > composerRank {
                    located.composer = node
                    composerRank = rank
                }
            } else if role == kAXPopUpButtonRole as String {
                let label = buttonLabel(node)
                let lower = label.lowercased()
                if label == "Choose workspace" || (located.workspaceButton == nil && label.contains(" · ")) {
                    located.workspaceButton = node
                } else if label == "Switch mode" {
                    sawModeButton = true
                } else if sawModeButton, located.modelButton == nil, !label.isEmpty,
                          !nonModelPopupLabels.contains(lower) {
                    located.modelButton = node
                }
            }

            stack.append(contentsOf: AX.children(node).reversed())
        }

        if let composer = located.composer, located.modelButton == nil {
            located.modelButton = findModelButtonNear(composer: composer)
        }
        return located
    }

    private static func isInsideComposerCard(_ node: AXUIElement) -> Bool {
        var current = AX.parent(node)
        for _ in 0..<6 {
            guard let ancestor = current else { break }
            let classes = ((AX.attribute(ancestor, "AXDOMClassList") as [String]?) ?? []).map { $0.lowercased() }
            if classes.contains("bg-input") { return true }
            current = AX.parent(ancestor)
        }
        return false
    }

    private static func focusedTextArea(of element: AXUIElement, in window: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = element
        var candidate: AXUIElement?
        var inWindow = false
        for _ in 0..<40 {
            guard let node = current else { break }
            if CFEqual(node, window) {
                inWindow = true
                break
            }
            if candidate == nil, AX.role(node) == kAXTextAreaRole as String {
                candidate = node
            }
            current = AX.parent(node)
        }
        return inWindow ? candidate : nil
    }

    private static func findModelButtonNear(composer: AXUIElement) -> AXUIElement? {
        var current = AX.parent(composer)
        var card: AXUIElement?
        for level in 1...6 {
            guard let ancestor = current else { break }
            let classes = ((AX.attribute(ancestor, "AXDOMClassList") as [String]?) ?? []).map { $0.lowercased() }
            if classes.contains("bg-input") {
                card = ancestor
                break
            }
            if level == 4 { card = ancestor }
            current = AX.parent(ancestor)
        }
        guard let card else { return nil }
        var sawMode = false
        var fallback: AXUIElement?
        for btn in AX.all(in: card, limit: 120, where: { AX.role($0) == kAXPopUpButtonRole as String }) {
            let label = buttonLabel(btn)
            let lower = label.lowercased()
            if label == "Switch mode" {
                sawMode = true
                continue
            }
            guard !label.isEmpty, !nonModelPopupLabels.contains(lower) else { continue }
            if sawMode { return btn }
            if fallback == nil { fallback = btn }
        }
        return fallback
    }

    /// The popup button's own label: zCode puts it in the description, not the title.
    static func buttonLabel(_ button: AXUIElement) -> String {
        let desc = AX.string(button, kAXDescriptionAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
        if !desc.isEmpty { return desc }
        return AX.title(button).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func readSelection(in window: AXUIElement, models: [CodexModel]) -> CurrentSelection {
        guard let button = locate(in: window).modelButton else {
            return CurrentSelection(modelID: nil, effort: nil)
        }
        return ZCodeModelParsing.selection(forButtonLabel: buttonLabel(button), among: models)
    }

    /// The workspace shown on the workspace button (`Choose workspace` or `<project> · <branch>`), as `Project: <name>`.
    static func workspaceContext(from button: AXUIElement?) -> String? {
        guard let button else { return nil }
        let desc = AX.string(button, kAXDescriptionAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
        if !desc.isEmpty && desc != "Choose workspace" {
            let projectName = desc.components(separatedBy: " · ").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? desc
            if !projectName.isEmpty { return "Project: \(projectName)" }
        }
        let texts = AX.all(in: button, limit: 20) { AX.role($0) == kAXStaticTextRole as String }
        for node in texts {
            var text = AX.string(node, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { text = AX.title(node).trimmingCharacters(in: .whitespacesAndNewlines) }
            if !text.isEmpty && text != "Choose workspace" { return "Project: \(text)" }
        }
        let title = AX.title(button).trimmingCharacters(in: .whitespacesAndNewlines)
        return (title.isEmpty || title == "Choose workspace") ? nil : "Project: \(title)"
    }

    /// The open task's messages. The task list in the sidebar is left out.
    static func readConversationContext(near composer: AXUIElement, maxChars: Int) -> String? {
        guard let root = ConversationExcerpt.ancestor(of: composer, matching: { AX.role($0) == "AXWebArea" })
        else { return nil }
        return ConversationExcerpt.read(
            from: root,
            excluding: composer,
            maxChars: maxChars,
            skippingSubroles: ["AXLandmarkComplementary"]
        )
    }

    // MARK: - Model popover

    /// The `Select model` group zCode links to the model button while its popover is open.
    static func popoverRoot(for modelButton: AXUIElement) -> AXUIElement? {
        let linked: [AXUIElement] = AX.attribute(modelButton, "AXLinkedUIElements") ?? []
        return linked.first
    }

    static func isPopoverOpen(for modelButton: AXUIElement) -> Bool {
        popoverRoot(for: modelButton) != nil
    }

    /// One row of the popover's `Models` list.
    struct ModelRow {
        let element: AXUIElement
        let title: String
    }

    static func modelRows(in popover: AXUIElement) -> [ModelRow] {
        guard let list = AX.first(in: popover, limit: 600, where: {
            AX.role($0) == kAXListRole as String && AX.string($0, kAXDescriptionAttribute) == "Models"
        }) else { return [] }
        return AX.children(list).compactMap { row in
            var text = AX.string(row, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { text = AX.title(row).trimmingCharacters(in: .whitespacesAndNewlines) }
            if text.isEmpty {
                text = AX.all(in: row, limit: 12) { AX.role($0) == kAXStaticTextRole as String }
                    .map { AX.string($0, kAXValueAttribute) }
                    .first { !$0.isEmpty } ?? ""
            }
            return text.isEmpty ? nil : ModelRow(element: row, title: text)
        }
    }

    static func effortSlider(in popover: AXUIElement) -> AXUIElement? {
        AX.first(in: popover, limit: 600, where: {
            AX.role($0) == kAXSliderRole as String && AX.string($0, kAXDescriptionAttribute) == "Effort"
        })
    }
}

/// Switches zCode's model and reasoning effort through its native `Select model` popover. Never submits the composer prompt.
final class ZCodeModelSwitcher {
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
        zcodeApp: NSRunningApplication,
        windowBounds: CGRect?,
        completion: @escaping (Result) -> Void
    ) {
        guard !isBusy else {
            completion(.failed("Another zCode switch is in progress"))
            return
        }
        isBusy = true
        let requestedAt = ProcessInfo.processInfo.systemUptime
        let pid = zcodeApp.processIdentifier

        AX.enqueueAction {
            let outcome = Self.performApply(
                targetModelID: modelID,
                targetEffort: effort,
                allModels: allModels,
                zcodeApp: zcodeApp,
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
        zcodeApp: NSRunningApplication,
        pid: pid_t,
        windowBounds: CGRect?,
        started: TimeInterval
    ) -> Result {
        guard !Keyboard.userInteracted(since: started) else { return .cancelledForTyping }
        AX.enableWebAccessibility(pid: pid)

        if let windowBounds {
            CodexWindowTracker.raise(windowAt: windowBounds, pid: pid)
        }
        guard CodexInputFocus.activate(zcodeApp, canFocus: { !Keyboard.userInteracted(since: started) }) else {
            return fail("Could not activate zCode")
        }
        guard let window = DesktopPromptBridge.targetWindow(pid: pid, matching: windowBounds) else {
            return fail("No zCode window available")
        }
        _ = AX.enableWebAccessibilityIfNeeded(pid: pid, window: window)
        guard let modelButton = ZCodeUI.locate(in: window).modelButton
            ?? CodexControlWait.poll(timeout: 0.8, { ZCodeUI.locate(in: window).modelButton }) else {
            return fail("zCode model selector button not found")
        }

        let initial = ZCodeModelParsing.selection(forButtonLabel: ZCodeUI.buttonLabel(modelButton), among: allModels)
        let resolvedModelID = targetModelID ?? initial.modelID
        guard let resolvedModelID,
              let targetModel = allModels.first(where: { $0.id == resolvedModelID }) else {
            return fail("Requested zCode model is unavailable")
        }

        let needsModelSwitch = resolvedModelID != initial.modelID
        // When the model changes, the effort is compared with the new model's own levels afterwards.
        let needsEffortSwitch = !needsModelSwitch && targetEffort != nil && targetEffort != initial.effort
            && targetModel.supportedEfforts.count > 1
        if !needsModelSwitch && !needsEffortSwitch {
            return .alreadyCurrent(initial)
        }

        guard ensurePopoverOpen(button: modelButton, since: started) else {
            return Keyboard.userInteracted(since: started) ? .cancelledForTyping : fail("Could not open zCode model menu")
        }

        if needsModelSwitch {
            guard let popover = ZCodeUI.popoverRoot(for: modelButton),
                  let row = ZCodeUI.modelRows(in: popover).first(where: {
                      ZCodeModelParsing.listEntryMatches(title: $0.title, model: targetModel)
                  }) else {
                closePopoverIfOpen(button: modelButton)
                return fail("\(targetModel.displayName) is unavailable in zCode")
            }
            guard !Keyboard.userInteracted(since: started), choose(row.element) else {
                closePopoverIfOpen(button: modelButton)
                return Keyboard.userInteracted(since: started) ? .cancelledForTyping : fail("Failed selecting zCode model")
            }
            let switched = CodexControlWait.until(timeout: 1.5) {
                guard let button = ZCodeUI.locate(in: window).modelButton else { return false }
                return ZCodeModelParsing.selection(forButtonLabel: ZCodeUI.buttonLabel(button), among: allModels).modelID == resolvedModelID
            }
            guard switched else {
                closePopoverIfOpen(button: modelButton)
                return fail("zCode did not switch to \(targetModel.displayName)")
            }
        }

        if let targetEffort, targetModel.supportedEfforts.contains(targetEffort) {
            let outcome = applyEffort(
                targetEffort,
                model: targetModel,
                allModels: allModels,
                window: window,
                fallbackButton: modelButton,
                since: started
            )
            if let outcome {
                closePopoverIfOpen(button: modelButton)
                return outcome
            }
        }

        closePopoverIfOpen(button: ZCodeUI.locate(in: window).modelButton ?? modelButton)

        let finalButton = ZCodeUI.locate(in: window).modelButton ?? modelButton
        let final = ZCodeModelParsing.selection(forButtonLabel: ZCodeUI.buttonLabel(finalButton), among: allModels)
        guard final.modelID == resolvedModelID else {
            return fail("zCode did not switch to \(targetModel.displayName)")
        }
        Log.info("zcode-model-switch result model=\(final.modelID ?? "none") effort=\(final.effort ?? "none")")
        return .switched(final)
    }

    /// Steps the `Effort` slider until the button shows the wanted effort. Returns a failure to report, or nil.
    private static func applyEffort(
        _ targetEffort: String,
        model: CodexModel,
        allModels: [CodexModel],
        window: AXUIElement,
        fallbackButton: AXUIElement,
        since started: TimeInterval
    ) -> Result? {
        func currentEffort() -> String? {
            let button = ZCodeUI.locate(in: window).modelButton ?? fallbackButton
            return ZCodeModelParsing.selection(forButtonLabel: ZCodeUI.buttonLabel(button), among: allModels).effort
        }

        guard ensurePopoverOpen(button: ZCodeUI.locate(in: window).modelButton ?? fallbackButton, since: started),
              let popover = ZCodeUI.popoverRoot(for: ZCodeUI.locate(in: window).modelButton ?? fallbackButton),
              let slider = ZCodeUI.effortSlider(in: popover) else {
            return Keyboard.userInteracted(since: started) ? .cancelledForTyping : fail("zCode effort slider not found")
        }

        let maxSteps = ZCodeModelParsing.effortOrder.count
        for _ in 0..<maxSteps {
            guard !Keyboard.userInteracted(since: started) else { return .cancelledForTyping }
            guard let steps = ZCodeModelParsing.effortSteps(from: currentEffort(), to: targetEffort, supported: model.supportedEfforts) else {
                return fail("Could not read zCode's current effort")
            }
            if steps == 0 { return nil }
            let action = steps > 0 ? kAXIncrementAction : kAXDecrementAction
            guard AXUIElementPerformAction(slider, action as CFString) == .success else {
                return fail("zCode effort slider does not accept \(steps > 0 ? "increase" : "decrease")")
            }
            _ = CodexControlWait.until(timeout: 0.5) { currentEffort() != nil && !Keyboard.userInteracted(since: started) }
            usleep(90_000)
        }
        return currentEffort() == targetEffort ? nil : fail("zCode did not reach effort \(targetEffort)")
    }

    /// Selects a list row: its own press, then an ancestor's (zCode rows are text inside a clickable container), then a click.
    private static func choose(_ row: AXUIElement) -> Bool {
        if AX.press(row) { return true }
        var ancestor = AX.parent(row)
        for _ in 0..<3 {
            guard let current = ancestor else { break }
            if AX.press(current) { return true }
            ancestor = AX.parent(current)
        }
        guard let frame = CodexWindowTracker.axFrame(row) else { return false }
        let saved = CGEvent(source: nil)?.location
        let point = CGPoint(x: frame.midX, y: frame.midY)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        if let saved { CGWarpMouseCursorPosition(saved) }
        return true
    }

    private static func ensurePopoverOpen(button: AXUIElement, since started: TimeInterval) -> Bool {
        if ZCodeUI.isPopoverOpen(for: button) { return true }
        guard !Keyboard.userInteracted(since: started), AX.press(button) else { return false }
        return CodexControlWait.until(timeout: 1.2) {
            !Keyboard.userInteracted(since: started) && ZCodeUI.isPopoverOpen(for: button)
        }
    }

    private static func closePopoverIfOpen(button: AXUIElement) {
        guard let root = ZCodeUI.popoverRoot(for: button) else { return }
        if AXUIElementPerformAction(root, kAXCancelAction as CFString) == .success {
            usleep(60_000)
        }
        if ZCodeUI.isPopoverOpen(for: button) {
            _ = AX.press(button)
        }
    }

    private static func fail(_ reason: String) -> Result {
        Log.info("zcode-model-switch failed reason=\(reason)")
        return .failed(reason)
    }
}
