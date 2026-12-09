import Foundation

/// Pure parsing and normalization helpers for Claude Desktop's Claude Code UI.
public enum ClaudeModelParsing {
    /// Parses the `Model: ...` / `Modell: ...` popup button title observed in Claude Desktop.
    /// Examples: `"Model: Sonnet 5.5 Extra"`, `"Model: Opus 5.5 High"`, `"Modell: Opus 5.5 Hoch"`, `"Model: Haiku 5.5"`.
    public static func selection(forButtonTitle title: String, among models: [CodexModel]) -> CurrentSelection {
        var trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("model:") {
            trimmed = String(trimmed.dropFirst("model:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if lower.hasPrefix("modell:") {
            trimmed = String(trimmed.dropFirst("modell:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// Maps Claude Desktop UI effort labels (`Low`/`Niedrig`, `Medium`/`Mittel`, `High`/`Hoch`, `Extra`, `Max`, `Ultracode`) to canonical slugs.
    public static func canonicalEffort(fromClaudeLabel raw: String) -> String? {
        let norm = CurrentModelMatcher.normalize(raw)
        if norm.isEmpty { return nil }
        if norm.hasPrefix("extra") || norm == "xhigh" { return "xhigh" }
        if norm.hasPrefix("low") || norm.hasPrefix("niedrig") || norm.hasPrefix("gering") { return "low" }
        if norm.hasPrefix("medium") || norm.hasPrefix("mittel") { return "medium" }
        if norm.hasPrefix("high") || norm.hasPrefix("hoch") { return "high" }
        if norm.hasPrefix("max") { return "max" }
        if norm.hasPrefix("ultra") { return "ultra" }
        return nil
    }

    /// Maps a canonical effort slug (`xhigh`, `high`, etc.) to Claude Desktop's English submenu item prefix.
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

    /// Accepted English and German effort submenu labels for a canonical effort slug.
    public static func claudeMenuLabels(forEffortSlug slug: String) -> [String] {
        switch slug.lowercased() {
        case "xhigh": return ["Extra", "Extra hoch"]
        case "low": return ["Low", "Niedrig", "Gering"]
        case "medium": return ["Medium", "Mittel"]
        case "high": return ["High", "Hoch"]
        case "max": return ["Max"]
        case "ultra": return ["Ultracode"]
        default: return [slug.capitalized]
        }
    }

    /// Normalizes text read from Electron/ProseMirror or Chromium AXTextArea elements.
    /// Empty ProseMirror editors often expose `"\n"` or zero-width spaces as their `AXValue`.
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
