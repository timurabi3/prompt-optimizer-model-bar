import AppKit
import XCTest
@testable import CodexModelBar
import CodexModelBarCore

final class AdvisorLoadingBarTests: XCTestCase {
    private var coordinator: AdvisorPopoverCoordinator!
    private let claudeLight = HostThemeProfile(host: .claudeDesktop, mode: .light, surfaceHex: "#FFFFFF", source: "test")
    private let antigravityDark = HostThemeProfile(host: .antigravityIDE, mode: .dark, surfaceHex: "#1F1F1F", source: "test")

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        coordinator = AdvisorPopoverCoordinator()
    }

    override func tearDown() {
        coordinator.close()
        coordinator = nil
        super.tearDown()
    }

    private func makeRun(thinkSeconds: Double = 8) -> AdvisorRunProgress {
        AdvisorRunProgress(key: "test") { _ in
            AdvisorProgressPlan(setupSeconds: 1, coldSetupSeconds: 4, thinkSeconds: thinkSeconds, answerCharacters: 900, answerSeconds: 1)
        }
    }

    private func descendants(of view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    private func visibleBar() throws -> AdvisorLoadingBarView {
        let views = descendants(of: coordinator.panelForTesting?.contentView)
        return try XCTUnwrap(views.compactMap { $0 as? AdvisorLoadingBarView }.first)
    }

    private func runMainLoop(for seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func render(_ view: NSView) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testBothLoadingPopoversShowAnAnimatingBarInsteadOfASpinner() throws {
        let shows: [() -> Void] = [
            { self.coordinator.showRecommendationLoading(anchor: nil, host: .claudeDesktop, modelName: "Gemini · test", progress: self.makeRun()) },
            { self.coordinator.showOptimizationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: self.makeRun()) },
        ]
        for show in shows {
            show()
            let bar = try visibleBar()
            let panelContent = try XCTUnwrap(coordinator.panelForTesting?.contentView)
            panelContent.layoutSubtreeIfNeeded()

            XCTAssertTrue(bar.isAnimating)
            XCTAssertFalse(descendants(of: panelContent).contains { $0 is NSProgressIndicator })
            XCTAssertEqual(bar.frame.width, panelContent.bounds.width - 32, accuracy: 1, "the bar spans the popover")
            XCTAssertEqual(bar.frame.height, bar.intrinsicContentSize.height, accuracy: 1)
        }
    }

    func testBothFlowsShowAnEstimatedTimeLeftThatCountsDown() throws {
        let shows: [(String, (AdvisorRunProgress) -> Void)] = [
            ("Recommend Model", { run in self.coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: run) }),
            ("Optimize Prompt", { run in self.coordinator.showOptimizationLoading(anchor: nil, host: .zcode, modelName: "Gemini · test", progress: run) }),
        ]
        for (flow, show) in shows {
            let run = makeRun(thinkSeconds: 20)
            show(run)
            run.apply(.sent)
            let bar = try visibleBar()

            let first = bar.detailCaption
            let before = try XCTUnwrap(run.progress.remainingSeconds(at: AdvisorRunProgress.now()), flow)
            runMainLoop(for: 1.2)
            let after = try XCTUnwrap(run.progress.remainingSeconds(at: AdvisorRunProgress.now()), flow)

            XCTAssertTrue(first.contains("% · ~"), "\(flow): \(first)")
            XCTAssertTrue(first.hasSuffix("s left"), "\(flow): \(first)")
            XCTAssertLessThan(after, before - 1.0, "\(flow): the estimate falls with the clock")
            XCTAssertNotEqual(bar.detailCaption, first, "\(flow): the caption follows it")
            XCTAssertTrue(bar.accessibilityValueDescription()?.hasSuffix("s left") == true, flow)
        }
    }

    func testTheCaptionSaysHowLongTheFinishedRunTook() throws {
        let run = makeRun()
        coordinator.showOptimizationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: run)
        let bar = try visibleBar()

        run.complete()

        XCTAssertTrue(bar.detailCaption.hasPrefix("100% · done in "), bar.detailCaption)
    }

    func testTheBarUsesTheHostAccentOnATrackFromThePopoverTheme() throws {
        coordinator.setTheme(claudeLight)
        coordinator.showOptimizationLoading(anchor: nil, host: .claudeDesktop, modelName: "Gemini · test", progress: makeRun())
        let bar = try visibleBar()

        XCTAssertEqual(bar.fillColor, HostThemePalette.accentColor(for: claudeLight))
        XCTAssertEqual(bar.trackColor, HostThemePalette.hostBadgeFill(for: claudeLight))

        coordinator.setTheme(antigravityDark)

        XCTAssertEqual(bar.fillColor, HostThemePalette.accentColor(for: antigravityDark))
        XCTAssertEqual(bar.trackColor, HostThemePalette.hostBadgeFill(for: antigravityDark))
    }

    func testTheBarDrawsNoBackgroundOfItsOwn() throws {
        coordinator.setTheme(antigravityDark)
        coordinator.showRecommendationLoading(anchor: nil, host: .antigravityIDE, modelName: "Gemini · test", progress: makeRun())
        coordinator.panelForTesting?.contentView?.layoutSubtreeIfNeeded()
        let bar = try visibleBar()
        let rep = try render(bar)
        let scale = CGFloat(rep.pixelsWide) / bar.bounds.width
        let unfilledTrack = NSPoint(x: bar.trackRect.maxX - 12, y: bar.trackRect.midY)

        let corner = try XCTUnwrap(rep.colorAt(x: 0, y: 0))
        let track = try XCTUnwrap(rep.colorAt(x: Int(unfilledTrack.x * scale), y: Int(unfilledTrack.y * scale)))

        XCTAssertEqual(corner.alphaComponent, 0, accuracy: 0.01)
        XCTAssertLessThan(track.alphaComponent, 0.2, "the empty track is a light tint, so the popover shows through")
    }

    func testDefaultModelNamesAreShownInFull() throws {
        coordinator.showRecommendationLoading(anchor: nil, host: .claudeDesktop, modelName: "Gemini · gemini-4-hydrogen-medium", progress: makeRun())
        let content = try XCTUnwrap(coordinator.panelForTesting?.contentView)
        content.layoutSubtreeIfNeeded()

        let message = try XCTUnwrap(descendants(of: content).compactMap { $0 as? NSTextField }.first {
            $0.stringValue.hasPrefix("Analyzing unsent prompt")
        })
        XCTAssertGreaterThanOrEqual(message.frame.width, message.intrinsicContentSize.width - 0.5)
        XCTAssertEqual(try visibleBar().frame.width, content.bounds.width - 32, accuracy: 1)
    }

    func testVeryLongModelNamesAreTruncatedAtAMaximumWidth() throws {
        let name = "Custom OpenAI-Compatible · " + String(repeating: "very-long-model-id-", count: 8)

        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: name, progress: makeRun())
        let panel = try XCTUnwrap(coordinator.panelForTesting)
        panel.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(panel.frame.width, 520, accuracy: 1)
        XCTAssertEqual(try visibleBar().frame.width, 488, accuracy: 1)
    }

    func testThePopoverHeightFitsItsContent() throws {
        coordinator.showOptimizationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: makeRun())
        let panel = try XCTUnwrap(coordinator.panelForTesting)
        let content = try XCTUnwrap(panel.contentView)
        content.layoutSubtreeIfNeeded()
        let stack = try XCTUnwrap(content.subviews.compactMap { $0 as? NSStackView }.first)

        XCTAssertEqual(panel.frame.height, stack.fittingSize.height + 28, accuracy: 1)
    }

    func testTheBarShowsTheRunsLiveEventsAndAnnouncesThem() throws {
        let run = makeRun()
        coordinator.showOptimizationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: run)
        let token = GeminiRequestToken()
        run.follow(token)

        DispatchQueue.global().async {
            token.report(.sent)
            token.report(.answer(characters: 321))
        }
        runMainLoop(for: 0.2)

        let bar = try visibleBar()
        XCTAssertTrue(bar.run === run)
        XCTAssertEqual(run.progress.stage, .writing)
        XCTAssertEqual(bar.accessibilityRole(), .progressIndicator)
        XCTAssertEqual((bar.accessibilityValue() as? NSNumber)?.intValue, run.progress.percent)
        XCTAssertTrue(bar.accessibilityValueDescription()?.hasPrefix("Writing answer · 321 chars") == true)
    }

    func testProgressFromAnEarlierRequestNeverReachesTheNewBar() throws {
        let first = makeRun()
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: first)
        let earlier = GeminiRequestToken()
        first.follow(earlier)
        let second = makeRun()

        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: second)
        earlier.report(.answer(characters: 9))
        runMainLoop(for: 0.2)

        XCTAssertTrue(try visibleBar().run === second)
        XCTAssertEqual(second.progress.stage, .readingPrompt)
    }

    func testTheBarKeepsMovingWhileTheModelWorks() throws {
        let run = makeRun(thinkSeconds: 10)
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: run)
        run.apply(.sent)
        let before = run.progress.fraction

        runMainLoop(for: 0.4)

        XCTAssertGreaterThan(run.progress.fraction, before)
    }

    func testClosingThePopoverStopsTheAnimation() throws {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: makeRun())
        let bar = try visibleBar()

        coordinator.close()

        XCTAssertFalse(bar.isAnimating)
    }

    func testReplacingTheLoadingPopoverStopsTheOldAnimation() throws {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: makeRun())
        let first = try visibleBar()

        coordinator.showOptimizationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: makeRun())

        XCTAssertFalse(first.isAnimating)
        XCTAssertTrue(try visibleBar().isAnimating)
    }

    func testAFinishedRunShowsTheFullBarBeforeTheResult() throws {
        let run = makeRun()
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: run)
        let shown = expectation(description: "result presented")
        var presented = false

        run.complete()
        coordinator.finishLoading {
            presented = true
            shown.fulfill()
        }

        XCTAssertEqual(try visibleBar().run.progress.fraction, 1)
        XCTAssertFalse(presented, "the full bar is visible for a moment first")
        wait(for: [shown], timeout: 2)
    }

    func testAResultIsDroppedWhenThePopoverIsClosedWhileTheBarFills() {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: makeRun())
        var presented = false

        coordinator.finishLoading { presented = true }
        coordinator.close()
        runMainLoop(for: 0.5)

        XCTAssertFalse(presented)
    }

    func testAResultForAHiddenPopoverIsShownImmediately() {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test", progress: makeRun())
        coordinator.hideWithoutCancelling()
        var presented = false

        coordinator.finishLoading { presented = true }

        XCTAssertTrue(presented)
    }
}
