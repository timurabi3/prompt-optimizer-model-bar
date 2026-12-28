import AppKit
import XCTest
@testable import CodexModelBar
import CodexModelBarCore

/// The per-app prompt bar switches in Settings, and the window tracking behind Antigravity and zCode.
@MainActor
final class PromptBarSettingsTests: XCTestCase {
    private var controllers: [AdvisorSettingsWindowController] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        AdvisorPreferences.setPromptBarSettings(PromptBarSettings(), in: .standard)
    }

    override func tearDown() {
        controllers.forEach { $0.window?.close() }
        controllers = []
        AdvisorPreferences.setPromptBarSettings(PromptBarSettings(), in: .standard)
        super.tearDown()
    }

    private func makeSettings() -> AdvisorSettingsWindowController {
        let controller = AdvisorSettingsWindowController(
            geminiClient: GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { nil }),
            keyReader: { _ in nil },
            keyWriter: { _, _ in true },
            keyDeleter: { _ in true }
        )
        controllers.append(controller)
        return controller
    }

    // MARK: - Settings

    func testSettingsOffersOneOnSwitchForEverySupportedApp() {
        let settings = makeSettings()

        XCTAssertEqual(settings.promptBarCheckboxHostsForTesting, [.codex, .claudeDesktop, .antigravityIDE, .antigravity, .zcode])
        for host in TargetHostApp.allCases {
            XCTAssertTrue(settings.isPromptBarCheckboxOnForTesting(host), "\(host.rawValue) starts on")
        }
    }

    func testSavingStoresEachAppsSwitchIndependently() {
        let settings = makeSettings()
        settings.setPromptBarCheckboxForTesting(false, host: .zcode)
        settings.setPromptBarCheckboxForTesting(false, host: .antigravity)
        settings.setPromptBarCheckboxForTesting(false, host: .codex)

        settings.saveForTesting()

        let stored = AdvisorPreferences.promptBarSettings
        XCTAssertFalse(stored.isEnabled(.zcode))
        XCTAssertFalse(stored.isEnabled(.antigravity))
        XCTAssertFalse(stored.isEnabled(.codex))
        XCTAssertTrue(stored.isEnabled(.claudeDesktop))
        XCTAssertTrue(stored.isEnabled(.antigravityIDE), "Antigravity IDE keeps its bar when Antigravity's is off")
        XCTAssertFalse(AdvisorPreferences.isPromptBarEnabled(for: .zcode))
        XCTAssertTrue(AdvisorPreferences.isPromptBarEnabled(for: .antigravityIDE))
    }

    func testFailedKeyWriteLeavesOtherPreferencesUnchangedAndAllowsRetry() {
        var shouldSave = false
        var attempts = 0
        let settings = AdvisorSettingsWindowController(
            geminiClient: GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { nil }),
            keyReader: { _ in nil },
            keyWriter: { _, _ in
                attempts += 1
                return shouldSave
            },
            keyDeleter: { _ in true }
        )
        controllers.append(settings)
        settings.setPromptBarCheckboxForTesting(false, host: .codex)
        settings.enterKeyForTesting("fixture", provider: .deepseek)
        settings.saveForTesting()

        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(AdvisorPreferences.isPromptBarEnabled(for: .codex))
        XCTAssertFalse(settings.isPromptBarCheckboxOnForTesting(.codex))

        shouldSave = true
        settings.saveForTesting()
        XCTAssertEqual(attempts, 2)
        XCTAssertFalse(AdvisorPreferences.isPromptBarEnabled(for: .codex))
        XCTAssertFalse(makeSettings().isPromptBarCheckboxOnForTesting(.codex))
    }

    func testAnUnsavedSwitchChangesNothing() {
        let settings = makeSettings()

        settings.setPromptBarCheckboxForTesting(false, host: .claudeDesktop)

        XCTAssertTrue(AdvisorPreferences.isPromptBarEnabled(for: .claudeDesktop))
    }

    func testSavedSwitchesComeBackWhenSettingsOpensAgain() {
        let first = makeSettings()
        first.setPromptBarCheckboxForTesting(false, host: .antigravityIDE)
        first.saveForTesting()

        let reopened = makeSettings()

        XCTAssertFalse(reopened.isPromptBarCheckboxOnForTesting(.antigravityIDE))
        XCTAssertTrue(reopened.isPromptBarCheckboxOnForTesting(.antigravity))
        XCTAssertTrue(reopened.isPromptBarCheckboxOnForTesting(.zcode))
    }

    func testSavingTellsTheAppSoBarsCanFollowAtOnce() {
        let settings = makeSettings()
        var notified = 0
        settings.onSettingsSaved = { notified += 1 }

        settings.setPromptBarCheckboxForTesting(false, host: .zcode)
        settings.saveForTesting()

        XCTAssertEqual(notified, 1)
    }

    func testResetDefaultsTurnsEveryPromptBarBackOn() {
        let settings = makeSettings()
        settings.setPromptBarCheckboxForTesting(false, host: .zcode)
        settings.setPromptBarCheckboxForTesting(false, host: .codex)
        settings.saveForTesting()
        let again = makeSettings()
        var notified = 0
        again.onSettingsSaved = { notified += 1 }

        again.resetDefaultsForTesting()

        for host in TargetHostApp.allCases {
            XCTAssertTrue(again.isPromptBarCheckboxOnForTesting(host), host.rawValue)
            XCTAssertTrue(AdvisorPreferences.isPromptBarEnabled(for: host), host.rawValue)
        }
        XCTAssertEqual(notified, 1, "the app hears about the reset too")
    }

    func testSwitchingAnAppsBarOffClosesItsPopoverForGood() {
        let app = AppController()
        let popover = app.advisorPopoverForTesting
        defer { popover.close() }
        popover.showMessage(mode: .recommendation, title: "Test", message: "Test", host: .claudeDesktop,
                            anchor: nil, allowRetry: false)
        XCTAssertTrue(popover.isVisible)

        AdvisorPreferences.setPromptBarSettings(PromptBarSettings(disabledHosts: [.claudeDesktop]), in: .standard)
        app.promptBarSettingsChangedForTesting(popoverHost: .claudeDesktop)
        popover.showAgainIfHidden() // What the next layout asks for once that app is switched back on.

        XCTAssertFalse(popover.isVisible, "an old popover must not come back after its app was switched off")
    }

    func testPreferencesRoundTripInAnIsolatedDefaultsDomain() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "PromptBarSettingsTests.\(UUID().uuidString)"))
        defer { suite.removePersistentDomain(forName: suite.volatileDomainNames.first ?? "") }
        XCTAssertEqual(AdvisorPreferences.promptBarSettings(in: suite), PromptBarSettings())

        var settings = PromptBarSettings()
        settings.setEnabled(false, for: .claudeDesktop)
        AdvisorPreferences.setPromptBarSettings(settings, in: suite)
        XCTAssertEqual(AdvisorPreferences.promptBarSettings(in: suite), settings)

        AdvisorPreferences.setPromptBarSettings(PromptBarSettings(), in: suite)
        XCTAssertNil(suite.object(forKey: "advisor.promptBarDisabledHosts.v1"), "all-on stores nothing")
    }

    // MARK: - Window tracking for the added apps

    private func windows(pid: pid_t, id: CGWindowID, x: CGFloat) -> CodexWindowTracker.HostWindows {
        let frame = CGRect(x: x, y: 100, width: 900, height: 700)
        return CodexWindowTracker.HostWindows(
            pid: pid,
            windowFrame: frame,
            isFrontmost: false,
            taskWindows: [.init(id: id, bounds: frame, frame: frame, isMostlyCovered: false)],
            focusedWindowID: id
        )
    }

    func testTrackerKeepsAntigravityAndZCodeApartFromTheIDEAndEachOther() {
        var snapshot = CodexWindowTracker.Snapshot(codexPID: 42, windowFrame: CGRect(x: 0, y: 0, width: 900, height: 700), codexIsFrontmost: false)
        let ideFrame = CGRect(x: 200, y: 120, width: 1000, height: 750)
        snapshot.antigravityPID = 1234
        snapshot.antigravityWindowFrame = ideFrame
        snapshot.antigravityTaskWindows = [.init(id: 902, bounds: ideFrame, frame: ideFrame, isMostlyCovered: false)]
        snapshot.antigravityFocusedWindowID = 902
        snapshot.additionalHosts[.antigravity] = windows(pid: 2000, id: 910, x: 300)
        snapshot.additionalHosts[.zcode] = windows(pid: 3000, id: 920, x: 400)
        var lastDirect: pid_t?

        snapshot.updateForeground(pid: 2000, isCompanion: false, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .antigravity)
        XCTAssertEqual(snapshot.activePID, 2000)
        XCTAssertEqual(snapshot.activeFocusedWindowID, 910)
        XCTAssertEqual(snapshot.activeTaskWindows.map(\.id), [910])
        XCTAssertFalse(snapshot.antigravityIsFrontmost, "the IDE is not the front app")
        XCTAssertTrue(snapshot.shouldShowToolbar)

        snapshot.updateForeground(pid: 3000, isCompanion: false, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .zcode)
        XCTAssertEqual(snapshot.activeTaskWindows.map(\.id), [920])
        XCTAssertEqual(snapshot.additionalHosts[.antigravity]?.isFrontmost, false)
        XCTAssertTrue(snapshot.shouldShowToolbar)

        // Our own popover taking focus keeps zCode's bar up.
        snapshot.updateForeground(pid: 999, isCompanion: true, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .zcode)
        XCTAssertTrue(snapshot.shouldShowToolbar)

        snapshot.updateForeground(pid: 1234, isCompanion: false, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .antigravityIDE)
        XCTAssertEqual(snapshot.activePID, 1234)
        XCTAssertTrue(snapshot.shouldShowToolbar)

        snapshot.updateForeground(pid: 888, isCompanion: false, lastDirectApplicationPID: &lastDirect)
        XCTAssertFalse(snapshot.shouldShowToolbar, "an unrelated app hides every bar")

        snapshot.updateForeground(pid: 42, isCompanion: false, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .codex)
        XCTAssertTrue(snapshot.shouldShowToolbar)
    }

    func testTrackerShowsNoBarForAnAppWithoutAWindow() {
        var snapshot = CodexWindowTracker.Snapshot(codexPID: nil, windowFrame: nil, codexIsFrontmost: false)
        snapshot.additionalHosts[.zcode] = CodexWindowTracker.HostWindows(pid: 3000, windowFrame: nil, taskWindows: [])
        var lastDirect: pid_t?

        snapshot.updateForeground(pid: 3000, isCompanion: false, lastDirectApplicationPID: &lastDirect)

        XCTAssertEqual(snapshot.activeHost, .zcode)
        XCTAssertFalse(snapshot.shouldShowToolbar)
    }

    func testTheBarAdoptsTheAddedAppsWithoutASpeedControl() {
        let bar = BarView(frame: .zero)

        for host in [TargetHostApp.antigravity, .zcode] {
            bar.setHostApp(host)
            XCTAssertEqual(bar.currentHostAppForTesting, host)
        }
        let models = ModelKnowledgeBase.zcodeCatalogModels(overrideURL: nil)
        bar.setCatalogModels(models)
        bar.setModels(models)
        XCTAssertEqual(bar.subviews.compactMap { $0 as? ModelButton }.map(\.model.displayName), ["GLM-5.4", "GLM-5.3", "GLM-5.3-Flash"])
    }
}
