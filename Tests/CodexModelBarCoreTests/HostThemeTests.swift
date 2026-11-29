import XCTest
@testable import CodexModelBarCore

final class HostThemeTests: XCTestCase {
    func testRelativeLuminanceComputesLightAndDarkCorrectly() {
        XCTAssertEqual(HostThemeResolver.relativeLuminance(hex: "#FFFFFF") ?? -1, 1.0, accuracy: 0.001)
        XCTAssertEqual(HostThemeResolver.relativeLuminance(hex: "#000000") ?? -1, 0.0, accuracy: 0.001)
        let darkModern = HostThemeResolver.relativeLuminance(hex: "#1F1F1F") ?? 1.0
        XCTAssertLessThan(darkModern, 0.2)
    }

    func testResolveClaudeThemeHonorsExplicitSystemAndBootPlaceholders() {
        let json = Data(#"""
        {
          "userThemeMode": "light",
          "bootPlaceholderColors": {
            "light": {"page": {"red": 250, "green": 249, "blue": 245}},
            "dark": {"page": {"red": 25, "green": 25, "blue": 25}}
          }
        }
        """#.utf8)
        let light = HostThemeResolver.resolveClaudeTheme(configJSON: json, systemIsDark: true)
        XCTAssertEqual(light.mode, .light)
        XCTAssertEqual(light.surfaceHex, "#FAF9F5")

        let systemJSON = Data(#"""
        {
          "userThemeMode": "system",
          "bootPlaceholderColors": {
            "light": {"page": {"red": 255, "green": 255, "blue": 255}},
            "dark": {"page": {"red": 25, "green": 25, "blue": 25}}
          }
        }
        """#.utf8)
        let sysLight = HostThemeResolver.resolveClaudeTheme(configJSON: systemJSON, systemIsDark: false)
        XCTAssertEqual(sysLight.mode, .light)
        XCTAssertEqual(sysLight.surfaceHex, "#FFFFFF")

        let sysDark = HostThemeResolver.resolveClaudeTheme(configJSON: systemJSON, systemIsDark: true)
        XCTAssertEqual(sysDark.mode, .dark)
        XCTAssertEqual(sysDark.surfaceHex, "#191919")
    }

    func testResolveAntigravityThemeReadsVSCDBLuminanceAndSettingsFallback() {
        let darkVSCDB = Data(#"""
        {"id":"vs-dark vscode-theme-defaults-themes-dark_modern-json","label":"Dark Modern","colors":{"editor.background":"#1F1F1F"}}
        """#.utf8)
        let dark = HostThemeResolver.resolveAntigravityTheme(settingsJSON: nil, colorThemeDataJSON: darkVSCDB, systemIsDark: false)
        XCTAssertEqual(dark.host, .antigravityIDE)
        XCTAssertEqual(dark.mode, .dark)
        XCTAssertEqual(dark.surfaceHex, "#1F1F1F")

        let agDefault = HostThemeResolver.resolveAntigravityTheme(settingsJSON: nil, colorThemeDataJSON: nil, systemIsDark: false)
        XCTAssertEqual(agDefault.host, .antigravityIDE)
        XCTAssertEqual(agDefault.mode, .dark)
        XCTAssertEqual(agDefault.source, "antigravity-default")

        let lightVSCDB = Data(#"""
        {"id":"vs vscode-theme-defaults-themes-light_modern-json","label":"Light Modern","colors":{"editor.background":"#FFFFFF"}}
        """#.utf8)
        let light = HostThemeResolver.resolveAntigravityTheme(settingsJSON: nil, colorThemeDataJSON: lightVSCDB, systemIsDark: true)
        XCTAssertEqual(light.host, .antigravityIDE)
        XCTAssertEqual(light.mode, .light)
        XCTAssertEqual(light.surfaceHex, "#FFFFFF")

        let fallbackSettings = Data(#"{"workbench.colorTheme":"Default Light+"}"#.utf8)
        let fromSettings = HostThemeResolver.resolveAntigravityTheme(settingsJSON: fallbackSettings, colorThemeDataJSON: nil, systemIsDark: true)
        XCTAssertEqual(fromSettings.mode, .light)

        let defaultTheme = HostThemeResolver.resolveAntigravityTheme(settingsJSON: nil, colorThemeDataJSON: nil, systemIsDark: false)
        XCTAssertEqual(defaultTheme.mode, .dark)
        XCTAssertEqual(defaultTheme.surfaceHex, "#1F1F1F")
    }

    func testResolveCodexThemeReadsConfigTOMLSurfaceAndDefaults() {
        let toml = """
        [desktop.appearanceLightChromeTheme]
        surface = "#FFFFFF"

        [desktop.appearanceDarkChromeTheme]
        surface = "#181818"
        """
        let light = HostThemeResolver.resolveCodexTheme(configTOML: toml, userDefaultsTheme: nil, systemIsDark: false)
        XCTAssertEqual(light.mode, .light)
        XCTAssertEqual(light.surfaceHex, "#FFFFFF")

        let dark = HostThemeResolver.resolveCodexTheme(configTOML: toml, userDefaultsTheme: "dark", systemIsDark: false)
        XCTAssertEqual(dark.mode, .dark)
        XCTAssertEqual(dark.surfaceHex, "#181818")
    }
}
