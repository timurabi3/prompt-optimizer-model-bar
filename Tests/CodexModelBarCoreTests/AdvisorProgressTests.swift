import XCTest
@testable import CodexModelBarCore

final class AdvisorProgressTests: XCTestCase {
    private func event(_ stage: AdvisorStage, chars: Int = 0) -> AdvisorProgressEvent {
        AdvisorProgressEvent(stage: stage, receivedCharacters: chars)
    }

    func testStartsAtReadingPromptWithASmallVisibleFill() {
        let progress = AdvisorProgress(expectedSeconds: 10, startedAt: 100)

        XCTAssertEqual(progress.stage, .readingPrompt)
        XCTAssertGreaterThan(progress.fraction, 0)
        XCTAssertLessThan(progress.fraction, 0.1)
    }

    func testFillGrowsWithTimeButNeverFillsTheBarWhileWaiting() {
        var progress = AdvisorProgress(expectedSeconds: 10, startedAt: 0)
        progress.apply(event(.waiting), at: 0)
        let atEntry = progress.fraction

        progress.advance(to: 3)
        let afterThreeSeconds = progress.fraction
        progress.advance(to: 10_000)

        XCTAssertGreaterThan(afterThreeSeconds, atEntry)
        XCTAssertGreaterThan(progress.fraction, 0.85)
        XCTAssertLessThanOrEqual(progress.fraction, 0.9)
    }

    func testReachingALaterStageRaisesTheFillAtOnce() {
        var progress = AdvisorProgress(expectedSeconds: 25, startedAt: 0)

        progress.apply(event(.receiving, chars: 12), at: 0.1)

        XCTAssertEqual(progress.stage, .receiving)
        XCTAssertGreaterThanOrEqual(progress.fraction, 0.75)
        XCTAssertLessThan(progress.fraction, 1)
    }

    func testEventsFromAnEarlierStageAreIgnored() {
        var progress = AdvisorProgress(expectedSeconds: 10, startedAt: 0)
        progress.apply(event(.thinking), at: 2)
        let fill = progress.fraction

        // The Auto transport reports "connecting" again when it falls back to another backend.
        progress.apply(event(.connecting), at: 2)

        XCTAssertEqual(progress.stage, .thinking)
        XCTAssertEqual(progress.fraction, fill)
    }

    func testEveryStreamedChunkVisiblyAdvancesTheFill() {
        var progress = AdvisorProgress(expectedSeconds: 25, startedAt: 0)
        progress.apply(event(.thinking), at: 5)
        var previous = progress.fraction

        for _ in 0..<5 {
            progress.apply(event(.thinking), at: 5)
            XCTAssertGreaterThan(progress.fraction, previous + 0.005)
            previous = progress.fraction
        }
    }

    func testFillOnlyMovesForwardThroughARecordedAgyStream() {
        // Timings recorded from a live `agy acp` Neon XHigh request.
        let stream: [(TimeInterval, AdvisorStage, Int)] = [
            (0.1, .connecting, 0), (1.6, .waiting, 0), (5.4, .thinking, 0), (8.9, .thinking, 0),
            (12.2, .thinking, 0), (15.3, .thinking, 0), (18.3, .thinking, 0),
            (19.3, .receiving, 121), (20.2, .receiving, 749), (22.1, .receiving, 2064),
        ]
        var progress = AdvisorProgress(expectedSeconds: 25, startedAt: 0)
        var previous = progress.fraction
        var clock: TimeInterval = 0

        for (time, stage, chars) in stream {
            while clock + 0.25 < time {
                clock += 0.25
                progress.advance(to: clock)
                XCTAssertGreaterThanOrEqual(progress.fraction, previous)
                previous = progress.fraction
            }
            progress.apply(event(stage, chars: chars), at: time)
            XCTAssertGreaterThanOrEqual(progress.fraction, previous)
            XCTAssertLessThan(progress.fraction, 1)
            previous = progress.fraction
        }
        XCTAssertGreaterThan(progress.fraction, 0.85)
        XCTAssertEqual(progress.receivedCharacters, 2064)
    }

    func testCompleteFillsTheBarAndIgnoresLateEvents() {
        var progress = AdvisorProgress(expectedSeconds: 10, startedAt: 0)
        progress.apply(event(.waiting), at: 1)

        progress.complete()
        progress.apply(event(.receiving, chars: 99), at: 2)
        progress.advance(to: 3)

        XCTAssertEqual(progress.stage, .complete)
        XCTAssertEqual(progress.fraction, 1)
        XCTAssertEqual(progress.statusText(at: 3), "Done")
    }

    func testStatusTextNamesTheStageReceivedCharactersAndElapsedSeconds() {
        var progress = AdvisorProgress(expectedSeconds: 25, startedAt: 100)
        XCTAssertEqual(progress.statusText(at: 100.4), "Reading your prompt · 0s")

        progress.apply(event(.thinking), at: 105)
        XCTAssertEqual(progress.statusText(at: 112.9), "Thinking · 12s")

        progress.apply(event(.receiving, chars: 1240), at: 119)
        XCTAssertEqual(progress.statusText(at: 120), "Receiving answer · 1240 chars · 20s")
    }
}
