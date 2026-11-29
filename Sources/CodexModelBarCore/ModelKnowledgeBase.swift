import Foundation

/// Cost/capability tier of a target execution model.
public enum ModelCapabilityTier: String, Codable, Equatable, Hashable, Sendable {
    case budget
    case efficient
    case workhorse
    case flagship
    case specializedPeak
}

/// Rich benchmark, cost, effort, and capability metadata fed to Gemini during model evaluation.
public struct ModelProfile: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var displayName: String
    public var aliases: [String]
    public var hostApps: [TargetHostApp]
    public var tier: ModelCapabilityTier
    public var legacy: Bool
    public var supportedEfforts: [String]
    public var defaultEffort: String
    public var contextWindow: Int
    /// Relative subscription/credit burn multiplier compared to the everyday workhorse baseline (1.0x).
    public var relativeUsageCost: Double
    public var referencePricing: String
    public var benchmarks: [String: String]
    public var strengths: [String]
    public var weaknesses: [String]
    public var bestFor: String

    public init(
        id: String,
        displayName: String,
        aliases: [String] = [],
        hostApps: [TargetHostApp],
        tier: ModelCapabilityTier,
        legacy: Bool = false,
        supportedEfforts: [String],
        defaultEffort: String,
        contextWindow: Int,
        relativeUsageCost: Double,
        referencePricing: String,
        benchmarks: [String: String],
        strengths: [String],
        weaknesses: [String],
        bestFor: String
    ) {
        self.id = id
        self.displayName = displayName
        self.aliases = aliases
        self.hostApps = hostApps
        self.tier = tier
        self.legacy = legacy
        self.supportedEfforts = supportedEfforts
        self.defaultEffort = defaultEffort
        self.contextWindow = contextWindow
        self.relativeUsageCost = relativeUsageCost
        self.referencePricing = referencePricing
        self.benchmarks = benchmarks
        self.strengths = strengths
        self.weaknesses = weaknesses
        self.bestFor = bestFor
    }

    /// Converts a profile into a `CodexModel` usable by the toolbar buttons and reasoning slider.
    public func asCodexModel() -> CodexModel {
        CodexModel(
            id: id,
            displayName: displayName,
            description: bestFor,
            hidden: legacy,
            supportedEfforts: supportedEfforts,
            defaultEffort: defaultEffort,
            speedTiers: []
        )
    }
}

/// Maintained November 2026 model database covering Codex and Claude Desktop coding models.
public enum ModelKnowledgeBase {
    public static let claudeDesktopModelOrder = [
        "claude-haiku-5-5",
        "claude-sonnet-5-5",
        "claude-opus-5-5",
        "claude-fable-5-2",
    ]

    public static let builtInProfiles: [ModelProfile] = [
        // MARK: - OpenAI Codex Models
        ModelProfile(
            id: "gpt-6-luna",
            displayName: "GPT-6-Luna",
            aliases: ["gpt-6-luna", "GPT-6 Luna", "luna"],
            hostApps: [.codex],
            tier: .budget,
            legacy: false,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
            defaultEffort: "medium",
            contextWindow: 272_000,
            relativeUsageCost: 0.05,
            referencePricing: "$0.10/M input, $0.50/M output (5% of Sol)",
            benchmarks: [
                "Positioning": "Ultra-fast lightweight coding & boilerplate tier",
                "Latency": "Sub-second to very low latency",
            ],
            strengths: [
                "Minimal subscription usage consumption (0.05x baseline)",
                "Fast execution for trivial edits, typos, renames, config tweaks, simple scripts, and boilerplate",
            ],
            weaknesses: [
                "Not reliable for subtle multi-file architecture, concurrency races, or deep security audits",
            ],
            bestFor: "Trivial/small localized edits, formatting, simple regex/scripts, boilerplate, basic Q&A"
        ),
        ModelProfile(
            id: "gpt-6.1-terra",
            displayName: "GPT-6.1 Terra",
            aliases: ["gpt-6.1-terra", "GPT-6.1-Terra", "GPT-6.1 Terra", "terra"],
            hostApps: [.codex],
            tier: .efficient,
            legacy: false,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "low",
            contextWindow: 500_000,
            relativeUsageCost: 0.50,
            referencePricing: "$1.00/M input, $5.00/M output (50% of Sol)",
            benchmarks: [
                "Terminal-Bench-Science": "Strong efficient code & tool execution",
                "Visual / Computer Use": "Excels at UI, layout, and multimodal inspection",
                "Context": "500K tokens",
            ],
            strengths: [
                "Half the cost of Sol and ~1/8th the cost of Astra",
                "Very capable on straightforward feature additions, automation logic edits, UI tweaks, and visual tasks",
                "500K context window handles large single-repo files cleanly",
            ],
            weaknesses: [
                "Trails Sol and Astra on tangled legacy refactors, deep invariant proofs, or adversarial debugging",
            ],
            bestFor: "Straightforward edits to existing automation/scripts, UI/frontend work, moderate 1-3 file changes"
        ),
        ModelProfile(
            id: "gpt-6.2-sol",
            displayName: "GPT-6.2-Sol",
            aliases: ["gpt-6.2-sol", "GPT-6.2 Sol", "GPT-6.2-Sol", "sol"],
            hostApps: [.codex],
            tier: .workhorse,
            legacy: false,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "low",
            contextWindow: 500_000,
            relativeUsageCost: 1.0,
            referencePricing: "$2.00/M input, $10.00/M output (1.0x baseline; ~1/4th Astra cost)",
            benchmarks: [
                "DeepSWE v1.1": "Tracks close to flagship Astra on multi-step SWE tasks (~80% cost reduction per task)",
                "Agentic Coding": "Primary workhorse for multi-file debugging, refactoring, and test suites",
                "Context": "500K tokens",
            ],
            strengths: [
                "Best everyday coding quality-per-token ratio across Codex",
                "Reliably executes multi-file implementations, bug investigations, API integrations, and test writing",
                "Large 500K context window",
            ],
            weaknesses: [
                "Can require xhigh/max effort or upgrade to Astra on extreme cross-system architecture or security-critical design",
            ],
            bestFor: "Standard to moderately complex engineering, multi-file debugging, feature implementation, test suites"
        ),
        ModelProfile(
            id: "gpt-6.2-astra",
            displayName: "GPT-6.2-Astra",
            aliases: ["gpt-6.2-astra", "GPT-6.2 Astra", "GPT-6.2-Astra", "astra"],
            hostApps: [.codex],
            tier: .flagship,
            legacy: false,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "low",
            contextWindow: 272_000,
            relativeUsageCost: 4.0,
            referencePricing: "$8.00/M input, $40.00/M output (4.0x baseline — highest usage burn)",
            benchmarks: [
                "DeepSWE v1.1 / FrontierCode": "Top OpenAI frontier software engineering accuracy",
                "Agents' Last Exam": "Flagship long-horizon multi-step reasoning",
                "Context": "272K tokens",
            ],
            strengths: [
                "Highest reliability on ambiguous, deeply coupled architecture, concurrency/lock-free bugs, and security audits",
                "Strongest long-horizon invariant tracking",
            ],
            weaknesses: [
                "Consumes ~4x Sol / ~8x Terra subscription quota; slower turn times; wasteful for routine changes",
            ],
            bestFor: "High-risk architectural overhauls, cryptography/security audits, subtle race conditions, hardest bugs"
        ),
        ModelProfile(
            id: "gpt-6.1-sol",
            displayName: "GPT-6.1-Sol",
            aliases: ["gpt-6.1-sol", "GPT-6.1 Sol"],
            hostApps: [.codex],
            tier: .workhorse,
            legacy: true,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "low",
            contextWindow: 500_000,
            relativeUsageCost: 1.0,
            referencePricing: "$2.00/M input, $10.00/M output (superseded by GPT-6.2-Sol)",
            benchmarks: ["DeepSWE v1.1": "Strong previous-gen workhorse"],
            strengths: ["Solid coding capability"],
            weaknesses: ["Superseded by GPT-6.2-Sol at the same pricing"],
            bestFor: "Previous-generation workhorse (prefer GPT-6.2-Sol)"
        ),
        ModelProfile(
            id: "gpt-6-astra",
            displayName: "GPT-6-Astra",
            aliases: ["gpt-6-astra", "GPT-6 Astra"],
            hostApps: [.codex],
            tier: .flagship,
            legacy: true,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "low",
            contextWindow: 272_000,
            relativeUsageCost: 5.0,
            referencePricing: "$10.00/M input, $50.00/M output (superseded by GPT-6.2-Astra)",
            benchmarks: ["FrontierCode": "Previous-gen flagship"],
            strengths: ["Deep reasoning"],
            weaknesses: ["More expensive and weaker than GPT-6.2-Astra"],
            bestFor: "Legacy flagship (prefer GPT-6.2-Astra or GPT-6.2-Sol)"
        ),
        ModelProfile(
            id: "gpt-6-sol",
            displayName: "GPT-6-Sol",
            aliases: ["gpt-6-sol", "GPT-6 Sol"],
            hostApps: [.codex],
            tier: .workhorse,
            legacy: true,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "medium",
            contextWindow: 272_000,
            relativeUsageCost: 1.0,
            referencePricing: "Legacy workhorse (superseded by GPT-6.2-Sol)",
            benchmarks: [:],
            strengths: ["Reliable legacy coding"],
            weaknesses: ["Superseded by GPT-6.2-Sol"],
            bestFor: "Legacy fallback only"
        ),
        ModelProfile(
            id: "gpt-5.6-sol",
            displayName: "GPT-5.6-Sol",
            aliases: ["gpt-5.6-sol", "GPT-5.6 Sol"],
            hostApps: [.codex],
            tier: .workhorse,
            legacy: true,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "low",
            contextWindow: 272_000,
            relativeUsageCost: 0.9,
            referencePricing: "Legacy workhorse",
            benchmarks: [:],
            strengths: ["Legacy compatibility"],
            weaknesses: ["Significantly older generation"],
            bestFor: "Legacy compatibility only"
        ),
        ModelProfile(
            id: "gpt-5.6-terra",
            displayName: "GPT-5.6-Terra",
            aliases: ["gpt-5.6-terra", "GPT-5.6 Terra"],
            hostApps: [.codex],
            tier: .efficient,
            legacy: true,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "medium",
            contextWindow: 272_000,
            relativeUsageCost: 0.5,
            referencePricing: "Legacy balanced model",
            benchmarks: [:],
            strengths: ["Legacy balanced coding"],
            weaknesses: ["Superseded by GPT-6.1 Terra"],
            bestFor: "Legacy compatibility only"
        ),
        ModelProfile(
            id: "gpt-5.6-luna",
            displayName: "GPT-5.6-Luna",
            aliases: ["gpt-5.6-luna", "GPT-5.6 Luna"],
            hostApps: [.codex],
            tier: .budget,
            legacy: true,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
            defaultEffort: "medium",
            contextWindow: 272_000,
            relativeUsageCost: 0.05,
            referencePricing: "Legacy fast model",
            benchmarks: [:],
            strengths: ["Cheap and fast"],
            weaknesses: ["Superseded by GPT-6-Luna"],
            bestFor: "Legacy compatibility only"
        ),

        // MARK: - Anthropic Claude Models (Claude Desktop + bridged Codex)
        ModelProfile(
            id: "claude-haiku-5-5",
            displayName: "Haiku 5.5",
            aliases: ["claude-haiku-5-5", "Claude Haiku 5.5", "Haiku 5.5", "haiku"],
            hostApps: [.claudeDesktop, .codex],
            tier: .budget,
            legacy: false,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
            defaultEffort: "medium",
            contextWindow: 1_000_000,
            relativeUsageCost: 0.25,
            referencePricing: "~75% cheaper than Haiku 4.5 (~0.25x Sonnet 5.5)",
            benchmarks: [
                "Terminal-Bench 4.0": "39.2% (capable of real terminal/edit loops)",
                "OSWorld 2.1": "72.4%",
                "Humanity's Last Exam": "57.4%",
                "GDPval-AA v2.1": "1620 Elo",
                "Context": "1M tokens",
            ],
            strengths: [
                "Lowest Claude subscription quota consumption and fastest responses",
                "1M context window; genuinely handles targeted terminal lookups, single-file tweaks, and clear edits",
            ],
            weaknesses: [
                "39.2% Terminal-Bench 4.0 shows noticeable gap vs Sonnet 5.5 (70.6%) on multi-step debugging and architecture",
            ],
            bestFor: "Simple edits, config updates, isolated scripts, file search/summarization, preserving tight Claude 5h limit"
        ),
        ModelProfile(
            id: "claude-sonnet-5-5",
            displayName: "Sonnet 5.5",
            aliases: ["claude-sonnet-5-5", "Claude Sonnet 5.5", "Sonnet 5.5", "sonnet"],
            hostApps: [.claudeDesktop, .codex],
            tier: .workhorse,
            legacy: false,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "medium",
            contextWindow: 1_000_000,
            relativeUsageCost: 1.0,
            referencePricing: "$2.00/M input, $10.00/M output (half the cost of Opus 5.5)",
            benchmarks: [
                "Terminal-Bench 4.0": "70.6% (edges out Opus 5.5's 66.4% on fast CLI/agentic coding execution)",
                "SWE-bench Pro": "81.3% - 87.6%",
                "OSWorld 2.1": "83.9%",
                "GDPval-AA v2.1": "1840 Elo",
                "Humanity's Last Exam": "64.5%",
                "Context": "1M tokens",
            ],
            strengths: [
                "30%+ faster than prior generation; top-tier Terminal-Bench 4.0 score at half Opus cost",
                "Ideal sweet spot for everyday feature development, bug fixing, API integration, and test suites",
            ],
            weaknesses: [
                "Opus 5.5 / Fable 5.2 remain safer for sprawling cross-system migrations and ambiguous security-critical design",
            ],
            bestFor: "Most coding tasks, multi-file feature implementation, debugging, refactoring, CI/CD fixes"
        ),
        ModelProfile(
            id: "claude-opus-5-5",
            displayName: "Opus 5.5",
            aliases: ["claude-opus-5-5", "Claude Opus 5.5", "Opus 5.5", "opus"],
            hostApps: [.claudeDesktop, .codex],
            tier: .flagship,
            legacy: false,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "medium",
            contextWindow: 1_000_000,
            relativeUsageCost: 2.0,
            referencePricing: "$4.00/M input, $20.00/M output (2.0x Sonnet 5.5)",
            benchmarks: [
                "SWE-bench Pro": "~87.4%+ (scales strongly on codebase-wide migrations)",
                "Terminal-Bench 4.0": "66.4%",
                "OSWorld 2.1": "83.9%",
                "Context": "1M tokens",
            ],
            strengths: [
                "Deepest Anthropic general-purpose judgment for sprawling refactors, complex architecture, and subtle invariants",
                "High reliability on security audits and multi-constraint planning",
            ],
            weaknesses: [
                "2x quota burn vs Sonnet 5.5; slower and unnecessary when Sonnet 5.5 already leads Terminal-Bench 4.0",
            ],
            bestFor: "Sprawling migrations, complex system architecture, security reviews, tricky multi-module bugs"
        ),
        ModelProfile(
            id: "claude-fable-5-2",
            displayName: "Fable 5.2",
            aliases: ["claude-fable-5-2", "Claude Fable 5.2", "Fable 5.2", "Fable 5.1", "fable"],
            hostApps: [.claudeDesktop, .codex],
            tier: .specializedPeak,
            legacy: false,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "high",
            contextWindow: 1_000_000,
            relativeUsageCost: 3.5,
            referencePricing: "Requires extra usage credits / highest tier",
            benchmarks: [
                "Positioning": "Specialized peak-load reasoning model for extreme technical challenges",
            ],
            strengths: [
                "Peak reasoning capacity when standard flagship models struggle with deep algorithmic or mathematical rigor",
            ],
            weaknesses: [
                "Consumes extra usage credits and high latency; strictly overkill for normal software engineering",
            ],
            bestFor: "Extreme algorithmic, formal verification, or toughest unsolved challenges only"
        ),
    ]

    public static var defaultOverrideURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Codex Model Bar", isDirectory: true)
            .appendingPathComponent("model-database.json")
    }

    /// Exports default database if missing so users can inspect or customize benchmark/usage overrides.
    public static func ensureDefaultDatabaseFile(at url: URL = defaultOverrideURL) {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(builtInProfiles) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Loads built-in profiles merged with optional user-provided overrides at `overrideURL`.
    public static func loadProfiles(overrideURL: URL? = defaultOverrideURL) -> [ModelProfile] {
        var result = builtInProfiles
        guard let overrideURL,
              let data = try? Data(contentsOf: overrideURL),
              let overrides = try? JSONDecoder().decode([ModelProfile].self, from: data) else {
            return result
        }
        for profile in overrides {
            if let idx = result.firstIndex(where: { $0.id.caseInsensitiveCompare(profile.id) == .orderedSame }) {
                result[idx] = profile
            } else {
                result.append(profile)
            }
        }
        return result
    }

    /// Returns the built-in Claude Desktop `CodexModel` catalog in picker order.
    public static func claudeDesktopCatalogModels(overrideURL: URL? = defaultOverrideURL) -> [CodexModel] {
        let profiles = loadProfiles(overrideURL: overrideURL)
            .filter { $0.hostApps.contains(.claudeDesktop) && !$0.legacy }
        let orderMap = Dictionary(uniqueKeysWithValues: claudeDesktopModelOrder.enumerated().map { ($1, $0) })
        return profiles
            .sorted { (orderMap[$0.id] ?? Int.max) < (orderMap[$1.id] ?? Int.max) }
            .map { $0.asCodexModel() }
    }

    /// Intersects/enriches the live desktop app models with benchmark, cost, and reasoning metadata
    /// so Gemini only recommends models actually selectable in the active application.
    public static func effectiveCatalog(
        for host: TargetHostApp,
        liveModels: [CodexModel],
        overrideURL: URL? = defaultOverrideURL
    ) -> [ModelProfile] {
        let allProfiles = loadProfiles(overrideURL: overrideURL)
        let selectableLive = liveModels.filter { !$0.hidden && $0.id != "codex-auto-review" }

        if selectableLive.isEmpty {
            return allProfiles.filter { $0.hostApps.contains(host) && !$0.legacy }
        }

        var merged: [ModelProfile] = []
        for live in selectableLive {
            if let matched = matchProfile(for: live, in: allProfiles) {
                var enriched = matched
                if !live.supportedEfforts.isEmpty {
                    enriched.supportedEfforts = live.supportedEfforts
                }
                if let def = live.defaultEffort, !def.isEmpty {
                    enriched.defaultEffort = def
                }
                if !enriched.aliases.contains(live.displayName) {
                    enriched.aliases.append(live.displayName)
                }
                enriched.id = live.id
                enriched.displayName = live.displayName
                merged.append(enriched)
            } else {
                merged.append(ModelProfile(
                    id: live.id,
                    displayName: live.displayName,
                    aliases: [live.id, live.displayName],
                    hostApps: [host],
                    tier: .workhorse,
                    legacy: live.hidden,
                    supportedEfforts: live.supportedEfforts.isEmpty ? ["low", "medium", "high"] : live.supportedEfforts,
                    defaultEffort: live.defaultEffort ?? live.supportedEfforts.first ?? "medium",
                    contextWindow: 200_000,
                    relativeUsageCost: 1.0,
                    referencePricing: "Observed in live desktop catalog",
                    benchmarks: [:],
                    strengths: live.description.isEmpty ? [] : [live.description],
                    weaknesses: [],
                    bestFor: live.description.isEmpty ? "General coding tasks" : live.description
                ))
            }
        }
        return merged
    }

    public static func matchProfile(for model: CodexModel, in profiles: [ModelProfile]) -> ModelProfile? {
        let targetID = CurrentModelMatcher.normalize(model.id)
        let targetName = CurrentModelMatcher.normalize(model.displayName)
        return profiles.first { profile in
            if CurrentModelMatcher.normalize(profile.id) == targetID { return true }
            if CurrentModelMatcher.normalize(profile.displayName) == targetName { return true }
            return profile.aliases.contains {
                let norm = CurrentModelMatcher.normalize($0)
                return norm == targetID || norm == targetName
            }
        }
    }
}
