import XCTest
@testable import CodexModelBarCore

final class AdvisorProgressHistoryTests: XCTestCase {
    private let priors = AdvisorProgressPriors(
        setupSeconds: 1,
        coldSetupSeconds: 4,
        thinkSeconds: 20,
        answerBaseCharacters: 1400,
        answerCharactersPerPromptCharacter: 1,
        answerCharactersPerSecond: 900
    )

    private func sample(
        setup: Double = 0.5,
        cold: Bool = false,
        think: Double = 10,
        answerSeconds: Double = 2,
        chars: Int = 1600,
        prompt: Int = 200
    ) -> AdvisorRunSample {
        AdvisorRunSample(
            setupSeconds: setup, launchedBackend: cold, thinkSeconds: think,
            answerSeconds: answerSeconds, answerCharacters: chars, promptCharacters: prompt
        )
    }

    func testWithoutMeasurementsThePlanUsesTheTypicalValues() {
        let plan = AdvisorProgressHistory().plan(for: "k", promptCharacters: 100, priors: priors)

        XCTAssertEqual(plan, AdvisorProgressPlan(
            setupSeconds: 1, coldSetupSeconds: 4, thinkSeconds: 20,
            answerCharacters: 1500, answerSeconds: 1500.0 / 900
        ))
    }

    func testOneMeasuredRunReplacesTheTypicalValues() {
        var history = AdvisorProgressHistory()
        history.record(sample(setup: 0.4, think: 12, answerSeconds: 2, chars: 1600, prompt: 200), for: "k")

        let plan = history.plan(for: "k", promptCharacters: 200, priors: priors)

        XCTAssertEqual(plan.setupSeconds, 0.4)
        XCTAssertEqual(plan.thinkSeconds, 12)
        XCTAssertEqual(plan.answerCharacters, 1600)
        XCTAssertEqual(plan.answerSeconds, 2, accuracy: 0.001)
        XCTAssertEqual(plan.coldSetupSeconds, 4, "no cold start measured yet")
    }

    func testColdAndWarmStartsAreMeasuredSeparately() {
        var history = AdvisorProgressHistory()
        history.record(sample(setup: 0.3), for: "k")
        history.record(sample(setup: 6, cold: true), for: "k")
        history.record(sample(setup: 0.5), for: "k")

        let plan = history.plan(for: "k", promptCharacters: 200, priors: priors)

        XCTAssertEqual(plan.setupSeconds, 0.4, accuracy: 0.001)
        XCTAssertEqual(plan.coldSetupSeconds, 6)
    }

    func testThinkingTimeLeansTowardTheSlowerRuns() {
        // The 70th percentile: most runs then finish early and jump ahead instead of stalling.
        var history = AdvisorProgressHistory()
        for think in [10.0, 30.0, 20.0] {
            history.record(sample(think: think), for: "k")
        }

        XCTAssertEqual(history.plan(for: "k", promptCharacters: 200, priors: priors).thinkSeconds, 24, accuracy: 0.001)
    }

    func testExpectedAnswerGrowsWithThePromptWhenTheTaskRewritesIt() {
        var history = AdvisorProgressHistory()
        history.record(sample(answerSeconds: 2, chars: 1600, prompt: 200), for: "k")

        let plan = history.plan(for: "k", promptCharacters: 2000, priors: priors)

        XCTAssertEqual(plan.answerCharacters, 3400)
        XCTAssertEqual(plan.answerSeconds, 3400.0 / 800, accuracy: 0.001, "measured 800 chars/s")
    }

    func testAnswersThatArriveInOnePieceGetNoAnswerTime() {
        var history = AdvisorProgressHistory()
        history.record(sample(think: 6, answerSeconds: 0, chars: 0), for: "k")

        XCTAssertEqual(history.plan(for: "k", promptCharacters: 200, priors: priors).answerSeconds, 0)
    }

    func testOnlyTheMostRecentRunsAndSettingsAreKept() {
        var history = AdvisorProgressHistory()
        for think in 1...20 {
            history.record(sample(think: Double(think)), for: "k")
        }
        XCTAssertEqual(history.samples(for: "k").map(\.thinkSeconds), (9...20).map(Double.init))

        for index in 0..<AdvisorProgressHistory.maxKeys {
            history.record(sample(), for: "other-\(index)")
        }
        XCTAssertTrue(history.samples(for: "k").isEmpty, "the least recently used setting is dropped")
        XCTAssertEqual(history.samples(for: "other-0").count, 1)
    }

    func testHistorySurvivesEncoding() throws {
        var history = AdvisorProgressHistory()
        history.record(sample(think: 7), for: "a")
        history.record(sample(cold: true, think: 9), for: "b")

        let decoded = try JSONDecoder().decode(AdvisorProgressHistory.self, from: JSONEncoder().encode(history))

        XCTAssertEqual(decoded, history)
    }

    func testKeysSeparateTasksModelsAndReasoningLevels() {
        let optimization = GeminiTaskConfiguration.defaultOptimization
        var lowEffort = optimization
        lowEffort.reasoningLevel = .low
        let key = AdvisorProgressHistory.key(for:configuration:)

        XCTAssertNotEqual(key(.optimization, optimization), key(.recommendation, optimization))
        XCTAssertNotEqual(key(.optimization, optimization), key(.optimization, lowEffort))
        XCTAssertEqual(key(.optimization, optimization), key(.optimization, .defaultOptimization))
    }

    func testTypicalValuesFollowTheTaskReasoningLevelAndTransport() {
        let optimize = AdvisorProgressPriors.typical(for: .optimization, configuration: .defaultOptimization)
        let recommend = AdvisorProgressPriors.typical(for: .recommendation, configuration: .defaultEvaluation)
        var http = GeminiTaskConfiguration.defaultEvaluation
        http.provider = .openai
        http.transport = .openAICompatible

        XCTAssertEqual(optimize.answerCharactersPerPromptCharacter, 1, "the optimizer rewrites the whole prompt")
        XCTAssertEqual(recommend.answerCharactersPerPromptCharacter, 0)
        XCTAssertLessThan(recommend.thinkSeconds, optimize.thinkSeconds)
        XCTAssertNotNil(optimize.answerCharactersPerSecond, "Antigravity CLI streams its answer")
        XCTAssertNil(AdvisorProgressPriors.typical(for: .recommendation, configuration: http).answerCharactersPerSecond)
    }
}
