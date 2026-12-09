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

/// Maintained December 2026 model database covering Codex, Claude Desktop, Antigravity (IDE and app), and zCode GLM coding models.
public enum ModelKnowledgeBase {
    public static let claudeDesktopModelOrder = [
        "claude-haiku-5-5",
        "claude-sonnet-5-5",
        "claude-opus-5-5",
        "claude-fable-5-2",
    ]

    public static let antigravityModelOrder = [
        "ag-gemini-4-hydrogen",
        "ag-gemini-4-carbon",
        "ag-gemini-4-neon",
        "ag-orchestrator-neon",
        "ag-orchestrator-carbon",
        "ag-claude-sonnet-5-5",
        "ag-claude-opus-5-5",
    ]

    public static let zcodeModelOrder = [
        "zcode-glm-5-4",
        "zcode-glm-5-3",
        "zcode-glm-5-3-flash",
        "zcode-glm-5-2",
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

        // MARK: - Anthropic Claude Models (Claude Desktop ONLY — strictly isolated from Codex)
        ModelProfile(
            id: "claude-haiku-5-5",
            displayName: "Haiku 5.5",
            aliases: ["claude-haiku-5-5", "Claude Haiku 5.5", "Haiku 5.5", "haiku"],
            hostApps: [.claudeDesktop],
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
            hostApps: [.claudeDesktop],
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
            hostApps: [.claudeDesktop],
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
            hostApps: [.claudeDesktop],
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

        // Legacy Anthropic Claude models retained for session recognition (`legacy: true` keeps them off the toolbar by default).
        ModelProfile(
            id: "claude-opus-4-8",
            displayName: "Opus 4.8",
            aliases: ["claude-opus-4-8", "Claude Opus 4.8", "Opus 4.8"],
            hostApps: [.claudeDesktop],
            tier: .flagship,
            legacy: true,
            supportedEfforts: ["low", "medium", "high", "max"],
            defaultEffort: "medium",
            contextWindow: 1_000_000,
            relativeUsageCost: 2.0,
            referencePricing: "Legacy flagship (superseded by Opus 5.5)",
            benchmarks: [:],
            strengths: ["Previous-generation Anthropic flagship"],
            weaknesses: ["Superseded by Opus 5.5 and Sonnet 5.5"],
            bestFor: "Legacy session recognition only (prefer Opus 5.5 or Sonnet 5.5)"
        ),
        ModelProfile(
            id: "claude-sonnet-4-6",
            displayName: "Sonnet 4.6",
            aliases: ["claude-sonnet-4-6", "Claude Sonnet 4.6", "Sonnet 4.6"],
            hostApps: [.claudeDesktop],
            tier: .workhorse,
            legacy: true,
            supportedEfforts: ["low", "medium", "high", "max"],
            defaultEffort: "medium",
            contextWindow: 1_000_000,
            relativeUsageCost: 1.0,
            referencePricing: "Legacy workhorse (superseded by Sonnet 5.5)",
            benchmarks: [:],
            strengths: ["Previous-generation Anthropic workhorse"],
            weaknesses: ["Superseded by Sonnet 5.5"],
            bestFor: "Legacy session recognition only (prefer Sonnet 5.5)"
        ),
        ModelProfile(
            id: "claude-haiku-4-5",
            displayName: "Haiku 4.5",
            aliases: ["claude-haiku-4-5", "Claude Haiku 4.5", "Haiku 4.5"],
            hostApps: [.claudeDesktop],
            tier: .budget,
            legacy: true,
            supportedEfforts: ["low", "medium", "high"],
            defaultEffort: "medium",
            contextWindow: 200_000,
            relativeUsageCost: 0.35,
            referencePricing: "Legacy fast model (superseded by Haiku 5.5)",
            benchmarks: [:],
            strengths: ["Legacy fast Anthropic model"],
            weaknesses: ["4x pricier and smaller context than Haiku 5.5"],
            bestFor: "Legacy session recognition only (prefer Haiku 5.5)"
        ),
        ModelProfile(
            id: "claude-mythos-5-2",
            displayName: "Mythos 5.2",
            aliases: ["claude-mythos-5-2", "Claude Mythos 5.2", "Mythos 5.2"],
            hostApps: [.claudeDesktop],
            tier: .specializedPeak,
            legacy: true,
            supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"],
            defaultEffort: "high",
            contextWindow: 1_000_000,
            relativeUsageCost: 3.5,
            referencePricing: "Legacy specialized peak model (superseded by Fable 5.2)",
            benchmarks: [:],
            strengths: ["Previous-generation peak reasoning preview"],
            weaknesses: ["Superseded by Fable 5.2"],
            bestFor: "Legacy session recognition only (prefer Fable 5.2)"
        ),

        // MARK: - Antigravity IDE Models (Gemini 4 Hydrogen/Carbon/Neon, Orchestrators, Hosted Claude, GPT-OSS)
        ModelProfile(
            id: "ag-gemini-3.8-flash",
            displayName: "Flash 3.8",
            aliases: ["ag-gemini-3.8-flash", "Gemini 3.8 Flash", "gemini-3.8-flash", "Flash 3.8"],
            hostApps: [.antigravityIDE],
            tier: .budget,
            legacy: true,
            supportedEfforts: ["low", "medium", "high"],
            defaultEffort: "medium",
            contextWindow: 1_000_000,
            relativeUsageCost: 0.15,
            referencePricing: "Legacy Antigravity Flash tier (retired upstream; superseded by Gemini 4 Hydrogen)",
            benchmarks: [
                "Positioning": "Legacy low-latency Antigravity workhorse (superseded by Hydrogen)",
                "Context": "1M tokens",
            ],
            strengths: [
                "1M context window for straightforward edits, docs, scripts, and Q&A",
            ],
            weaknesses: [
                "Retired upstream in favor of Gemini 4 Hydrogen",
            ],
            bestFor: "Legacy session recognition only (prefer Gemini 4 Hydrogen)"
        ),
        ModelProfile(
            id: "ag-gemini-4-argon",
            displayName: "Argon",
            aliases: ["ag-gemini-4-argon", "Gemini 4 Argon", "gemini-4-argon", "Argon"],
            hostApps: [.antigravityIDE],
            tier: .efficient,
            legacy: true,
            supportedEfforts: ["low", "medium", "high"],
            defaultEffort: "medium",
            contextWindow: 1_000_000,
            relativeUsageCost: 0.40,
            referencePricing: "Legacy efficient Gemini 4 tier (retired upstream; superseded by Gemini 4 Hydrogen)",
            benchmarks: [
                "Positioning": "Legacy efficient Gemini 4 coding model (superseded by Hydrogen)",
                "Context": "1M tokens",
            ],
            strengths: [
                "Fast reasoning on 1-3 file UI tweaks, bug fixes, and test updates",
            ],
            weaknesses: [
                "Retired upstream in favor of Gemini 4 Hydrogen",
            ],
            bestFor: "Legacy session recognition only (prefer Gemini 4 Hydrogen)"
        ),
        ModelProfile(
            id: "ag-gemini-4-carbon",
            displayName: "Carbon",
            aliases: ["ag-gemini-4-carbon", "Gemini 4 Carbon", "gemini-4-carbon", "Carbon"],
            hostApps: [.antigravityIDE],
            tier: .workhorse,
            legacy: false,
            supportedEfforts: ["low", "medium", "high"],
            defaultEffort: "medium",
            contextWindow: 1_000_000,
            relativeUsageCost: 0.85,
            referencePricing: "0.85x baseline quota (everyday Gemini 4 workhorse)",
            benchmarks: [
                "Positioning": "Primary everyday Gemini 4 engineering model in Antigravity IDE",
                "Context": "1M tokens",
            ],
            strengths: [
                "Strong multi-file refactoring, API integration, and test engineering",
                "Consumes noticeably less quota than Neon XHigh or Opus 5.5",
            ],
            weaknesses: [
                "Escalate to Neon or Orchestrator (Neon) for deeply coupled architecture or hardest bugs",
            ],
            bestFor: "Everyday multi-file coding, debugging, refactoring, and integration work"
        ),
        ModelProfile(
            id: "ag-gemini-4-neon",
            displayName: "Neon",
            aliases: ["ag-gemini-4-neon", "Gemini 4 Neon", "gemini-4-neon", "Neon"],
            hostApps: [.antigravityIDE],
            tier: .flagship,
            legacy: false,
            supportedEfforts: ["low", "medium", "high", "xhigh"],
            defaultEffort: "high",
            contextWindow: 1_000_000,
            relativeUsageCost: 2.0,
            referencePricing: "2.0x baseline quota (Gemini 4 flagship)",
            benchmarks: [
                "Positioning": "Flagship Google deep reasoning & agentic coding model",
                "Context": "1M tokens",
            ],
            strengths: [
                "Highest reliability on complex cross-system architecture, concurrency bugs, and security reviews",
                "Supports Extra High reasoning depth for hardest problems",
            ],
            weaknesses: [
                "Higher 5-hour quota burn and latency; overkill for routine single-file edits",
            ],
            bestFor: "Complex multi-module architecture, deep debugging, high-risk refactors, security audits"
        ),
        ModelProfile(
            id: "ag-orchestrator-neon",
            displayName: "Orchestrator",
            aliases: ["ag-orchestrator-neon", "Orchestrator (Neon)", "Orchestrator Neon", "Orchestrator Gemini 4 Neon", "gemini-pro-orchestrator-neon", "Orchestrator"],
            hostApps: [.antigravityIDE],
            tier: .flagship,
            legacy: false,
            supportedEfforts: ["auto"],
            defaultEffort: "auto",
            contextWindow: 1_000_000,
            relativeUsageCost: 1.2,
            referencePricing: "1.2x baseline quota (Neon planning + efficient execution split)",
            benchmarks: [
                "Positioning": "Two-phase agent: plans architecture on Neon, delegates mechanical execution to cheaper models",
            ],
            strengths: [
                "Combines flagship Neon planning quality with lower execution burn across multi-step workflows",
            ],
            weaknesses: [
                "Fixed Auto effort; overkill for tiny 1-step edits where Flash or Argon finishes in one turn",
            ],
            bestFor: "Multi-step agentic plans spanning planning, implementation, verification, and docs"
        ),
        ModelProfile(
            id: "ag-claude-sonnet-5-5",
            displayName: "Sonnet 5.5",
            aliases: ["ag-claude-sonnet-5-5", "Claude Sonnet 5.5", "claude-sonnet-5-5", "Sonnet 5.5"],
            hostApps: [.antigravityIDE],
            tier: .workhorse,
            legacy: false,
            supportedEfforts: ["low", "medium", "high"],
            defaultEffort: "medium",
            contextWindow: 1_000_000,
            relativeUsageCost: 1.0,
            referencePricing: "1.0x baseline (uses Antigravity Claude/GPT quota bucket)",
            benchmarks: [
                "Terminal-Bench 4.0": "70.6%",
                "SWE-bench Pro": "81.3% - 87.6%",
            ],
            strengths: [
                "Uses separate Claude/GPT quota pool in Antigravity IDE (preserves Gemini quota)",
                "Fast, reliable everyday coding and multi-file edits",
            ],
            weaknesses: [
                "Claude Opus 5.5 or Gemini 4 Neon remains stronger on sprawling architectural ambiguity",
            ],
            bestFor: "Everyday coding, debugging, and clean refactoring using the Claude quota bucket"
        ),
        ModelProfile(
            id: "ag-claude-opus-5-5",
            displayName: "Opus 5.5",
            aliases: ["ag-claude-opus-5-5", "Claude Opus 5.5", "claude-opus-5-5", "Opus 5.5"],
            hostApps: [.antigravityIDE],
            tier: .flagship,
            legacy: false,
            supportedEfforts: ["low", "medium", "high"],
            defaultEffort: "medium",
            contextWindow: 1_000_000,
            relativeUsageCost: 2.0,
            referencePricing: "2.0x baseline (uses Antigravity Claude/GPT quota bucket)",
            benchmarks: [
                "SWE-bench Pro": "~87.4%+",
                "Terminal-Bench 4.0": "66.4%",
            ],
            strengths: [
                "Deepest Anthropic judgment inside Antigravity IDE without spending Gemini quota",
                "Strong on subtle invariants, complex refactors, and security reviews",
            ],
            weaknesses: [
                "2x Claude/GPT quota burn vs Sonnet 5.5",
            ],
            bestFor: "Complex architectural changes, security audits, subtle cross-module bugs"
        ),

        // Active fast Gemini 4 + Orchestrator Carbon, plus toggleable hidden Antigravity IDE models
        ModelProfile(
            id: "ag-gemini-4-hydrogen",
            displayName: "Hydrogen",
            aliases: ["ag-gemini-4-hydrogen", "Gemini 4 Hydrogen", "gemini-4-hydrogen", "Hydrogen"],
            hostApps: [.antigravityIDE],
            tier: .efficient,
            legacy: false,
            supportedEfforts: ["low", "medium", "high", "xhigh"],
            defaultEffort: "low",
            contextWindow: 1_000_000,
            relativeUsageCost: 0.35,
            referencePricing: "0.35x baseline quota (fast Gemini 4 tier, successor to Flash 3.8 & Argon)",
            benchmarks: [
                "Positioning": "Lowest-latency active Gemini 4 coding model in Antigravity IDE (supports Low–XHigh)",
                "Context": "1M tokens",
            ],
            strengths: [
                "Lowest quota impact among active Gemini 4 models with very fast turnaround",
                "1M context window handles quick edits, scripts, docs, AND fast XHigh reasoning cleanly",
            ],
            weaknesses: [
                "Trails Carbon and Neon on sprawling cross-module refactors or deep architectural ambiguity",
            ],
            bestFor: "Fast edits, single-file tweaks, scripts, quick debugging, and low-latency XHigh reasoning"
        ),
        ModelProfile(
            id: "ag-orchestrator-carbon",
            displayName: "Orchestrator Carbon",
            aliases: ["ag-orchestrator-carbon", "Orchestrator (Carbon)", "Orchestrator Carbon", "Orchestrator Gemini 4 Carbon", "gemini-pro-orchestrator"],
            hostApps: [.antigravityIDE],
            tier: .workhorse,
            legacy: false,
            supportedEfforts: ["auto"],
            defaultEffort: "auto",
            contextWindow: 1_000_000,
            relativeUsageCost: 0.75,
            referencePricing: "0.75x baseline quota",
            benchmarks: [:],
            strengths: ["Plans on Carbon and executes cleanly across multi-step tasks"],
            weaknesses: ["Lower ceiling than Orchestrator (Neon)"],
            bestFor: "Moderate multi-step tasks"
        ),
        ModelProfile(
            id: "ag-orchestrator-argon",
            displayName: "Orchestrator Argon",
            aliases: ["ag-orchestrator-argon", "Orchestrator (Argon)", "Orchestrator Argon", "Orchestrator Gemini 4 Argon", "gemini-pro-orchestrator-argon"],
            hostApps: [.antigravityIDE],
            tier: .efficient,
            legacy: true,
            supportedEfforts: ["auto"],
            defaultEffort: "auto",
            contextWindow: 1_000_000,
            relativeUsageCost: 0.45,
            referencePricing: "0.45x baseline quota",
            benchmarks: [:],
            strengths: ["Lightweight orchestrator for fast multi-step chores"],
            weaknesses: ["Lower ceiling than Carbon/Neon orchestrators"],
            bestFor: "Simple structured multi-step chores"
        ),
        ModelProfile(
            id: "ag-gpt-oss-120b",
            displayName: "GPT-OSS 120B",
            aliases: ["ag-gpt-oss-120b", "GPT-OSS 120B (Medium)", "GPT-OSS 120B", "gpt-oss-120b-medium"],
            hostApps: [.antigravityIDE],
            tier: .workhorse,
            legacy: true,
            supportedEfforts: ["medium"],
            defaultEffort: "medium",
            contextWindow: 128_000,
            relativeUsageCost: 0.8,
            referencePricing: "0.8x baseline (Claude/GPT bucket)",
            benchmarks: [:],
            strengths: ["Open-weight 120B alternative in Antigravity IDE"],
            weaknesses: ["Fixed Medium effort; trails Sonnet 5.5 and Carbon"],
            bestFor: "Alternative coding tasks when testing open-weight behavior"
        ),

        // MARK: - zCode (GLM) Models — picker entries observed in zCode 4.1.2 (`Select model` popover + `Effort` slider)
        ModelProfile(
            id: "zcode-glm-5-4",
            displayName: "GLM-5.4",
            aliases: ["zcode-glm-5-4", "GLM-5.4", "GLM 5.4", "glm-5.4"],
            hostApps: [.zcode],
            tier: .flagship,
            legacy: false,
            supportedEfforts: ["low", "high", "max"],
            defaultEffort: "high",
            contextWindow: 1_000_000,
            relativeUsageCost: 1.5,
            referencePricing: "Z.ai Coding Plan flagship quota (highest GLM burn rate)",
            benchmarks: [
                "Positioning": "Newest and strongest GLM coding model in zCode",
                "Input": "Text and vision",
            ],
            strengths: [
                "Best GLM reasoning for multi-file refactors, debugging, and architecture work",
                "Accepts image input",
            ],
            weaknesses: [
                "Highest quota burn of the GLM models; overkill for trivial edits",
            ],
            bestFor: "Hard multi-file engineering, deep debugging, design decisions"
        ),
        ModelProfile(
            id: "zcode-glm-5-3",
            displayName: "GLM-5.3",
            aliases: ["zcode-glm-5-3", "GLM-5.3", "GLM 5.3", "glm-5.3"],
            hostApps: [.zcode],
            tier: .workhorse,
            legacy: false,
            supportedEfforts: ["low", "high", "max"],
            defaultEffort: "high",
            contextWindow: 1_000_000,
            relativeUsageCost: 1.0,
            referencePricing: "Z.ai Coding Plan standard quota (baseline)",
            benchmarks: [
                "Positioning": "Everyday GLM coding workhorse",
                "Input": "Text",
            ],
            strengths: [
                "Reliable for typical feature work, bug fixes, and test writing",
                "1M token context window",
            ],
            weaknesses: [
                "Below GLM-5.4 on the hardest reasoning tasks",
            ],
            bestFor: "Typical implementation, bug fixes, tests, moderate refactors"
        ),
        ModelProfile(
            id: "zcode-glm-5-3-flash",
            displayName: "GLM-5.3-Flash",
            aliases: ["zcode-glm-5-3-flash", "GLM-5.3-Flash", "GLM 5.3 Flash", "glm-5.3-flash"],
            hostApps: [.zcode],
            tier: .budget,
            legacy: false,
            supportedEfforts: ["low", "high", "max"],
            defaultEffort: "high",
            contextWindow: 1_000_000,
            relativeUsageCost: 0.2,
            referencePricing: "Z.ai Coding Plan low quota (about a fifth of GLM-5.3)",
            benchmarks: [
                "Positioning": "Fast, cheap GLM tier",
                "Input": "Text and vision",
            ],
            strengths: [
                "Lowest quota burn and fastest responses",
                "Accepts image input",
            ],
            weaknesses: [
                "Less reliable on subtle multi-file or concurrency problems",
            ],
            bestFor: "Small localized edits, renames, scripts, boilerplate, quick questions"
        ),
        ModelProfile(
            id: "zcode-glm-5-2",
            displayName: "GLM-5.2",
            aliases: ["zcode-glm-5-2", "GLM-5.2", "GLM 5.2", "glm-5.2"],
            hostApps: [.zcode],
            tier: .workhorse,
            legacy: true,
            supportedEfforts: ["high", "max"],
            defaultEffort: "high",
            contextWindow: 1_000_000,
            relativeUsageCost: 0.9,
            referencePricing: "Previous-generation GLM (superseded by GLM-5.3)",
            benchmarks: [:],
            strengths: ["Previous-generation GLM coding model"],
            weaknesses: ["Superseded by GLM-5.3"],
            bestFor: "Legacy session recognition only (prefer GLM-5.3)"
        ),
    ]

    public struct ModelDatabaseDocument: Codable, Equatable, Sendable {
        public var schemaVersion: Int
        public var profiles: [ModelProfile]

        public init(schemaVersion: Int, profiles: [ModelProfile]) {
            self.schemaVersion = schemaVersion
            self.profiles = profiles
        }
    }

    public static let currentSchemaVersion = 5

    public static var defaultOverrideURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Codex Model Bar", isDirectory: true)
            .appendingPathComponent("model-database.json")
    }

    /// Exports or upgrades `model-database.json` to the current schema version while preserving any custom non-built-in profiles.
    public static func ensureDefaultDatabaseFile(at url: URL = defaultOverrideURL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        if fm.fileExists(atPath: url.path), let data = try? Data(contentsOf: url) {
            let decodedDoc = try? JSONDecoder().decode(ModelDatabaseDocument.self, from: data)
            if let doc = decodedDoc, doc.schemaVersion >= currentSchemaVersion {
                return
            }
            let backupName = decodedDoc.map { "model-database.v\($0.schemaVersion).bak.json" } ?? "model-database.v1.bak.json"
            let backupURL = url.deletingLastPathComponent().appendingPathComponent(backupName)
            if !fm.fileExists(atPath: backupURL.path) {
                try? data.write(to: backupURL, options: .atomic)
            }
            let legacyProfiles: [ModelProfile] = decodedDoc?.profiles
                ?? (try? JSONDecoder().decode([ModelProfile].self, from: data))
                ?? []
            let builtInIDs = Set(builtInProfiles.map { $0.id.lowercased() })
            let customExtras = legacyProfiles.filter { !builtInIDs.contains($0.id.lowercased()) }
            let upgraded = ModelDatabaseDocument(schemaVersion: currentSchemaVersion, profiles: builtInProfiles + customExtras)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let encoded = try? encoder.encode(upgraded) {
                try? encoded.write(to: url, options: .atomic)
            }
            return
        }

        let initial = ModelDatabaseDocument(schemaVersion: currentSchemaVersion, profiles: builtInProfiles)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(initial) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Loads built-in profiles merged with optional user-provided overrides at `overrideURL`.
    public static func loadProfiles(overrideURL: URL? = defaultOverrideURL) -> [ModelProfile] {
        var result = builtInProfiles
        guard let overrideURL, let data = try? Data(contentsOf: overrideURL) else {
            return result
        }
        let overrides: [ModelProfile]
        if let doc = try? JSONDecoder().decode(ModelDatabaseDocument.self, from: data) {
            overrides = doc.profiles
        } else if let rawArray = try? JSONDecoder().decode([ModelProfile].self, from: data) {
            overrides = rawArray
        } else {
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

    /// Returns strictly Anthropic Claude Desktop `CodexModel` entries in picker order (never mixing Codex/OpenAI models).
    public static func claudeDesktopCatalogModels(overrideURL: URL? = defaultOverrideURL) -> [CodexModel] {
        let profiles = loadProfiles(overrideURL: overrideURL)
            .filter { $0.hostApps.contains(.claudeDesktop) && $0.id.lowercased().hasPrefix("claude-") && !$0.legacy }
        let orderMap = Dictionary(uniqueKeysWithValues: claudeDesktopModelOrder.enumerated().map { ($1, $0) })
        return profiles
            .sorted { (orderMap[$0.id] ?? Int.max) < (orderMap[$1.id] ?? Int.max) }
            .map { $0.asCodexModel() }
    }

    /// Returns the zCode GLM `CodexModel` catalog in picker order.
    public static func zcodeCatalogModels(
        overrideURL: URL? = defaultOverrideURL,
        includeHidden: Bool = false
    ) -> [CodexModel] {
        let profiles = loadProfiles(overrideURL: overrideURL)
            .filter { $0.hostApps.contains(.zcode) && (includeHidden || !$0.legacy) }
        let orderMap = Dictionary(uniqueKeysWithValues: zcodeModelOrder.enumerated().map { ($1, $0) })
        return profiles
            .sorted { (orderMap[$0.id] ?? Int.max) < (orderMap[$1.id] ?? Int.max) }
            .map { $0.asCodexModel() }
    }

    /// Returns the built-in Antigravity `CodexModel` catalog (shared by Antigravity IDE and Antigravity) in picker order.
    public static func antigravityCatalogModels(
        overrideURL: URL? = defaultOverrideURL,
        includeHidden: Bool = false
    ) -> [CodexModel] {
        let profiles = loadProfiles(overrideURL: overrideURL)
            .filter { $0.hostApps.contains(.antigravityIDE) && (includeHidden || !$0.legacy) }
        let orderMap = Dictionary(uniqueKeysWithValues: antigravityModelOrder.enumerated().map { ($1, $0) })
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
        let hostProfiles = allProfiles.filter { $0.hostApps.contains(host.catalogHost) }
        let selectableLive = liveModels.filter { !$0.hidden && $0.id != "codex-auto-review" }

        if selectableLive.isEmpty {
            return hostProfiles.filter { !$0.legacy }
        }

        var merged: [ModelProfile] = []
        for live in selectableLive {
            if let matched = matchProfile(for: live, in: hostProfiles) ?? matchProfile(for: live, in: allProfiles) {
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
