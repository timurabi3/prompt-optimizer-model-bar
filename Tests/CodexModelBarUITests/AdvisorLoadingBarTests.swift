import AppKit
import XCTest
@testable import CodexModelBar
import CodexModelBarCore

final class AdvisorLoadingBarTests: XCTestCase {
    private var coordinator: AdvisorPopoverCoordinator!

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

    func testBothLoadingPopoversShowAnAnimatingBarInsteadOfASpinner() throws {
        let shows: [() -> Void] = [
            { self.coordinator.showRecommendationLoading(anchor: nil, host: .claudeDesktop, modelName: "Gemini · test") },
            { self.coordinator.showOptimizationLoading(anchor: nil, host: .codex, modelName: "Gemini · test") },
        ]
        for show in shows {
            show()
            let bar = try visibleBar()
            let panelContent = try XCTUnwrap(coordinator.panelForTesting?.contentView)
            panelContent.layoutSubtreeIfNeeded()

            XCTAssertTrue(bar.isAnimating)
            XCTAssertFalse(descendants(of: panelContent).contains { $0 is NSProgressIndicator })
            XCTAssertEqual(bar.frame.width, panelContent.bounds.width - 32, accuracy: 1, "The bar spans the popover")
            XCTAssertEqual(bar.frame.height, bar.intrinsicContentSize.height, accuracy: 1)
        }
    }

    func testDefaultModelNamesAreShownInFull() throws {
        coordinator.showRecommendationLoading(anchor: nil, host: .claudeDesktop, modelName: "Gemini · gemini-4-hydrogen-medium")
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

        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: name)
        let panel = try XCTUnwrap(coordinator.panelForTesting)
        panel.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(panel.frame.width, 520, accuracy: 1)
        XCTAssertEqual(try visibleBar().frame.width, 488, accuracy: 1)
    }

    func testTheBarAndItsAccessibilityValueFollowTheRequestToken() throws {
        coordinator.showOptimizationLoading(anchor: nil, host: .codex, modelName: "Gemini · test")
        let token = GeminiRequestToken()
        coordinator.followProgress(of: token)

        DispatchQueue.global().async {
            token.report(AdvisorProgressEvent(stage: .receiving, receivedCharacters: 321))
        }
        runMainLoop(for: 0.2)

        let bar = try visibleBar()
        XCTAssertEqual(bar.progress.stage, .receiving)
        XCTAssertEqual(bar.progress.receivedCharacters, 321)
        XCTAssertEqual(bar.accessibilityRole(), .progressIndicator)
        XCTAssertTrue((bar.accessibilityValue() as? String)?.hasPrefix("Receiving answer · 321 chars") == true)
    }

    func testProgressFromAnEarlierRequestNeverReachesTheNewBar() throws {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test")
        let earlier = GeminiRequestToken()
        coordinator.followProgress(of: earlier)

        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test")
        earlier.report(AdvisorProgressEvent(stage: .receiving, receivedCharacters: 9))
        runMainLoop(for: 0.2)

        XCTAssertEqual(try visibleBar().progress.stage, .readingPrompt)
    }

    func testTheBarKeepsMovingWhileTheModelWorks() throws {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test")
        let bar = try visibleBar()
        let before = bar.progress.fraction

        runMainLoop(for: 0.4)

        XCTAssertGreaterThan(bar.progress.fraction, before)
    }

    func testClosingThePopoverStopsTheAnimation() throws {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test")
        let bar = try visibleBar()

        coordinator.close()

        XCTAssertFalse(bar.isAnimating)
    }

    func testReplacingTheLoadingPopoverStopsTheOldAnimation() throws {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test")
        let first = try visibleBar()

        coordinator.showOptimizationLoading(anchor: nil, host: .codex, modelName: "Gemini · test")

        XCTAssertFalse(first.isAnimating)
        XCTAssertTrue(try visibleBar().isAnimating)
    }

    func testFinishingFillsTheBarBeforeShowingTheResult() throws {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test")
        let bar = try visibleBar()
        let shown = expectation(description: "result presented")
        var presented = false

        coordinator.finishLoading {
            presented = true
            shown.fulfill()
        }

        XCTAssertEqual(bar.progress.fraction, 1)
        XCTAssertFalse(presented, "The full bar is visible for a moment first")
        wait(for: [shown], timeout: 2)
    }

    func testAResultIsDroppedWhenThePopoverIsClosedWhileTheBarFills() {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test")
        var presented = false

        coordinator.finishLoading { presented = true }
        coordinator.close()
        runMainLoop(for: 0.5)

        XCTAssertFalse(presented)
    }

    func testAResultForAHiddenPopoverIsShownImmediately() {
        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "Gemini · test")
        coordinator.hideWithoutCancelling()
        var presented = false

        coordinator.finishLoading { presented = true }

        XCTAssertTrue(presented)
    }
}
