import Foundation

/// Pure parsing and matching helpers for zCode's composer model picker.
///
/// zCode shows the active selection as one button, `"<model> <effort>"` (`GLM-5.3-Flash Max`), and
/// lists models in a `Select model` popover (`GLM-5.4 Vision`, `GLM-5.3`) beside an `Effort` slider.
public enum ZCodeModelParsing {
    /// Weakest to strongest: the order of the `Effort` slider's steps.
    public static let effortOrder = ["low", "medium", "high", "xhigh", "max"]

    /// Longest first, so `"extra high"` is not read as `"high"`.
    private static let effortTokens: [(token: String, slug: String)] = [
        ("extra high", "xhigh"),
        ("x high", "xhigh"),
        ("xhigh", "xhigh"),
        ("high", "high"),
        ("medium", "medium"),
        ("low", "low"),
        ("max", "max"),
    ]

    /// Capability badges zCode appends to list entries (`GLM-5.4 Vision`).
    private static let badges = ["vision", "new", "beta"]

    /// Canonical effort slug from a zCode label such as `Max` or `XHigh`.
    public static func canonicalEffort(fromLabel raw: String) -> String? {
        let norm = normalize(raw)
        return effortTokens.first { $0.token == norm }?.slug
    }

    /// Label zCode shows for an effort slug.
    public static func effortLabel(forSlug slug: String) -> String {
        switch slug.lowercased() {
        case "xhigh": return "XHigh"
        case "max": return "Max"
        case "high": return "High"
        case "medium": return "Medium"
        case "low": return "Low"
        default: return slug.capitalized
        }
    }

    /// Removes trailing capability badges from a list entry.
    public static func stripBadges(_ rawTitle: String) -> String {
        var words = rawTitle.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        while let last = words.last, badges.contains(last.lowercased()), words.count > 1 {
            words.removeLast()
        }
        return words.joined(separator: " ")
    }

    /// Splits `"GLM-5.3-Flash Max"` into the model name and its effort.
    public static func splitEffort(from label: String) -> (name: String, effort: String?) {
        let cleaned = stripBadges(label.trimmingCharacters(in: .whitespacesAndNewlines))
        let norm = normalize(cleaned)
        for entry in effortTokens where norm.hasSuffix(" " + entry.token) {
            let words = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let tokenWords = entry.token.split(separator: " ").count
            guard words.count > tokenWords else { continue }
            let name = words.dropLast(tokenWords).joined(separator: " ")
            return (stripBadges(name), entry.slug)
        }
        return (cleaned, nil)
    }

    /// Strips an optional `<provider>/` prefix from zCode model labels (e.g. `"zai/GLM-5.4"` -> `"GLM-5.4"`).
    public static func stripProviderPrefix(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slash = trimmed.lastIndex(of: "/") else { return trimmed }
        let suffix = String(trimmed[trimmed.index(after: slash)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return suffix.isEmpty ? trimmed : suffix
    }

    /// Reads the composer's model button label (`GLM-5.3-Flash Max` or `zai/GLM-5.4 High`) against the offered models.
    public static func selection(
        forButtonLabel rawLabel: String,
        among models: [CodexModel],
        profiles: [ModelProfile] = ModelKnowledgeBase.builtInProfiles
    ) -> CurrentSelection {
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return CurrentSelection(modelID: nil, effort: nil) }

        let (name, extractedEffort) = splitEffort(from: trimmed)
        let unprefixedName = stripProviderPrefix(name)
        guard let model = matchModel(name: name, among: models, profiles: profiles)
            ?? (unprefixedName != name ? matchModel(name: unprefixedName, among: models, profiles: profiles) : nil) else {
            return CurrentSelection(modelID: nil, effort: nil)
        }
        let effort: String?
        if let extractedEffort, model.supportedEfforts.isEmpty || model.supportedEfforts.contains(extractedEffort) {
            effort = extractedEffort
        } else {
            effort = extractedEffort ?? model.defaultEffort
        }
        return CurrentSelection(modelID: model.id, effort: effort)
    }

    /// Whether a model list entry (`GLM-5.3-Flash Vision` or `zai/GLM-5.3-Flash Vision`) is the given model.
    public static func listEntryMatches(
        title: String,
        model: CodexModel,
        profiles: [ModelProfile] = ModelKnowledgeBase.builtInProfiles
    ) -> Bool {
        let name = stripBadges(title.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !name.isEmpty else { return false }
        let unprefixed = stripProviderPrefix(name)
        // Exact names only: `GLM-5.3-Flash` starts with `GLM-5.3`, but is another row of the list.
        return matchModel(name: name, among: [model], profiles: profiles, exactOnly: true)?.id == model.id
            || (unprefixed != name && matchModel(name: unprefixed, among: [model], profiles: profiles, exactOnly: true)?.id == model.id)
    }

    /// How many `Effort` slider steps lead from one effort to another (positive: stronger), within the model's own levels.
    public static func effortSteps(from current: String?, to target: String, supported: [String]) -> Int? {
        let levels = supported.isEmpty ? effortOrder : effortOrder.filter { supported.contains($0) }
        guard let targetIndex = levels.firstIndex(of: target.lowercased()) else { return nil }
        guard let current, let currentIndex = levels.firstIndex(of: current.lowercased()) else { return nil }
        return targetIndex - currentIndex
    }

    private static func matchModel(
        name: String,
        among models: [CodexModel],
        profiles: [ModelProfile],
        exactOnly: Bool = false
    ) -> CodexModel? {
        let candidate = normalize(name)
        guard !candidate.isEmpty else { return nil }

        var best: (model: CodexModel, score: Int)?
        for model in models {
            var names = [model.displayName, model.id]
            if let profile = ModelKnowledgeBase.matchProfile(for: model, in: profiles) {
                names.append(contentsOf: profile.aliases)
            }
            for alias in names {
                let aliasNorm = normalize(alias)
                guard !aliasNorm.isEmpty else { continue }
                let score: Int
                if candidate == aliasNorm {
                    score = aliasNorm.count + 100
                } else if !exactOnly, candidate.hasPrefix(aliasNorm + " ") {
                    score = aliasNorm.count
                } else {
                    continue
                }
                if score > (best?.score ?? -1) { best = (model, score) }
            }
        }
        return best?.model
    }

    private static func normalize(_ text: String) -> String {
        let mapped = text.lowercased().map { ch -> Character in
            (ch == "-" || ch == "_" || ch == "(" || ch == ")") ? " " : ch
        }
        return String(mapped)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
