import XCTest
@testable import CodexModelBarCore

final class TargetHostAppTests: XCTestCase {
    func testEverySupportedAppHasItsOwnBundleIdentifier() {
        XCTAssertEqual(TargetHostApp.allCases.count, 5)
        XCTAssertEqual(Set(TargetHostApp.allCases.map(\.bundleID)).count, 5)
        XCTAssertEqual(TargetHostApp.antigravityIDE.bundleIDs, ["com.google.antigravity-ide"])
        XCTAssertEqual(TargetHostApp.antigravity.bundleIDs, ["com.google.antigravity"])
        XCTAssertEqual(TargetHostApp.zcode.bundleIDs, ["dev.zcode.app"])
        XCTAssertEqual(TargetHostApp.codex.bundleID, "com.openai.codex")
        XCTAssertEqual(TargetHostApp.claudeDesktop.bundleID, "com.anthropic.claudefordesktop")
    }

    func testAntigravityIsNamedApartFromTheIDE() {
        XCTAssertEqual(TargetHostApp.antigravity.shortLabel, "Antigravity")
        XCTAssertEqual(TargetHostApp.antigravityIDE.shortLabel, "Antigravity IDE")
        XCTAssertNotEqual(TargetHostApp.antigravity.promptBarSettingTitle, TargetHostApp.antigravityIDE.promptBarSettingTitle)
        XCTAssertEqual(TargetHostApp.zcode.promptBarSettingTitle, "zCode (GLM)")
    }

    func testOnlyTheAntigravityAppsShareAnAgentPanelAndCatalog() {
        XCTAssertTrue(TargetHostApp.antigravityIDE.usesAntigravityAgentPanel)
        XCTAssertTrue(TargetHostApp.antigravity.usesAntigravityAgentPanel)
        XCTAssertFalse(TargetHostApp.zcode.usesAntigravityAgentPanel)
        XCTAssertEqual(TargetHostApp.antigravity.catalogHost, .antigravityIDE)
        XCTAssertEqual(TargetHostApp.zcode.catalogHost, .zcode)
        XCTAssertEqual(TargetHostApp.codex.catalogHost, .codex)
    }

    func testOnlyCodexHasASpeedControl() {
        XCTAssertEqual(TargetHostApp.allCases.filter(\.supportsSpeedControl), [.codex])
    }

    func testEveryAppStartsWithItsPromptBarOn() {
        let settings = PromptBarSettings()

        for host in TargetHostApp.allCases {
            XCTAssertTrue(settings.isEnabled(host), "\(host.rawValue)")
        }
        XCTAssertEqual(settings.storedValue, [])
    }

    func testEachAppsPromptBarSwitchesIndependently() {
        var settings = PromptBarSettings()

        settings.setEnabled(false, for: .zcode)
        settings.setEnabled(false, for: .antigravity)

        XCTAssertFalse(settings.isEnabled(.zcode))
        XCTAssertFalse(settings.isEnabled(.antigravity))
        XCTAssertTrue(settings.isEnabled(.antigravityIDE), "the IDE is not switched off with the app")
        XCTAssertTrue(settings.isEnabled(.codex))
        XCTAssertTrue(settings.isEnabled(.claudeDesktop))

        settings.setEnabled(true, for: .zcode)
        XCTAssertTrue(settings.isEnabled(.zcode))
        XCTAssertFalse(settings.isEnabled(.antigravity))
    }

    func testPromptBarSettingsSurviveStorageAndIgnoreUnknownValues() {
        var settings = PromptBarSettings()
        settings.setEnabled(false, for: .claudeDesktop)
        settings.setEnabled(false, for: .zcode)

        let restored = PromptBarSettings(storedValue: settings.storedValue + ["someFutureApp"])

        XCTAssertEqual(restored, settings)
        XCTAssertEqual(PromptBarSettings(storedValue: nil), PromptBarSettings())
    }

    func testZCodeFollowsTheSystemAppearance() {
        let dark = HostThemeResolver.resolveSystemTheme(host: .zcode, systemIsDark: true)
        let light = HostThemeResolver.resolveSystemTheme(host: .zcode, systemIsDark: false)

        XCTAssertEqual(dark.host, .zcode)
        XCTAssertEqual(dark.mode, .dark)
        XCTAssertEqual(light.mode, .light)
    }

    func testAntigravityThemeKeepsTheHostItWasResolvedFor() {
        let profile = HostThemeResolver.resolveAntigravityTheme(
            targetHost: .antigravity, settingsJSON: nil, colorThemeDataJSON: nil, systemIsDark: true
        )

        XCTAssertEqual(profile.host, .antigravity)
    }

    func testModelPromptsNameTheTargetApp() {
        for host in TargetHostApp.allCases {
            XCTAssertFalse(host.displayName.isEmpty)
            XCTAssertFalse(host.shortLabel.isEmpty)
        }
    }
}
