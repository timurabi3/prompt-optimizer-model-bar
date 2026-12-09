import ApplicationServices

/// Reads only the accessibility subtree that the host exposes for the active chat.
/// Keep the latest material first in the capture budget, with room for the original task.
enum ConversationExcerpt {
    static func ancestor(of composer: AXUIElement, matching predicate: (AXUIElement) -> Bool) -> AXUIElement? {
        var node = AX.parent(composer)
        for _ in 0..<32 {
            guard let current = node else { break }
            if predicate(current) { return current }
            node = AX.parent(current)
        }
        return nil
    }

    /// `skippingSubroles` leaves out whole regions such as a sidebar task list (`AXLandmarkComplementary`).
    static func read(from root: AXUIElement, excluding composer: AXUIElement, maxChars: Int = 24_000,
                     skippingSubroles: Set<String> = []) -> String? {
        guard maxChars > 0 else { return nil }
        let openingBudget = min(4_000, maxChars / 5)
        let recent = scan(from: root, excluding: composer, newestFirst: true,
                          budget: maxChars - openingBudget, nodeLimit: 5_000, skippingSubroles: skippingSubroles)
        guard !recent.text.isEmpty else { return nil }
        guard recent.truncated else { return recent.text }

        let marker = "\n\n[Middle of accessible conversation omitted]\n\n"
        let opening = scan(from: root, excluding: composer, newestFirst: false,
                           budget: max(0, openingBudget - marker.count), nodeLimit: 1_000,
                           stoppingAt: recent.edge, skippingSubroles: skippingSubroles)
        if opening.text.isEmpty { return recent.text }
        return opening.text + (opening.reachedEdge ? "\n" : marker) + recent.text
    }

    private static func scan(
        from root: AXUIElement, excluding composer: AXUIElement, newestFirst: Bool,
        budget: Int, nodeLimit: Int, stoppingAt boundary: AXUIElement? = nil,
        skippingSubroles: Set<String> = []
    ) -> (text: String, edge: AXUIElement?, truncated: Bool, reachedEdge: Bool) {
        var nodes = [root]
        var pieces: [String] = []
        var remaining = budget
        var edge: AXUIElement?
        var visited = 0
        var reachedEdge = false
        var clipped = false
        let chrome = ["Copy", "Fork from here", "Read aloud", "Work with Codex", "Do anything",
                      "Add context", "New Conversation", "Pinned Conversations"]
        let skippedRoles = ["AXButton", "AXMenu", "AXMenuItem", "AXPopUpButton",
                            "AXToolbar", "AXNavigation", "AXOutline", "AXTextArea", "AXTextField"]

        while remaining > 0, visited < nodeLimit, let node = nodes.popLast() {
            visited += 1
            if let boundary, CFEqual(node, boundary) {
                reachedEdge = true
                break
            }
            if CFEqual(node, composer) { continue }
            let role = AX.role(node)
            if skippedRoles.contains(role) { continue }
            if !skippingSubroles.isEmpty, skippingSubroles.contains(AX.string(node, kAXSubroleAttribute)) { continue }
            if role == kAXStaticTextRole as String {
                var text = AX.string(node, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    text = AX.title(node).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard !text.isEmpty, !chrome.contains(text), !text.hasPrefix("Select model") else { continue }
                if !pieces.isEmpty { remaining -= 1 }
                guard remaining > 0 else {
                    clipped = true
                    break
                }
                edge = node
                let excerpt = newestFirst ? text.suffix(remaining) : text.prefix(remaining)
                pieces.append(String(excerpt))
                remaining -= excerpt.count
                clipped = excerpt.count < text.count
                continue
            }
            let children = AX.children(node)
            if newestFirst {
                nodes.append(contentsOf: children)
            } else {
                nodes.append(contentsOf: children.reversed())
            }
        }
        if newestFirst { pieces.reverse() }
        return (pieces.joined(separator: "\n"), edge, clipped || !nodes.isEmpty, reachedEdge)
    }
}
