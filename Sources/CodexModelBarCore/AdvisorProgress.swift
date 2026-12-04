import Foundation

/// A step of one Recommend Model / Optimize Prompt request, in the order it happens.
/// HTTP providers report `connecting` and `waiting` only; Antigravity CLI also streams `thinking` and `receiving`.
public enum AdvisorStage: Int, Comparable, Sendable {
    case readingPrompt, connecting, waiting, thinking, receiving, complete

    public static func < (lhs: AdvisorStage, rhs: AdvisorStage) -> Bool { lhs.rawValue < rhs.rawValue }

    var label: String {
        switch self {
        case .readingPrompt: return "Reading your prompt"
        case .connecting: return "Connecting"
        case .waiting: return "Waiting for the model"
        case .thinking: return "Thinking"
        case .receiving: return "Receiving answer"
        case .complete: return "Done"
        }
    }

    /// Where the bar jumps to on entering the stage, and the limit it creeps toward while the stage lasts.
    var fillRange: ClosedRange<Double> {
        switch self {
        case .readingPrompt: return 0.03...0.08
        case .connecting: return 0.08...0.18
        case .waiting: return 0.18...0.90
        case .thinking: return 0.35...0.90
        case .receiving: return 0.75...0.97
        case .complete: return 1...1
        }
    }

    /// Time constant of that creep, as a share of the request's typical duration.
    var pace: Double {
        switch self {
        case .readingPrompt: return 0.1
        case .connecting: return 0.4
        case .waiting: return 0.35
        case .thinking: return 0.45
        case .receiving: return 0.12
        case .complete: return 1
        }
    }
}

public struct AdvisorProgressEvent: Equatable, Sendable {
    public let stage: AdvisorStage
    public let receivedCharacters: Int

    public init(stage: AdvisorStage, receivedCharacters: Int = 0) {
        self.stage = stage
        self.receivedCharacters = receivedCharacters
    }
}

/// What the loading bar shows. Stages and character counts are real events; the fill between them is an
/// estimate, because no provider reports percent-complete. It only reaches 1 through `complete()`.
public struct AdvisorProgress: Equatable, Sendable {
    public private(set) var stage = AdvisorStage.readingPrompt
    public private(set) var fraction = AdvisorStage.readingPrompt.fillRange.lowerBound
    public private(set) var receivedCharacters = 0
    private let expectedSeconds: TimeInterval
    private let startedAt: TimeInterval
    private var updatedAt: TimeInterval

    public init(expectedSeconds: TimeInterval, startedAt: TimeInterval) {
        self.expectedSeconds = max(1, expectedSeconds)
        self.startedAt = startedAt
        self.updatedAt = startedAt
    }

    public mutating func advance(to now: TimeInterval) {
        let elapsed = now - updatedAt
        guard elapsed > 0 else { return }
        updatedAt = now
        creep(by: 1 - exp(-elapsed / (expectedSeconds * stage.pace)))
    }

    public mutating func apply(_ event: AdvisorProgressEvent, at now: TimeInterval) {
        advance(to: now)
        // Never step back: the Auto transport starts over at an earlier stage when it falls back.
        guard stage != .complete, event.stage >= stage else { return }
        receivedCharacters = max(receivedCharacters, event.receivedCharacters)
        if event.stage > stage {
            stage = event.stage
            fraction = max(fraction, stage.fillRange.lowerBound)
        } else if stage == .thinking || stage == .receiving {
            creep(by: 0.08) // each streamed chunk is a visible heartbeat
        }
    }

    public mutating func complete() {
        stage = .complete
        fraction = 1
    }

    public func statusText(at now: TimeInterval) -> String {
        guard stage != .complete else { return stage.label }
        var parts = [stage.label]
        if stage == .receiving, receivedCharacters > 0 { parts.append("\(receivedCharacters) chars") }
        parts.append("\(max(0, Int(now - startedAt)))s")
        return parts.joined(separator: " · ")
    }

    private mutating func creep(by share: Double) {
        let limit = stage.fillRange.upperBound
        guard fraction < limit else { return }
        fraction = min(limit, fraction + (limit - fraction) * share)
    }
}
