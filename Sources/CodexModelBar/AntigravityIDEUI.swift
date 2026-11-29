import AppKit
import ApplicationServices
import CoreGraphics
import CodexModelBarCore
import CodexNativeControls

/// Accessibility adapter for Google Antigravity IDE (`com.google.antigravity-ide` / `com.google.antigravity`).
enum AntigravityIDEUI {
    struct Located {
        var composer: AXUIElement?
        var modelButton: AXUIElement?
        var sessionTitle: String?
    }

    /// Locates the active Agent composer (`Message input`), `Select model` button, and conversation title.
    static func locate(in window: AXUIElement) -> Located {
        var located = Located()
        var stack = [window]
        var visited = 0

        while let node = stack.popLast() {
            visited += 1
            if visited > 4_500 { break }

            let role = AX.role(node)
            let desc = AX.string(node, kAXDescriptionAttribute)
            let title = AX.title(node)

            if role == kAXButtonRole as String, located.sessionTitle == nil,
               desc.hasPrefix("Conversation: ") {
                let raw = String(desc.dropFirst("Conversation: ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { located.sessionTitle = raw }
            }

            if (role == kAXPopUpButtonRole as String || role == kAXButtonRole as String),
               desc.hasPrefix("Select model") || title.hasPrefix("Select model") {
                located.modelButton = node
            }

            if role == kAXTextAreaRole as String {
                if !desc.hasPrefix("The editor is not accessible"),
                   desc == "Message input" || title == "Message input" {
                    if AX.isFocused(node) || located.composer == nil {
                        located.composer = node
                    }
                }
            }

            stack.append(contentsOf: AX.children(node).reversed())
        }
        return located
    }

    static func modelButtonLabel(_ button: AXUIElement) -> String {
        let desc = AX.string(button, kAXDescriptionAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
        if !desc.isEmpty { return desc }
        return AX.title(button).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func readSelection(in window: AXUIElement, models: [CodexModel]) -> CurrentSelection {
        guard let btn = locate(in: window).modelButton else {
            return CurrentSelection(modelID: nil, effort: nil)
        }
        return AntigravityModelParsing.selection(forButtonDescription: modelButtonLabel(btn), among: models)
    }

    /// Reads recent visible conversation turns from Antigravity's Agent panel (bounded, never scans code editor buffers).
    static func readConversationContext(in window: AXUIElement, near composer: AXUIElement?, maxChars: Int = 2_400) -> String? {
        var searchRoot: AXUIElement = window
        if let composer {
            var cursor: AXUIElement? = composer
            for _ in 0..<8 {
                guard let parent = cursor.flatMap(AX.parent) else { break }
                cursor = parent
                let role = AX.role(parent)
                if role == "AXWebArea" {
                    searchRoot = parent
                    break
                }
                searchRoot = parent
            }
        }

        var stack = [searchRoot]
        var visited = 0
        var pieces: [String] = []
        var totalChars = 0

        while let node = stack.popLast() {
            visited += 1
            if visited > 1_200 || totalChars >= maxChars { break }
            let role = AX.role(node)
            if role == kAXStaticTextRole as String {
                let text = AX.string(node, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
                if text.count >= 12,
                   !text.hasPrefix("Select model"),
                   text != "Add context",
                   text != "New Conversation",
                   text != "Pinned Conversations" {
                    pieces.append(text)
                    totalChars += text.count + 1
                }
            }
            stack.append(contentsOf: AX.children(node).reversed())
        }

        let joined = pieces.suffix(18).joined(separator: "\n")
        guard !joined.isEmpty else { return nil }
        if joined.count > maxChars {
            return String(joined.suffix(maxChars))
        }
        return joined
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
        modelID: String?,
        effort: String?,
        allModels: [CodexModel],
        antigravityApp: NSRunningApplication,
        windowBounds: CGRect?,
        completion: @escaping (Result) -> Void
    ) {
        guard !isBusy else {
            completion(.failed("Another Antigravity IDE switch is in progress"))
            return
        }
        isBusy = true
        let requestedAt = ProcessInfo.processInfo.systemUptime
        let pid = antigravityApp.processIdentifier

        AX.enqueueAction {
            let outcome = Self.performApply(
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
        targetModelID: String?,
        targetEffort: String?,
        allModels: [CodexModel],
        antigravityApp: NSRunningApplication,
        pid: pid_t,
        windowBounds: CGRect?,
        started: TimeInterval
    ) -> Result {
        guard !Keyboard.userInteracted(since: started) else { return .cancelledForTyping }
        AX.enableWebAccessibility(pid: pid)

        if let windowBounds {
            CodexWindowTracker.raise(windowAt: windowBounds, pid: pid)
        }
        guard CodexInputFocus.activate(antigravityApp, canFocus: { !Keyboard.userInteracted(since: started) }) else {
            return fail("Could not activate Antigravity IDE")
        }
        guard let window = DesktopPromptBridge.targetWindow(pid: pid, matching: windowBounds) else {
            return fail("No Antigravity IDE window available")
        }
        guard let modelButton = AntigravityIDEUI.locate(in: window).modelButton else {
            return fail("Antigravity model selector button not found")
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
            return fail("\(targetModel.displayName) is unavailable in Antigravity IDE")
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
            guard let btn = AntigravityIDEUI.locate(in: window).modelButton else { return false }
            let sel = AntigravityModelParsing.selection(forButtonDescription: AntigravityIDEUI.modelButtonLabel(btn), among: allModels)
            guard sel.modelID == resolvedModelID else { return false }
            if let desiredEffort, targetModel.supportedEfforts.contains(desiredEffort) {
                return sel.effort == desiredEffort || !selectedViaSubmenu
            }
            return true
        }
        closePopupIfOpen(button: modelButton)

        let finalButton = AntigravityIDEUI.locate(in: window).modelButton ?? modelButton
        let finalSelection = AntigravityModelParsing.selection(
            forButtonDescription: AntigravityIDEUI.modelButtonLabel(finalButton),
            among: allModels
        )
        guard finalSelection.modelID == resolvedModelID else {
            return fail("Antigravity IDE did not switch to \(targetModel.displayName)")
        }
        Log.info("antigravity-model-switch result model=\(finalSelection.modelID ?? "none") effort=\(finalSelection.effort ?? "none")")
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
