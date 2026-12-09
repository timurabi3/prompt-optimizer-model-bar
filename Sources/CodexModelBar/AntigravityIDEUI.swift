import AppKit
import ApplicationServices
import CoreGraphics
import CodexModelBarCore
import CodexNativeControls

/// Accessibility adapter for Google Antigravity IDE (`com.google.antigravity-ide`)
/// and standalone Google Antigravity Desktop (`com.google.antigravity`).
enum AntigravityIDEUI {
    struct Located {
        var composer: AXUIElement?
        var modelButton: AXUIElement?
        var sessionTitle: String?
    }

    private static let nodeLimit = 12_000

    /// Locates the active Agent composer (`Message input` or `#antigravity.agentSidePanelInputBox`),
    /// `Select model` button, and conversation title while skipping noisy sidebars and Monaco code editors.
    static func locate(in window: AXUIElement, host: TargetHostApp = .antigravityIDE) -> Located {
        var located = Located()
        var composerRank = -1

        // Fast-path: check the currently focused element first if it belongs to this window's Agent composer.
        var pid: pid_t = 0
        if AXUIElementGetPid(window, &pid) == .success,
           let focused: AXUIElement = AX.attribute(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute),
           let focusedComposer = agentComposerAncestor(of: focused, in: window) {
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
            let desc = AX.string(node, kAXDescriptionAttribute)
            let title = AX.title(node)

            // Skip sidebar navigation and notification toasts so large conversation lists
            // (especially in standalone Antigravity Desktop) never exhaust the walk budget.
            if subrole == "AXLandmarkComplementary" { continue }
            if subrole == "AXLandmarkNavigation" && desc.caseInsensitiveCompare("Sidebar") == .orderedSame {
                continue
            }
            if subrole == "AXLandmarkRegion" && desc.caseInsensitiveCompare("Notifications") == .orderedSame {
                continue
            }

            // In Antigravity IDE, skip VS Code's Monaco editor pane so code editors never steal budget or composer match.
            if host == .antigravityIDE {
                let domID = AX.string(node, "AXDOMIdentifier")
                if domID == "workbench.parts.editor" { continue }
            }

            if role == kAXButtonRole as String, located.sessionTitle == nil,
               desc.hasPrefix("Conversation: ") {
                let raw = String(desc.dropFirst("Conversation: ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { located.sessionTitle = raw }
            }

            if (role == kAXPopUpButtonRole as String || role == kAXButtonRole as String),
               desc.lowercased().hasPrefix("select model") || title.lowercased().hasPrefix("select model") {
                located.modelButton = node
            }

            if role == kAXTextAreaRole as String {
                let rank = scoreComposerCandidate(node, desc: desc, title: title)
                if rank > composerRank {
                    located.composer = node
                    composerRank = rank
                }
            }

            if located.composer != nil && composerRank >= 3 && located.modelButton != nil && located.sessionTitle != nil {
                break
            }

            stack.append(contentsOf: AX.children(node).reversed())
        }

        // If we located the composer but the model button was missed (or vice versa), scan the composer's card.
        if let composer = located.composer, located.modelButton == nil {
            located.modelButton = findModelButtonNear(composer: composer)
        }
        return located
    }

    /// Scores an `AXTextArea` candidate for Antigravity's Agent composer (-1 rejects code editors).
    private static func scoreComposerCandidate(_ node: AXUIElement, desc: String, title: String) -> Int {
        if desc.hasPrefix("The editor is not accessible") { return -1 }
        let classes = ((AX.attribute(node, "AXDOMClassList") as [String]?) ?? []).map { $0.lowercased() }
        if classes.contains("native-edit-context") || classes.contains("inputarea") {
            return -1
        }
        let focusedBoost = AX.isFocused(node) ? 1 : 0
        if desc.caseInsensitiveCompare("Message input") == .orderedSame
            || title.caseInsensitiveCompare("Message input") == .orderedSame {
            return 3 + focusedBoost
        }
        if isInsideComposerCard(node) {
            return 2 + focusedBoost
        }
        let placeholder = AX.string(node, "AXPlaceholderValue").lowercased()
        if placeholder.contains("ask anything") || placeholder.contains("message") || placeholder.contains("prompt") {
            return 1 + focusedBoost
        }
        return -1
    }

    private static func isInsideComposerCard(_ node: AXUIElement) -> Bool {
        var current = AX.parent(node)
        for _ in 0..<8 {
            guard let ancestor = current else { break }
            let domID = AX.string(ancestor, "AXDOMIdentifier").lowercased()
            if domID.contains("agentsidepanelinputbox") || domID.contains("composer") {
                return true
            }
            let classes = ((AX.attribute(ancestor, "AXDOMClassList") as [String]?) ?? []).map { $0.lowercased() }
            if classes.contains(where: { $0.contains("surface-composer") }) {
                return true
            }
            current = AX.parent(ancestor)
        }
        return false
    }

    private static func agentComposerAncestor(of element: AXUIElement, in window: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = element
        var candidate: AXUIElement?
        var belongsToWindow = false
        for _ in 0..<40 {
            guard let node = current else { break }
            if CFEqual(node, window) {
                belongsToWindow = true
                break
            }
            if candidate == nil, AX.role(node) == kAXTextAreaRole as String {
                let desc = AX.string(node, kAXDescriptionAttribute)
                let title = AX.title(node)
                if scoreComposerCandidate(node, desc: desc, title: title) >= 2 {
                    candidate = node
                }
            }
            current = AX.parent(node)
        }
        return belongsToWindow ? candidate : nil
    }

    private static func findModelButtonNear(composer: AXUIElement) -> AXUIElement? {
        var current = AX.parent(composer)
        var card: AXUIElement?
        for level in 1...8 {
            guard let ancestor = current else { break }
            let classes = ((AX.attribute(ancestor, "AXDOMClassList") as [String]?) ?? []).map { $0.lowercased() }
            if classes.contains(where: { $0.contains("surface-composer") }) {
                card = ancestor
                break
            }
            if level == 4 { card = ancestor }
            current = AX.parent(ancestor)
        }
        guard let card else { return nil }
        return AX.first(in: card, limit: 150) { node in
            let role = AX.role(node)
            guard role == kAXPopUpButtonRole as String || role == kAXButtonRole as String else { return false }
            let desc = AX.string(node, kAXDescriptionAttribute).lowercased()
            let title = AX.title(node).lowercased()
            return desc.hasPrefix("select model") || title.hasPrefix("select model")
        }
    }

    static func modelButtonLabel(_ button: AXUIElement) -> String {
        let desc = AX.string(button, kAXDescriptionAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
        if !desc.isEmpty { return desc }
        return AX.title(button).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func readSelection(in window: AXUIElement, host: TargetHostApp = .antigravityIDE, models: [CodexModel]) -> CurrentSelection {
        guard let btn = locate(in: window, host: host).modelButton else {
            return CurrentSelection(modelID: nil, effort: nil)
        }
        return AntigravityModelParsing.selection(forButtonDescription: modelButtonLabel(btn), among: models)
    }

    static func readConversationContext(near composer: AXUIElement, maxChars: Int) -> String? {
        guard let agentPanel = ConversationExcerpt.ancestor(of: composer, matching: { AX.role($0) == "AXWebArea" })
        else { return nil }
        return ConversationExcerpt.read(
            from: agentPanel,
            excluding: composer,
            maxChars: maxChars,
            skippingSubroles: ["AXLandmarkNavigation", "AXLandmarkComplementary"]
        )
    }

    static func popupMenuItems(for modelButton: AXUIElement) -> [AXUIElement] {
        let linked: [AXUIElement] = AX.attribute(modelButton, "AXLinkedUIElements") ?? []
        var items: [AXUIElement] = []
        for root in linked {
            items.append(contentsOf: AX.all(in: root, limit: 300) { node in
                AX.role(node) == kAXMenuItemRole as String
            })
        }
        return items
    }

    static func submenuItems(for menuItem: AXUIElement) -> [AXUIElement] {
        let linked: [AXUIElement] = AX.attribute(menuItem, "AXLinkedUIElements") ?? []
        var items: [AXUIElement] = []
        for root in linked {
            items.append(contentsOf: AX.all(in: root, limit: 150) { node in
                AX.role(node) == kAXMenuItemRole as String
            })
        }
        return items
    }
}

/// Switches Antigravity IDE's active model and reasoning effort via its native `Select model` popup and effort submenus.
/// Never submits the composer prompt.
final class AntigravityIDEModelSwitcher {
    enum Result {
        case switched(CurrentSelection)
        case alreadyCurrent(CurrentSelection)
        case cancelledForTyping
        case failed(String)
    }

    private(set) var isBusy = false

    func apply(
        host: TargetHostApp = .antigravityIDE,
        modelID: String?,
        effort: String?,
        allModels: [CodexModel],
        antigravityApp: NSRunningApplication,
        windowBounds: CGRect?,
        completion: @escaping (Result) -> Void
    ) {
        guard !isBusy else {
            completion(.failed("Another \(host.displayName) switch is in progress"))
            return
        }
        isBusy = true
        let requestedAt = ProcessInfo.processInfo.systemUptime
        let pid = antigravityApp.processIdentifier

        AX.enqueueAction {
            let outcome = Self.performApply(
                host: host,
                targetModelID: modelID,
                targetEffort: effort,
                allModels: allModels,
                antigravityApp: antigravityApp,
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
        host: TargetHostApp,
        targetModelID: String?,
        targetEffort: String?,
        allModels: [CodexModel],
        antigravityApp: NSRunningApplication,
        pid: pid_t,
        windowBounds: CGRect?,
        started: TimeInterval
    ) -> Result {
        guard !Keyboard.userInteracted(since: started) else { return .cancelledForTyping }
        AX.enableWebAccessibility(pid: pid, includeEnhancedUI: host.prefersEnhancedWebAccessibility)

        if let windowBounds {
            CodexWindowTracker.raise(windowAt: windowBounds, pid: pid)
        }
        guard CodexInputFocus.activate(antigravityApp, canFocus: { !Keyboard.userInteracted(since: started) }) else {
            return fail("Could not activate \(host.displayName)")
        }
        guard let window = DesktopPromptBridge.targetWindow(pid: pid, matching: windowBounds) else {
            return fail("No \(host.displayName) window available")
        }
        _ = AX.enableWebAccessibilityIfNeeded(pid: pid, window: window, preferEnhancedUI: host.prefersEnhancedWebAccessibility)
        guard let modelButton = AntigravityIDEUI.locate(in: window, host: host).modelButton
            ?? CodexControlWait.poll(timeout: 0.8, { AntigravityIDEUI.locate(in: window, host: host).modelButton }) else {
            return fail("\(host.shortLabel) model selector button not found")
        }

        let initialSelection = AntigravityModelParsing.selection(
            forButtonDescription: AntigravityIDEUI.modelButtonLabel(modelButton),
            among: allModels
        )
        let resolvedModelID = targetModelID ?? initialSelection.modelID
        guard let resolvedModelID,
              let targetModel = allModels.first(where: { $0.id == resolvedModelID }) else {
            return fail("Requested Antigravity model is unavailable")
        }

        let needsModelSwitch = resolvedModelID != initialSelection.modelID
        let needsEffortSwitch = targetEffort != nil && targetEffort != initialSelection.effort && targetModel.supportedEfforts.count > 1

        if !needsModelSwitch && !needsEffortSwitch {
            return .alreadyCurrent(initialSelection)
        }

        guard ensurePopupOpen(button: modelButton, since: started) else {
            return Keyboard.userInteracted(since: started) ? .cancelledForTyping : fail("Could not open Antigravity model menu")
        }

        let items = AntigravityIDEUI.popupMenuItems(for: modelButton)
        guard let targetItem = items.first(where: { item in
            AntigravityModelParsing.menuItemMatches(menuTitle: AX.title(item), model: targetModel)
        }) else {
            closePopupIfOpen(button: modelButton)
            return fail("\(targetModel.displayName) is unavailable in \(host.displayName)")
        }

        // Determine desired effort: explicit request -> or if only switching models and target supports >1 efforts, press item or preserve effort if requested.
        let desiredEffort = targetEffort
        let hasEffortSubmenu: Bool = {
            if let flag: NSNumber = AX.attribute(targetItem, "AXHasPopup") {
                return flag.boolValue
            }
            return false
        }()

        var selectedViaSubmenu = false
        if let desiredEffort,
           targetModel.supportedEfforts.count > 1,
           hasEffortSubmenu,
           let itemFrame = CodexWindowTracker.axFrame(targetItem) {
            let savedCursor = CGEvent(source: nil)?.location
            let hoverPoint = CGPoint(x: itemFrame.midX, y: itemFrame.midY)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: hoverPoint, mouseButton: .left)?
                .post(tap: .cghidEventTap)

            let desiredLabel = AntigravityModelParsing.submenuEffortLabel(forSlug: desiredEffort).lowercased()
            let effortItem = CodexControlWait.poll(timeout: 1.0) { () -> AXUIElement? in
                guard !Keyboard.userInteracted(since: started) else { return nil }
                return AntigravityIDEUI.submenuItems(for: targetItem).first { sub in
                    let t = AX.title(sub).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return t == desiredLabel || t.hasPrefix(desiredLabel + " ")
                }
            }
            if let savedCursor {
                CGWarpMouseCursorPosition(savedCursor)
            }
            if let effortItem {
                guard !Keyboard.userInteracted(since: started), AX.press(effortItem) else {
                    closePopupIfOpen(button: modelButton)
                    return Keyboard.userInteracted(since: started) ? .cancelledForTyping : fail("Failed pressing effort option")
                }
                selectedViaSubmenu = true
            }
        }

        if !selectedViaSubmenu {
            guard !Keyboard.userInteracted(since: started), AX.press(targetItem) else {
                closePopupIfOpen(button: modelButton)
                return Keyboard.userInteracted(since: started) ? .cancelledForTyping : fail("Failed selecting Antigravity model")
            }
        }

        _ = CodexControlWait.until(timeout: 1.2) {
            guard let btn = AntigravityIDEUI.locate(in: window, host: host).modelButton else { return false }
            let sel = AntigravityModelParsing.selection(forButtonDescription: AntigravityIDEUI.modelButtonLabel(btn), among: allModels)
            guard sel.modelID == resolvedModelID else { return false }
            if let desiredEffort, targetModel.supportedEfforts.contains(desiredEffort) {
                return sel.effort == desiredEffort || !selectedViaSubmenu
            }
            return true
        }
        closePopupIfOpen(button: modelButton)

        let finalButton = AntigravityIDEUI.locate(in: window, host: host).modelButton ?? modelButton
        let finalSelection = AntigravityModelParsing.selection(
            forButtonDescription: AntigravityIDEUI.modelButtonLabel(finalButton),
            among: allModels
        )
        guard finalSelection.modelID == resolvedModelID else {
            return fail("\(host.displayName) did not switch to \(targetModel.displayName)")
        }
        Log.info("antigravity-model-switch host=\(host.rawValue) result model=\(finalSelection.modelID ?? "none") effort=\(finalSelection.effort ?? "none")")
        return .switched(finalSelection)
    }

    private static func ensurePopupOpen(button: AXUIElement, since started: TimeInterval) -> Bool {
        if !AntigravityIDEUI.popupMenuItems(for: button).isEmpty {
            return true
        }
        guard !Keyboard.userInteracted(since: started), AX.press(button) else { return false }
        return CodexControlWait.until(timeout: 1.2) {
            !Keyboard.userInteracted(since: started) && !AntigravityIDEUI.popupMenuItems(for: button).isEmpty
        }
    }

    private static func closePopupIfOpen(button: AXUIElement) {
        if !AntigravityIDEUI.popupMenuItems(for: button).isEmpty {
            let linked: [AXUIElement] = AX.attribute(button, "AXLinkedUIElements") ?? []
            if let first = linked.first,
               AXUIElementPerformAction(first, kAXCancelAction as CFString) == .success {
                usleep(60_000)
            }
            if !AntigravityIDEUI.popupMenuItems(for: button).isEmpty {
                _ = AX.press(button)
            }
        }
    }

    private static func fail(_ reason: String) -> Result {
        Log.info("antigravity-model-switch failed reason=\(reason)")
        return .failed(reason)
    }
}
