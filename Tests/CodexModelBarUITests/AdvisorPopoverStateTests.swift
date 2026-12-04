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
}
