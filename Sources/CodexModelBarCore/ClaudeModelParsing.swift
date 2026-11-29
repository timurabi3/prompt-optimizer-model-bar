import Foundation

/// Pure parsing and normalization helpers for Claude Desktop's Claude Code UI.
public enum ClaudeModelParsing {
    /// Parses the `Model: ...` popup button title observed in Claude Desktop.
    /// Examples: `"Model: Sonnet 5.5 Extra"`, `"Model: Opus 5.5 High"`, `"Model: Haiku 5.5"`.
    public static func selection(forButtonTitle title: String, among models: [CodexModel]) -> CurrentSelection {
        var trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("model:") {
            trimmed = String(trimmed.dropFirst("model:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, let model = CurrentModelMatcher.model(forTitle: trimmed, among: models) else {
            return CurrentSelection(modelID: nil, effort: nil)
        }
        let normalizedTitle = CurrentModelMatcher.normalize(trimmed)
        let normalizedName = CurrentModelMatcher.normalize(model.displayName)
        let suffix = normalizedTitle.dropFirst(normalizedName.count).trimmingCharacters(in: .whitespaces)
        let effort = canonicalEffort(fromClaudeLabel: suffix)
        return CurrentSelection(modelID: model.id, effort: effort)
    }

    /// Maps Claude Desktop UI effort labels (`Low`, `Medium`, `High`, `Extra`, `Max`, `Ultracode`) to canonical slugs.
    public static func canonicalEffort(fromClaudeLabel raw: String) -> String? {
        let norm = CurrentModelMatcher.normalize(raw)
        if norm.isEmpty { return nil }
        if norm.hasPrefix("extra") || norm == "xhigh" { return "xhigh" }
        if norm.hasPrefix("low") { return "low" }
        if norm.hasPrefix("medium") { return "medium" }
        if norm.hasPrefix("high") { return "high" }
        if norm.hasPrefix("max") { return "max" }
        if norm.hasPrefix("ultra") { return "ultra" }
        return nil
    }

    /// Maps a canonical effort slug (`xhigh`, `high`, etc.) to Claude Desktop's submenu item prefix.
    public static func claudeMenuLabel(forEffortSlug slug: String) -> String {
        switch slug.lowercased() {
        case "xhigh": return "Extra"
        case "low": return "Low"
        case "medium": return "Medium"
        case "high": return "High"
        case "max": return "Max"
        case "ultra": return "Ultracode"
        default: return slug.capitalized
        }
    }

    /// Normalizes text read from Electron/ProseMirror or Chromium AXTextArea elements.
    /// Empty ProseMirror editors often expose `"\n"` as their `AXValue`.
    public static func cleanComposerText(value: String?, title: String, placeholder: String) -> String {
        guard let value else { return "" }
        var visible = ComposerText.visibleText(value: value, placeholder: placeholder)
        visible = ComposerText.visibleText(value: visible, placeholder: title)
        if visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ""
        }
        return visible
    }
}
