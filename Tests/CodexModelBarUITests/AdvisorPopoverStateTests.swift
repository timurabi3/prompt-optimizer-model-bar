import AppKit
import XCTest
@testable import CodexModelBar
import CodexModelBarCore

/// What happens to a popover and its request when the user cancels, clicks again or switches apps.
final class AdvisorPopoverStateTests: XCTestCase {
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

    private func showNotice() {
        coordinator.showMessage(mode: .recommendation, title: "Test", message: "Test", host: .claudeDesktop,
                                anchor: nil, allowRetry: false)
    }

    // A request first reads the prompt on the Accessibility queue, before there is a network request to cancel.

    func testClosingThePopoverDropsARequestThatIsStillReadingThePrompt() {
        let ticket = coordinator.beginRequest()
        coordinator.close() // Cancel, the close button and Escape all end here.
        XCTAssertFalse(coordinator.isCurrentRequest(ticket))
    }

    func testASecondClickDropsTheFirstRequest() {
        let first = coordinator.beginRequest()
        let second = coordinator.beginRequest()
        XCTAssertFalse(coordinator.isCurrentRequest(first))
        XCTAssertTrue(coordinator.isCurrentRequest(second))
    }

    func testHidingThePopoverKeepsItsRequest() {
        let ticket = coordinator.beginRequest()
        showNotice()
        coordinator.hideWithoutCancelling()
        XCTAssertTrue(coordinator.isCurrentRequest(ticket))
    }

    // Switching to another app hides the popover. Coming back must bring it back.

    func testAPopoverHiddenWithItsAppComesBack() {
        showNotice()
        coordinator.hideWithoutCancelling()
        XCTAssertFalse(coordinator.isVisible)

        coordinator.showAgainIfHidden()

        XCTAssertTrue(coordinator.isVisible)
    }

    func testAClosedPopoverStaysClosed() {
        showNotice()
        coordinator.hideWithoutCancelling()
        coordinator.close()

        coordinator.showAgainIfHidden()

        XCTAssertFalse(coordinator.isVisible)
    }

    private func showReview() {
        let prompt = "Summarize this."
        coordinator.showOptimizationResult(
            PromptOptimizationResult(optimizedPrompt: "Summarize in three bullets.", originalPrompt: prompt),
            snapshot: PromptSnapshot(host: .codex, promptText: prompt),
            anchor: nil
        )
    }

    private func click(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        func button(in view: NSView) -> NSButton? {
            guard !view.isHidden else { return nil }
            if let b = view as? NSButton, b.title == title { return b }
            return view.subviews.lazy.compactMap { button(in: $0) }.first
        }
        guard let root = coordinator.panelForTesting?.contentView,
              let b = button(in: root), b.isEnabled else {
            return XCTFail("Missing action: \(title)", file: file, line: line)
        }
        XCTAssertTrue(b.sendAction(b.action, to: b.target), file: file, line: line)
    }

    func testOverwriteIsBoundToOneObservedDraftAndRestoreChecksTheAppliedText() {
        var draft = "Newer text"
        var writes = 0
        coordinator.onReplaceDraft = { text, snapshot, force, finish in
            XCTAssertFalse(force)
            guard draft == snapshot.promptText else { return finish(.draftChanged(currentText: draft)) }
            let prior = draft
            draft = text
            writes += 1
            finish(.replaced(previousText: prior))
        }
        showReview()
        click("Apply to Codex")
        draft = "Another edit"
        click("Overwrite in Codex")
        XCTAssertEqual(writes, 0)
        click("Overwrite in Codex")
        XCTAssertEqual(writes, 1)
        let applied = draft
        draft = "Keep this"
        click("Restore Original")
        XCTAssertEqual(draft, "Keep this")
        draft = applied
        click("Restore Original")
        XCTAssertEqual(draft, "Another edit")
        XCTAssertEqual(writes, 2)
    }

    func testACancelledOverwriteDoesNotAuthorizeTheNextApply() {
        var attempts = 0
        coordinator.onReplaceDraft = { _, snapshot, force, finish in
            attempts += 1
            XCTAssertFalse(force)
            XCTAssertEqual(snapshot.promptText, attempts == 2 ? "Recent" : "Summarize this.")
            if attempts == 2 { finish(.cancelledForTyping) }
            else { finish(.draftChanged(currentText: "Recent")) }
        }
        showReview()
        click("Apply to Codex")
        click("Overwrite in Codex")
        click("Apply to Codex")
        XCTAssertEqual(attempts, 3)
    }

    func testLateApplyDoesNotUpdateANewReview() {
        var delayed: ((DesktopPromptBridge.DraftReplaceResult) -> Void)?
        coordinator.onReplaceDraft = { _, _, _, finish in delayed = finish }
        showReview()
        click("Apply to Codex")
        showReview()
        XCTAssertNotNil(delayed)
        delayed?(.replaced(previousText: "Prior"))
        XCTAssertEqual(coordinator.primaryActionButtonTitleForTesting, "Apply to Codex")
    }
}
