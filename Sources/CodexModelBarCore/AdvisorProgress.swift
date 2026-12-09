import Foundation

public enum AdvisorTask: String, Codable, Sendable {
    case recommendation, optimization
}

/// What a request reports while it runs. Models do not report percent-complete, so these real
/// events, paced by how long earlier runs took, are what the loading bar is built from.
public enum AdvisorProgressEvent: Equatable, Sendable {
    /// The transport started; `launchingBackend` when it first has to start a local process.
    case connecting(launchingBackend: Bool)
    /// The prompt reached the model.
    case sent
    /// The model streamed one reasoning step.
    case thought
    /// The model streamed answer text: total characters so far.
    case answer(characters: Int)
}

public enum AdvisorStage: Int, Comparable, Sendable {
    case readingPrompt, connecting, startingUp, waiting, thinking, writing, done

    public static func < (lhs: AdvisorStage, rhs: AdvisorStage) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// How long each part of a request is expected to take.
public struct AdvisorProgressPlan: Equatable, Sendable {
    /// Click until the prompt reaches the model.
    public var setupSeconds: Double
    /// The same when a local backend process has to start first.
    public var coldSetupSeconds: Double
    /// Prompt sent until the first answer text (the whole model time when the answer is not streamed).
    public var thinkSeconds: Double
    public var answerCharacters: Int
    /// First answer text until done; 0 when the answer arrives in one piece.
    public var answerSeconds: Double

    public init(setupSeconds: Double, coldSetupSeconds: Double, thinkSeconds: Double, answerCharacters: Int, answerSeconds: Double) {
        self.setupSeconds = setupSeconds
        self.coldSetupSeconds = coldSetupSeconds
        self.thinkSeconds = thinkSeconds
        self.answerCharacters = answerCharacters
        self.answerSeconds = answerSeconds
    }
}

/// What one finished request measured: timings and character counts, never text.
public struct AdvisorRunSample: Codable, Equatable, Sendable {
    public var setupSeconds: Double
    public var launchedBackend: Bool
    public var thinkSeconds: Double
    public var answerSeconds: Double
    public var answerCharacters: Int
    public var promptCharacters: Int

    public init(setupSeconds: Double, launchedBackend: Bool, thinkSeconds: Double, answerSeconds: Double, answerCharacters: Int, promptCharacters: Int) {
        self.setupSeconds = setupSeconds
        self.launchedBackend = launchedBackend
        self.thinkSeconds = thinkSeconds
        self.answerSeconds = answerSeconds
        self.answerCharacters = answerCharacters
        self.promptCharacters = promptCharacters
    }
}

/// Starting values for a setting that has not been measured yet.
public struct AdvisorProgressPriors: Equatable, Sendable {
    public var setupSeconds: Double
    public var coldSetupSeconds: Double
    public var thinkSeconds: Double
    public var answerBaseCharacters: Int
    public var answerCharactersPerPromptCharacter: Double
    /// nil when the transport delivers the answer in one piece.
    public var answerCharactersPerSecond: Double?

    public init(setupSeconds: Double, coldSetupSeconds: Double, thinkSeconds: Double, answerBaseCharacters: Int, answerCharactersPerPromptCharacter: Double, answerCharactersPerSecond: Double?) {
        self.setupSeconds = setupSeconds
        self.coldSetupSeconds = coldSetupSeconds
        self.thinkSeconds = thinkSeconds
        self.answerBaseCharacters = answerBaseCharacters
        self.answerCharactersPerPromptCharacter = answerCharactersPerPromptCharacter
        self.answerCharactersPerSecond = answerCharactersPerSecond
    }

    /// Rounded from Gemini 4 Hydrogen runs through Antigravity CLI; one real run replaces them.
    public static func typical(for task: AdvisorTask, configuration: GeminiTaskConfiguration) -> AdvisorProgressPriors {
        let thinkSeconds: Double
        if configuration.isFixedReasoningModel {
            thinkSeconds = task == .recommendation ? 45 : 60
        } else {
            switch (task, configuration.reasoningLevel) {
            case (.recommendation, .low): thinkSeconds = 4
            case (.recommendation, .medium): thinkSeconds = 7
            case (.recommendation, .high): thinkSeconds = 11
            case (.recommendation, .xhigh): thinkSeconds = 16
            case (.optimization, .low): thinkSeconds = 6
            case (.optimization, .medium): thinkSeconds = 10
            case (.optimization, .high): thinkSeconds = 15
            case (.optimization, .xhigh): thinkSeconds = 22
            }
        }
        let streams = configuration.provider == .gemini
            && (configuration.transport == .agyACP || configuration.transport == .auto)
        return AdvisorProgressPriors(
            setupSeconds: 1,
            coldSetupSeconds: 4,
            thinkSeconds: thinkSeconds,
            answerBaseCharacters: task == .recommendation ? 1000 : 1400,
            answerCharactersPerPromptCharacter: task == .recommendation ? 0 : 1,
            answerCharactersPerSecond: streams ? 900 : nil
        )
    }
}

/// Recent measured runs per setting, so each loading bar is paced on how long this Mac actually takes.
public struct AdvisorProgressHistory: Codable, Equatable, Sendable {
    public static let samplesPerKey = 12
    public static let maxKeys = 40

    private var runs: [String: [AdvisorRunSample]] = [:]
    /// Least recently recorded first.
    private var recentKeys: [String] = []

    public init() {}

    public static func key(for task: AdvisorTask, configuration: GeminiTaskConfiguration) -> String {
        [
            task.rawValue,
            configuration.provider.rawValue,
            configuration.transport.rawValue,
            configuration.resolvedModelID,
            configuration.reasoningLevel.rawValue,
        ].joined(separator: "|")
    }

    public func samples(for key: String) -> [AdvisorRunSample] {
        runs[key] ?? []
    }

    public mutating func record(_ sample: AdvisorRunSample, for key: String) {
        var kept = runs[key, default: []] + [sample]
        kept.removeFirst(max(0, kept.count - Self.samplesPerKey))
        runs[key] = kept
        recentKeys.removeAll { $0 == key }
        recentKeys.append(key)
        while recentKeys.count > Self.maxKeys {
            runs[recentKeys.removeFirst()] = nil
        }
    }

    public func plan(for key: String, promptCharacters: Int, priors: AdvisorProgressPriors) -> AdvisorProgressPlan {
        let measured = samples(for: key)
        let warmSetup = Self.median(measured.filter { !$0.launchedBackend }.map(\.setupSeconds)) ?? priors.setupSeconds
        let coldSetup = Self.median(measured.filter(\.launchedBackend).map(\.setupSeconds)) ?? priors.coldSetupSeconds
        // Lean toward the slower runs: finishing early jumps the bar ahead, which reads better than a stall.
        let thinkSeconds = Self.percentile(measured.map(\.thinkSeconds), 0.7) ?? priors.thinkSeconds

        let perPrompt = priors.answerCharactersPerPromptCharacter
        let streamed = measured.filter { $0.answerCharacters > 0 }
        let baseCharacters = Self.median(streamed.map { Double($0.answerCharacters) - perPrompt * Double($0.promptCharacters) })
            ?? Double(priors.answerBaseCharacters)
        let answerCharacters = Int((max(50, baseCharacters) + perPrompt * Double(promptCharacters)).rounded())

        let charactersPerSecond = measured.isEmpty
            ? priors.answerCharactersPerSecond
            : Self.median(streamed.filter { $0.answerSeconds > 0.05 }.map { Double($0.answerCharacters) / $0.answerSeconds })

        return AdvisorProgressPlan(
            setupSeconds: warmSetup,
            coldSetupSeconds: max(coldSetup, warmSetup),
            thinkSeconds: thinkSeconds,
            answerCharacters: answerCharacters,
            answerSeconds: charactersPerSecond.map { Double(answerCharacters) / $0 } ?? 0
        )
    }

    static func median(_ values: [Double]) -> Double? {
        percentile(values, 0.5)
    }

    static func percentile(_ values: [Double], _ share: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let position = share * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(lower + 1, sorted.count - 1)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
    }
}

/// The loading bar's state for one request. The bar is split into setup, model time and answer in
/// proportion to the plan, so a run that matches its measurements fills at an even pace. Real events
/// move it to their part at once; within a part it follows elapsed time or, for the answer, received
/// characters. It never moves backwards and only reaches the end through `complete(at:)`.
public struct AdvisorProgress: Equatable, Sendable {
    static let minimumVisibleFraction = 0.02
    static let maximumRunningFraction = 0.995

    public private(set) var stage = AdvisorStage.readingPrompt
    public private(set) var fraction = AdvisorProgress.minimumVisibleFraction
    public private(set) var plan: AdvisorProgressPlan
    public private(set) var thoughtSteps = 0
    public private(set) var answerCharacters = 0
    public private(set) var launchedBackend = false

    private let startedAt: TimeInterval
    private var updatedAt: TimeInterval
    private var sentAt: TimeInterval?
    private var firstAnswerAt: TimeInterval?
    private var completedAt: TimeInterval?

    public init(plan: AdvisorProgressPlan, startedAt: TimeInterval) {
        self.plan = plan
        self.startedAt = startedAt
        self.updatedAt = startedAt
    }

    public var percent: Int {
        stage == .done ? 100 : min(99, Int(fraction * 100))
    }

    public var stageText: String {
        switch stage {
        case .readingPrompt: return "Reading your prompt…"
        case .connecting: return "Connecting…"
        case .startingUp: return "Starting up…"
        case .waiting: return "Waiting for the model…"
        case .thinking: return "Thinking · \(thoughtSteps) step\(thoughtSteps == 1 ? "" : "s")"
        case .writing: return "Writing answer · \(answerCharacters) chars"
        case .done: return "Done"
        }
    }

    /// Seconds since the request started; frozen once it completes.
    public func elapsedSeconds(at now: TimeInterval) -> Double {
        max(0, (completedAt ?? now) - startedAt)
    }

    /// Right-hand caption: percent and the estimated time left (`64% · ~5s left`); the total time once done.
    public func detailText(at now: TimeInterval) -> String {
        guard let remaining = remainingSeconds(at: now) else {
            return "\(percent)% · done in \(Int(elapsedSeconds(at: now)))s"
        }
        return "\(percent)% · \(Self.remainingText(remaining))"
    }

    /// Estimated seconds until the answer is in; nil once done. Built from the same plan as the bar: the
    /// rest of the current part, then every part after it. A part that runs past its plan is estimated
    /// to need a little more than a second, growing slowly with the overrun, so the countdown never
    /// reaches zero before the request really ends.
    public func remainingSeconds(at now: TimeInterval) -> Double? {
        guard stage != .done else { return nil }
        let parts = partDurations
        switch stage {
        case .readingPrompt, .connecting, .startingUp:
            return Self.partRemaining(planned: parts.setup, elapsed: now - startedAt) + parts.think + parts.answer
        case .waiting, .thinking:
            return Self.partRemaining(planned: parts.think, elapsed: now - (sentAt ?? now)) + parts.answer
        case .writing:
            let share = Double(answerCharacters) / Double(max(1, plan.answerCharacters))
            if share < 1 {
                return max(Self.minimumRemainingSeconds, parts.answer * (1 - share))
            }
            return Self.partRemaining(planned: parts.answer, elapsed: now - (firstAnswerAt ?? now), overrunOnly: true)
        case .done:
            return nil
        }
    }

    static let minimumRemainingSeconds = 1.0

    static func partRemaining(planned: Double, elapsed: Double, overrunOnly: Bool = false) -> Double {
        let elapsed = max(0, elapsed)
        if !overrunOnly, elapsed < planned {
            return max(minimumRemainingSeconds, planned - elapsed)
        }
        return minimumRemainingSeconds + 0.25 * max(0, elapsed - planned)
    }

    /// `~5s left`, `~1m 05s left`.
    public static func remainingText(_ seconds: Double) -> String {
        let whole = max(1, Int(seconds.rounded(.up)))
        if whole < 60 { return "~\(whole)s left" }
        return String(format: "~%dm %02ds left", whole / 60, whole % 60)
    }

    private var partDurations: (setup: Double, think: Double, answer: Double) {
        let setup = max(0.05, launchedBackend ? max(plan.coldSetupSeconds, plan.setupSeconds) : plan.setupSeconds)
        let think = max(0.05, plan.thinkSeconds)
        // Keep a sliver for the answer even when it is expected in one piece.
        let answer = max(plan.answerSeconds, 0.03 * (setup + think))
        return (setup, think, answer)
    }

    public mutating func replan(_ plan: AdvisorProgressPlan) {
        self.plan = plan
        advance(to: updatedAt)
    }

    public mutating func advance(to now: TimeInterval) {
        guard stage != .done else { return }
        updatedAt = max(updatedAt, now)
        fraction = max(fraction, min(Self.maximumRunningFraction, estimatedFraction(at: updatedAt)))
    }

    public mutating func apply(_ event: AdvisorProgressEvent, at now: TimeInterval) {
        guard stage != .done else { return }
        switch event {
        case .connecting(let launchingBackend):
            // Ignored once the prompt is out: the Auto transport reconnects when it falls back.
            if stage < .waiting {
                launchedBackend = launchedBackend || launchingBackend
                stage = max(stage, launchedBackend ? .startingUp : .connecting)
            }
        case .sent:
            sentAt = sentAt ?? now
            stage = max(stage, .waiting)
        case .thought:
            sentAt = sentAt ?? now
            if stage <= .thinking {
                thoughtSteps += 1
                stage = .thinking
            }
        case .answer(let characters):
            sentAt = sentAt ?? now
            firstAnswerAt = firstAnswerAt ?? now
            answerCharacters = max(answerCharacters, characters)
            stage = .writing
        }
        advance(to: now)
    }

    public mutating func complete(at now: TimeInterval) {
        guard stage != .done else { return }
        completedAt = now
        stage = .done
        fraction = 1
    }

    public func sample(promptCharacters: Int) -> AdvisorRunSample? {
        guard let completedAt else { return nil }
        let sent = sentAt ?? completedAt
        let firstAnswer = firstAnswerAt ?? completedAt
        return AdvisorRunSample(
            setupSeconds: sent - startedAt,
            launchedBackend: launchedBackend,
            thinkSeconds: firstAnswer - sent,
            answerSeconds: completedAt - firstAnswer,
            answerCharacters: answerCharacters,
            promptCharacters: promptCharacters
        )
    }

    private func estimatedFraction(at now: TimeInterval) -> Double {
        let (setup, think, answer) = partDurations
        let total = setup + think + answer
        let setupEnd = setup / total
        let thinkEnd = (setup + think) / total

        switch stage {
        case .readingPrompt, .connecting, .startingUp:
            return setupEnd * Self.eased((now - startedAt) / setup)
        case .waiting, .thinking:
            return setupEnd + (thinkEnd - setupEnd) * Self.eased((now - (sentAt ?? now)) / think)
        case .writing:
            return thinkEnd + (1 - thinkEnd) * Self.eased(Double(answerCharacters) / Double(max(1, plan.answerCharacters)))
        case .done:
            return 1
        }
    }

    /// Linear up to 85 % of a part, then slowing smoothly so an overrun keeps moving without ever finishing the part.
    static func eased(_ share: Double) -> Double {
        let linearUntil = 0.85
        guard share > linearUntil else { return max(0, share) }
        let over = share - linearUntil
        let room = 1 - linearUntil
        return linearUntil + room * over / (over + room)
    }
}
