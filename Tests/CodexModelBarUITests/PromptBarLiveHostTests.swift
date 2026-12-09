import AppKit
import XCTest
@testable import CodexModelBar
import CodexModelBarCore
import CodexNativeControls

/// Opt-in, read-only checks against the real desktop apps: window discovery and composer/model reading.
/// Nothing is typed, clicked or switched, and no draft text is logged or asserted, only lengths and ids.
///
/// Enable with `CODEX_MODEL_BAR_LIVE_E2E=1`. Each app is skipped when it is not running or has no window.
@MainActor
final class PromptBarLiveHostTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["CODEX_MODEL_BAR_LIVE_E2E"] == "1",
            "Set CODEX_MODEL_BAR_LIVE_E2E=1 to read the real desktop apps."
        )
        try XCTSkipUnless(AX.isTrusted, "Accessibility access is required.")
        _ = NSApplication.shared
    }

    private func runningApp(_ host: TargetHostApp) throws -> NSRunningApplication {
        let app = host.bundleIDs.lazy
            .compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first { !$0.isTerminated } }
            .first
        guard let app else { throw XCTSkip("\(host.displayName) is not running") }
        return app
    }

    private func models(for host: TargetHostApp) -> [CodexModel] {
        switch host {
        case .codex: return ModelCatalogService().loadCachedModels()
        case .claudeDesktop: return ModelKnowledgeBase.claudeDesktopCatalogModels()
        case .antigravityIDE, .antigravity: return ModelKnowledgeBase.antigravityCatalogModels(includeHidden: true)
        case .zcode: return ModelKnowledgeBase.zcodeCatalogModels(includeHidden: true)
        }
    }

    private func verifyReadOnlyConnectivity(_ host: TargetHostApp, file: StaticString = #filePath, line: UInt = #line) throws {
        let app = try runningApp(host)

        // 1. The tracker finds the app. A window on another Space is not on screen, so it gets no bar until it is.
        let tracker = CodexWindowTracker()
        var published: CodexWindowTracker.Snapshot?
        tracker.onChange = { published = $0 }
        tracker.fullScan()
        func trackedPID(_ snapshot: CodexWindowTracker.Snapshot) -> pid_t? {
            switch host {
            case .antigravity, .zcode: return snapshot.additionalHosts[host]?.pid
            case .antigravityIDE: return snapshot.antigravityPID
            case .claudeDesktop: return snapshot.claudePID
            case .codex: return snapshot.codexPID
            }
        }
        func trackedFrame(_ snapshot: CodexWindowTracker.Snapshot) -> CGRect? {
            switch host {
            case .antigravity, .zcode: return snapshot.additionalHosts[host]?.windowFrame
            case .antigravityIDE: return snapshot.antigravityWindowFrame
            case .claudeDesktop: return snapshot.claudeWindowFrame
            case .codex: return snapshot.windowFrame
            }
        }
        _ = CodexControlWait.until(timeout: 4) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            return trackedFrame(published ?? tracker.snapshot) != nil
        }
        let latest = published ?? tracker.snapshot
        XCTAssertEqual(trackedPID(latest), app.processIdentifier, "\(host.displayName) is tracked by the right process", file: file, line: line)
        let onScreen = trackedFrame(latest) != nil
        // Read through the app's own standard window, which Accessibility lists even on another Space.
        let axWindows: [AXUIElement] = AX.attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) ?? []
        let bounds = axWindows
            .filter { AX.string($0, kAXSubroleAttribute) == kAXStandardWindowSubrole as String }
            .compactMap(CodexWindowTracker.axFrame)
            .first
        print("LIVE \(host.rawValue): tracked-pid=\(trackedPID(latest).map(String.init) ?? "nil") on-screen-window=\(onScreen)")

        // 2. The composer, current model and effort read back.
        let snapshot = DesktopPromptBridge.readPromptSnapshot(
            host: host, windowBounds: bounds, pid: app.processIdentifier, models: models(for: host),
            includeContext: false, contextLimit: nil, includeAttachments: false, includeConversationImages: false
        )
        let read = try XCTUnwrap(snapshot, "\(host.displayName): composer not located", file: file, line: line)
        XCTAssertEqual(read.host, host, file: file, line: line)
        print("LIVE \(host.rawValue): composer=found draft-chars=\(read.promptText.count) model=\(read.currentModelID ?? read.currentModelDisplayName ?? "nil") effort=\(read.currentEffort ?? "nil") workspace=\(read.workspaceContext ?? "nil")")
        if host == .zcode {
            XCTAssertTrue(
                read.currentModelID != nil || read.currentModelDisplayName != nil,
                "zCode's model button should expose either a catalog GLM model or a provider-prefixed model label",
                file: file, line: line
            )
            XCTAssertNotNil(read.currentEffort, file: file, line: line)
        }
        if host == .antigravity || host == .antigravityIDE || host == .claudeDesktop {
            XCTAssertNotNil(read.currentModelID, "\(host.displayName)'s active model should be recognized", file: file, line: line)
        }
    }

    func testZCodeIsDiscoveredAndItsComposerAndModelAreRead() throws {
        try verifyReadOnlyConnectivity(.zcode)
    }

    func testAntigravityIDEStillReadsItsComposerAndModel() throws {
        try verifyReadOnlyConnectivity(.antigravityIDE)
    }

    func testAntigravityAppIsDiscoveredAndRead() throws {
        try verifyReadOnlyConnectivity(.antigravity)
    }

    func testClaudeStillReadsItsComposerAndModel() throws {
        try verifyReadOnlyConnectivity(.claudeDesktop)
    }

    func testCodexStillReadsItsComposerAndModel() throws {
        try verifyReadOnlyConnectivity(.codex)
    }

    /// A switched-off app is not scanned and reported as not running; the others are unaffected.
    func testTheTrackerLeavesAnAppAloneWhenItsPromptBarIsOff() throws {
        let zcode = try runningApp(.zcode)
        let codex = try runningApp(.codex)

        func scan(disabled: Set<TargetHostApp>) -> CodexWindowTracker.Snapshot {
            let tracker = CodexWindowTracker()
            tracker.isHostEnabled = { !disabled.contains($0) }
            tracker.fullScan()
            _ = CodexControlWait.until(timeout: 4) {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                return tracker.snapshot.codexPID != nil || tracker.snapshot.additionalHosts[.zcode]?.pid != nil
            }
            return tracker.snapshot
        }

        let allOn = scan(disabled: [])
        XCTAssertEqual(allOn.additionalHosts[.zcode]?.pid, zcode.processIdentifier)
        XCTAssertEqual(allOn.codexPID, codex.processIdentifier)

        let zcodeOff = scan(disabled: [.zcode])
        XCTAssertNil(zcodeOff.additionalHosts[.zcode], "zCode is not tracked while its bar is off")
        XCTAssertEqual(zcodeOff.codexPID, codex.processIdentifier, "Codex keeps its bar")

        let codexOff = scan(disabled: [.codex])
        XCTAssertNil(codexOff.codexPID, "Codex is not tracked while its bar is off")
        XCTAssertEqual(codexOff.additionalHosts[.zcode]?.pid, zcode.processIdentifier, "zCode keeps its bar")
        print("LIVE prompt-bar gating: zcode-off ok, codex-off ok")
    }
}
