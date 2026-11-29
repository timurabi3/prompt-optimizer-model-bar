import Foundation

/// Pure parsing and menu-matching helpers for Antigravity IDE's Cascade / Agent model picker.
public enum AntigravityModelParsing {
    /// Ordered longest-first so `"gemini 4 neon"` does not shadow `"orchestrator neon"` and
    /// `"extra high"` matches before `"high"`.
    private static let effortTokens: [(token: String, slug: String)] = [
        ("extra high", "xhigh"),
        ("xhigh", "xhigh"),
        ("high", "high"),
        ("medium", "medium"),
        ("low", "low"),
        ("auto", "auto"),
    ]

    /// Strips optional status badges appended in Antigravity IDE's popup menu items (`New`, `Leaving Soon`, `Notice`).
    public static func stripMenuBadges(_ rawTitle: String) -> String {
        var cleaned = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        for badge in ["Leaving Soon", "Notice", "New"] {
            if cleaned.lowercased().hasSuffix(" " + badge.lowercased()) {
                cleaned = String(cleaned.dropLast(badge.count + 1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return cleaned
    }

    /// Parses `"Select model, current: Gemini 4 Neon Extra High"` or `"Select model, current: Orchestrator (Neon)"`.
    public static func selection(
        forButtonDescription rawDescription: String,
        among models: [CodexModel],
        profiles: [ModelProfile] = ModelKnowledgeBase.builtInProfiles
    ) -> CurrentSelection {
        var trimmed = rawDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "select model, current:"
        if trimmed.lowercased().hasPrefix(prefix) {
            trimmed = String(trimmed.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if trimmed.lowercased().hasPrefix("select model:") {
            trimmed = String(trimmed.dropFirst("select model:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty else {
            return CurrentSelection(modelID: nil, effort: nil)
        }

        // Normalize parenthesized effort (`Gemini 4 Neon (High)`, `GPT-OSS 120B (Medium)`)
        // while keeping Orchestrator variants (`Orchestrator (Neon)`, `Orchestrator (Carbon)`, `Orchestrator (Argon)`) intact.
        let (candidateName, extractedEffort) = splitEffortSuffix(from: trimmed)
        guard let model = matchModel(candidateName: candidateName, fullTitle: trimmed, among: models, profiles: profiles) else {
            return CurrentSelection(modelID: nil, effort: nil)
        }

        let effort: String?
        if let extractedEffort, model.supportedEfforts.isEmpty || model.supportedEfforts.contains(extractedEffort) {
            effort = extractedEffort
        } else if model.supportedEfforts == ["auto"] {
            effort = "auto"
        } else {
            effort = extractedEffort ?? model.defaultEffort
        }
        return CurrentSelection(modelID: model.id, effort: effort)
    }

    /// Matches a popup `AXMenuItem` title (like `"Gemini 4 Neon Medium New"` or `"Orchestrator (Neon) New"`)
    /// against a target `CodexModel`.
    public static func menuItemMatches(
        menuTitle: String,
        model: CodexModel,
        profiles: [ModelProfile] = ModelKnowledgeBase.builtInProfiles
    ) -> Bool {
        let stripped = stripMenuBadges(menuTitle)
        let (baseName, _) = splitEffortSuffix(from: stripped)
        guard let matched = matchModel(candidateName: baseName, fullTitle: stripped, among: [model], profiles: profiles) else {
            return false
        }
        return matched.id == model.id
    }

    /// Canonical effort slug from Antigravity UI effort strings.
    public static func canonicalEffort(fromAntigravityLabel raw: String) -> String? {
        let norm = CurrentModelMatcher.normalize(raw)
        if norm.isEmpty { return nil }
        for entry in effortTokens where norm == entry.token {
            return entry.slug
        }
        return nil
    }

    /// Exact submenu item label in Antigravity IDE (`Low`, `Medium`, `High`, `Extra High`).
    public static func submenuEffortLabel(forSlug slug: String) -> String {
        switch slug.lowercased() {
        case "xhigh": return "Extra High"
        case "high": return "High"
        case "medium": return "Medium"
        case "low": return "Low"
        case "auto": return "Auto"
        default: return slug.capitalized
        }
    }

    /// Full readable picker string (e.g., `"Gemini 4 Neon (XHigh)"` or `"Orchestrator (Neon)"`).
    public static func menuLabel(
        forModelID modelID: String,
        effort: String?,
        among models: [CodexModel],
        profiles: [ModelProfile] = ModelKnowledgeBase.builtInProfiles
    ) -> String? {
        guard let model = models.first(where: { $0.id == modelID }) else { return nil }
        let baseName = canonicalPickerName(for: model, profiles: profiles)
        if model.supportedEfforts == ["auto"] || baseName.lowercased().hasPrefix("orchestrator") {
            return baseName
        }
        let chosen = effort ?? model.defaultEffort
        guard let chosen, !chosen.isEmpty else { return baseName }
        let effortSuffix: String
        switch chosen.lowercased() {
        case "xhigh": effortSuffix = "XHigh"
        case "high": effortSuffix = "High"
        case "medium": effortSuffix = "Medium"
        case "low": effortSuffix = "Low"
        default: effortSuffix = chosen.capitalized
        }
        if baseName.hasSuffix("(\(effortSuffix))") {
            return baseName
        }
        return "\(baseName) (\(effortSuffix))"
    }

    // MARK: - Private helpers

    private static func splitEffortSuffix(from text: String) -> (name: String, effort: String?) {
        // Parenthesized effort at end: "GPT-OSS 120B (Medium)" or "Gemini 4 Neon (Extra High)"
        if let open = text.lastIndex(of: "("), text.hasSuffix(")") {
            let inside = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
            if let eff = canonicalEffort(fromAntigravityLabel: inside) {
                let prefix = String(text[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (prefix, eff)
            }
        }
        // Space-separated effort suffix: "Gemini 4 Neon Medium" / "Gemini 4 Neon Extra High"
        let norm = normalizeParenthesesSafe(text)
        for entry in effortTokens where entry.slug != "auto" {
            if norm.hasSuffix(" " + entry.token) {
                let nameOnly = String(norm.dropLast(entry.token.count + 1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (nameOnly, entry.slug)
            }
        }
        return (text, nil)
    }

    private static func matchModel(
        candidateName: String,
        fullTitle: String,
        among models: [CodexModel],
        profiles: [ModelProfile]
    ) -> CodexModel? {
        let candidateNorm = normalizeParenthesesSafe(candidateName)
        let fullNorm = normalizeParenthesesSafe(fullTitle)

        var bestMatch: (model: CodexModel, score: Int)?
        for model in models {
            var namesToCheck = [model.displayName, model.id]
            if let profile = ModelKnowledgeBase.matchProfile(for: model, in: profiles) {
                namesToCheck.append(contentsOf: profile.aliases)
            }
            for alias in namesToCheck {
                let aliasNorm = normalizeParenthesesSafe(alias)
                guard !aliasNorm.isEmpty else { continue }
                if candidateNorm == aliasNorm || fullNorm == aliasNorm {
                    let score = aliasNorm.count + 100
                    if score > (bestMatch?.score ?? -1) {
                        bestMatch = (model, score)
                    }
                } else if candidateNorm.hasPrefix(aliasNorm + " ") || fullNorm.hasPrefix(aliasNorm + " ") {
                    let score = aliasNorm.count
                    if score > (bestMatch?.score ?? -1) {
                        bestMatch = (model, score)
                    }
                }
            }
        }
        return bestMatch?.model
    }

    private static func canonicalPickerName(for model: CodexModel, profiles: [ModelProfile]) -> String {
        guard let profile = ModelKnowledgeBase.matchProfile(for: model, in: profiles) else {
            return model.displayName
        }
        // Prefer full Antigravity picker aliases like "Gemini 4 Neon" or "Orchestrator (Neon)".
        if let preferred = profile.aliases.first(where: { $0.contains(" ") && !$0.lowercased().hasPrefix("ag-") }) {
            return preferred
        }
        return model.displayName
    }

    private static func normalizeParenthesesSafe(_ text: String) -> String {
        let mapped = text.lowercased().map { ch -> Character in
            (ch == "-" || ch == "_" || ch == "(" || ch == ")") ? " " : ch
        }
        return String(mapped)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
