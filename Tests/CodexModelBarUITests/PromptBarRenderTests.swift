import AppKit
import XCTest
@testable import CodexModelBar
import CodexModelBarCore

/// Renders the loading counter (both flows, mid-run) and the Settings window to PNG files so they can be reviewed by eye.
/// Enable with `CODEX_MODEL_BAR_RENDER_PROMPTBAR=/path/to/dir`; skipped otherwise.
@MainActor
final class PromptBarRenderTests: XCTestCase {
    private var outDir: URL!

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["CODEX_MODEL_BAR_RENDER_PROMPTBAR"], !path.isEmpty else {
            throw XCTSkip("Set CODEX_MODEL_BAR_RENDER_PROMPTBAR=/path/to/dir to render the loading counter and Settings.")
        }
        outDir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        _ = NSApplication.shared
    }

    private func savePNG(of view: NSView, to name: String, dark: Bool) throws {
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: outDir.appendingPathComponent(name))
    }

    private func renderLoading(host: TargetHostApp, optimize: Bool, name: String) throws {
        let coordinator = AdvisorPopoverCoordinator()
        defer { coordinator.close() }
        let theme = HostThemeProfile(host: host, mode: .dark, surfaceHex: "#1F1F1F", source: "render")
        coordinator.setTheme(theme)
        let run = AdvisorRunProgress(key: "render") { _ in
            AdvisorProgressPlan(setupSeconds: 1, coldSetupSeconds: 4, thinkSeconds: 20, answerCharacters: 900, answerSeconds: 3)
        }
        if optimize {
            coordinator.showOptimizationLoading(anchor: nil, host: host, modelName: "Gemini · gemini-4-neon-xhigh", progress: run)
        } else {
            coordinator.showRecommendationLoading(anchor: nil, host: host, modelName: "Gemini · gemini-4-hydrogen-medium", progress: run)
        }
        run.apply(.sent)
        RunLoop.main.run(until: Date().addingTimeInterval(2.2)) // a couple of real seconds into the run
        let panel = try XCTUnwrap(coordinator.panelForTesting)
        panel.isOpaque = false
        panel.backgroundColor = NSColor(srgbRed: 0.122, green: 0.122, blue: 0.122, alpha: 1)
        panel.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        try savePNG(of: try XCTUnwrap(panel.contentView), to: name, dark: true)
        print("RENDER \(name): \(run.progress.detailText(at: AdvisorRunProgress.now()))")
    }

    func testRenderBothLoadingFlows() throws {
        try renderLoading(host: .zcode, optimize: false, name: "loading_recommend_zcode.png")
        try renderLoading(host: .antigravity, optimize: true, name: "loading_optimize_antigravity.png")
    }

    func testRenderSettingsWithPromptBarSection() throws {
        AdvisorPreferences.setPromptBarSettings(PromptBarSettings(), in: .standard)
        let controller = AdvisorSettingsWindowController(
            geminiClient: GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { nil }),
            keyReader: { _ in nil }, keyWriter: { _, _ in true }, keyDeleter: { _ in true }
        )
        defer { controller.window?.close() }
        controller.setPromptBarCheckboxForTesting(false, host: .antigravityIDE)
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let contentView = try XCTUnwrap(window.contentView)
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor(srgbRed: 0.145, green: 0.149, blue: 0.160, alpha: 1.0).cgColor
        contentView.layoutSubtreeIfNeeded()
        let fitted = contentView.fittingSize
        if fitted.width > 0, fitted.height > 0 {
            window.setContentSize(NSSize(width: max(700, fitted.width), height: fitted.height))
            contentView.layoutSubtreeIfNeeded()
        }
        window.displayIfNeeded()
        let bounds = contentView.bounds
        let scale: CGFloat = 2
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(ceil(bounds.width * scale)), pixelsHigh: Int(ceil(bounds.height * scale)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = bounds.size
        contentView.cacheDisplay(in: bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: outDir.appendingPathComponent("settings_prompt_bar.png"))
    }
}
