import XCTest
@testable import CodexModelBarCore

final class AdvisorProgressTests: XCTestCase {
    /// A request measured at 1 s setup (5 s when the backend has to start), 8 s model time,
    /// and a 900-character answer streamed in 1 s: 10 s in total.
    private let plan = AdvisorProgressPlan(
        setupSeconds: 1,
        coldSetupSeconds: 5,
        thinkSeconds: 8,
        answerCharacters: 900,
        answerSeconds: 1
    )

    func testStartsReadingThePromptWithASmallVisibleFill() {
        let progress = AdvisorProgress(plan: plan, startedAt: 100)

        XCTAssertEqual(progress.stage, .readingPrompt)
        XCTAssertGreaterThan(progress.fraction, 0)
        XCTAssertLessThan(progress.fraction, 0.05)
    }

    func testARunThatMatchesItsMeasuredPlanFillsInStepWithElapsedTime() {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)
        var previous = progress.fraction

        for tick in 1...100 {
            let now = Double(tick) / 10
            switch tick {
            case 2: progress.apply(.connecting(launchingBackend: false), at: now)
            case 10: progress.apply(.sent, at: now)
            case 30, 50, 70: progress.apply(.thought, at: now)
            case 91...100: progress.apply(.answer(characters: 90 * (tick - 90)), at: now)
            default: progress.advance(to: now)
            }
            if tick == 100 { progress.complete(at: now) }

            XCTAssertEqual(progress.fraction, now / 10, accuracy: 0.08, "at \(now) s")
            XCTAssertGreaterThanOrEqual(progress.fraction, previous, "at \(now) s")
            previous = progress.fraction
        }
        XCTAssertEqual(progress.fraction, 1)
    }

    func testASlowerRunKeepsMovingButLeavesTheAnswersShareForTheAnswer() {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)
        progress.apply(.sent, at: 1)

        progress.advance(to: 20)
        let after20Seconds = progress.fraction
        progress.advance(to: 30)

        XCTAssertGreaterThan(progress.fraction, after20Seconds)
        XCTAssertLessThan(progress.fraction, 0.9)
    }

    func testAFasterRunJumpsAheadAtEachRealEvent() {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)

        progress.apply(.sent, at: 0.3)
        XCTAssertGreaterThanOrEqual(progress.fraction, 0.1, "setup finished early")

        progress.apply(.answer(characters: 10), at: 3)
        XCTAssertGreaterThanOrEqual(progress.fraction, 0.9, "the model answered early")
    }

    func testAnswerProgressFollowsReceivedCharacters() {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)
        progress.apply(.sent, at: 1)

        progress.apply(.answer(characters: 450), at: 9)
        XCTAssertEqual(progress.fraction, 0.95, accuracy: 0.001)
        progress.apply(.answer(characters: 675), at: 9.2)
        XCTAssertEqual(progress.fraction, 0.975, accuracy: 0.001)

        progress.apply(.answer(characters: 5000), at: 9.5)
        XCTAssertLessThan(progress.fraction, 1, "a longer answer than measured slows down instead of finishing")
        XCTAssertEqual(progress.percent, 99)
    }

    func testStartingTheBackendSwitchesToTheMeasuredColdStartTime() {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)

        progress.apply(.connecting(launchingBackend: true), at: 0.1)
        progress.advance(to: 2.5)

        // Cold: 5 s setup of 5 + 8 + 1 = 14 s, half of it done.
        XCTAssertEqual(progress.stage, .startingUp)
        XCTAssertEqual(progress.fraction, 5.0 / 14 * 0.5, accuracy: 0.001)
    }

    func testTheFillNeverMovesBackwards() {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)
        progress.apply(.sent, at: 0.5)
        progress.apply(.thought, at: 4)
        let fill = progress.fraction

        // The Auto transport starts another backend after a failure, and the plan gets slower.
        progress.apply(.connecting(launchingBackend: true), at: 4)
        progress.replan(AdvisorProgressPlan(
            setupSeconds: 1, coldSetupSeconds: 5, thinkSeconds: 80, answerCharacters: 900, answerSeconds: 1
        ))
        progress.advance(to: 4.1)

        XCTAssertEqual(progress.stage, .thinking)
        XCTAssertGreaterThanOrEqual(progress.fraction, fill)
    }

    func testCompletingFillsTheBarAndIgnoresLateEvents() {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)
        progress.apply(.sent, at: 1)

        progress.complete(at: 6)
        progress.apply(.answer(characters: 99), at: 7)
        progress.advance(to: 8)

        XCTAssertEqual(progress.stage, .done)
        XCTAssertEqual(progress.fraction, 1)
        XCTAssertEqual(progress.stageText, "Done")
        XCTAssertEqual(progress.detailText(at: 8), "100% · done in 6s")
        XCTAssertNil(progress.remainingSeconds(at: 8))
    }

    func testCaptionShowsTheStageLiveCountsPercentAndTimeLeft() {
        var progress = AdvisorProgress(plan: plan, startedAt: 100)
        XCTAssertEqual(progress.stageText, "Reading your prompt…")

        progress.apply(.connecting(launchingBackend: false), at: 100.1)
        XCTAssertEqual(progress.stageText, "Connecting…")
        progress.apply(.connecting(launchingBackend: true), at: 100.2)
        XCTAssertEqual(progress.stageText, "Starting up…")
        progress.apply(.sent, at: 101)
        XCTAssertEqual(progress.stageText, "Waiting for the model…")
        progress.apply(.thought, at: 103)
        XCTAssertEqual(progress.stageText, "Thinking · 1 step")
        progress.apply(.thought, at: 105)
        XCTAssertEqual(progress.stageText, "Thinking · 2 steps")

        // Cold plan: 5 s setup, then 4.4 of 8 s thinking done: (5 + 4.4) / 14 = 64 %, with 3.6 s of thinking and 1 s of answer left.
        XCTAssertEqual(progress.detailText(at: 105.4), "64% · ~5s left")

        progress.apply(.answer(characters: 1240), at: 109)
        XCTAssertEqual(progress.stageText, "Writing answer · 1240 chars")
    }

    func testACompletedRunReportsWhatItMeasured() {
        var progress = AdvisorProgress(plan: plan, startedAt: 10)
        progress.apply(.connecting(launchingBackend: true), at: 10.1)
        progress.apply(.sent, at: 13)
        progress.apply(.thought, at: 15)
        XCTAssertNil(progress.sample(promptCharacters: 80), "nothing to learn from an unfinished run")

        progress.apply(.answer(characters: 300), at: 21)
        progress.apply(.answer(characters: 1500), at: 22.5)
        progress.complete(at: 23)

        XCTAssertEqual(progress.sample(promptCharacters: 80), AdvisorRunSample(
            setupSeconds: 3, launchedBackend: true, thinkSeconds: 8,
            answerSeconds: 2, answerCharacters: 1500, promptCharacters: 80
        ))
    }

    func testAnAnswerThatArrivesInOnePieceCountsAsModelTime() {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)
        progress.apply(.connecting(launchingBackend: false), at: 0.1)
        progress.apply(.sent, at: 0.5)

        progress.complete(at: 6.5)

        XCTAssertEqual(progress.sample(promptCharacters: 40), AdvisorRunSample(
            setupSeconds: 0.5, launchedBackend: false, thinkSeconds: 6,
            answerSeconds: 0, answerCharacters: 0, promptCharacters: 40
        ))
    }

    // MARK: - Estimated time left

    func testTimeLeftCountsDownAlongTheMeasuredPlan() throws {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)

        // 1 s setup + 8 s model time + 1 s answer.
        XCTAssertEqual(try XCTUnwrap(progress.remainingSeconds(at: 0)), 10, accuracy: 0.001)
        XCTAssertEqual(progress.detailText(at: 0), "2% · ~10s left")

        progress.apply(.sent, at: 1)
        XCTAssertEqual(try XCTUnwrap(progress.remainingSeconds(at: 1)), 9, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(progress.remainingSeconds(at: 5)), 5, accuracy: 0.001)
    }

    func testStartingABackendExpectsTheLongerSetup() throws {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)
        progress.apply(.connecting(launchingBackend: true), at: 0.1)

        // Cold setup is 5 s: 3 s of it left at t = 2, then 8 + 1.
        XCTAssertEqual(try XCTUnwrap(progress.remainingSeconds(at: 2)), 12, accuracy: 0.001)
    }

    func testTimeLeftFollowsTheStreamedAnswer() throws {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)
        progress.apply(.sent, at: 1)
        progress.apply(.answer(characters: 300), at: 8)

        // A third of the 1 s answer is written; never below the one-second floor while running.
        XCTAssertEqual(try XCTUnwrap(progress.remainingSeconds(at: 8.2)), 1, accuracy: 0.001)

        var slowAnswer = AdvisorProgress(plan: AdvisorProgressPlan(
            setupSeconds: 1, coldSetupSeconds: 5, thinkSeconds: 8, answerCharacters: 900, answerSeconds: 20
        ), startedAt: 0)
        slowAnswer.apply(.sent, at: 1)
        slowAnswer.apply(.answer(characters: 450), at: 9)
        XCTAssertEqual(try XCTUnwrap(slowAnswer.remainingSeconds(at: 9)), 10, accuracy: 0.001)
    }

    func testAnOverrunKeepsAnEstimateAboveZeroAndGrowsSlowly() throws {
        var progress = AdvisorProgress(plan: plan, startedAt: 0)
        progress.apply(.sent, at: 1)

        // Thinking was planned for 8 s; at 21 s it is 12 s over.
        let late = try XCTUnwrap(progress.remainingSeconds(at: 21))
        XCTAssertEqual(late, 1 + 0.25 * 12 + 1, accuracy: 0.001)
        let later = try XCTUnwrap(progress.remainingSeconds(at: 41))
        XCTAssertGreaterThan(later, late)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(progress.remainingSeconds(at: 9)), 1)
    }

    func testTimeLeftIsFormattedInSecondsThenMinutes() {
        XCTAssertEqual(AdvisorProgress.remainingText(4.2), "~5s left")
        XCTAssertEqual(AdvisorProgress.remainingText(0.2), "~1s left")
        XCTAssertEqual(AdvisorProgress.remainingText(59), "~59s left")
        XCTAssertEqual(AdvisorProgress.remainingText(125), "~2m 05s left")
    }

    func testElapsedTimeStillFreezesWhenTheRunCompletes() {
        var progress = AdvisorProgress(plan: plan, startedAt: 10)
        XCTAssertEqual(progress.elapsedSeconds(at: 14.5), 4.5, accuracy: 0.001)
        progress.complete(at: 16)
        XCTAssertEqual(progress.elapsedSeconds(at: 99), 6, accuracy: 0.001)
    }
}
