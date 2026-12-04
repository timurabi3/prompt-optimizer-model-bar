import AppKit
import XCTest
@testable import CodexModelBar
@testable import CodexModelBarCore

private final class ShowcaseURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(string: "http://127.0.0.1:8099/v1/models")!
        let jsonString: String
        if url.path.contains("/api/tags") {
            jsonString = #"{"models":[{"name":"qwen2.5-coder:7b"},{"name":"qwen2.5-coder:14b"}]}"#
        } else {
            jsonString = #"{"data":[{"id":"gemini-3.8-flash-medium"},{"id":"gemini-4-neon-xhigh"}]}"#
        }
        let payload = jsonString.data(using: .utf8)!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class ShowcaseMediaRendererTests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    func testRenderShowcaseAssetsIfEnabled() throws {
        guard let rawDir = ProcessInfo.processInfo.environment["CODEX_MODEL_BAR_RENDER_SHOWCASE"],
              !rawDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw XCTSkip("Set CODEX_MODEL_BAR_RENDER_SHOWCASE=/path/to/dir to render showcase AppKit snapshots.")
        }

        let outDir = URL(fileURLWithPath: rawDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let claudeLight = HostThemeProfile(host: .claudeDesktop, mode: .light, surfaceHex: "#FFFFFF", source: "showcase")
        let agDark = HostThemeProfile(host: .antigravityIDE, mode: .dark, surfaceHex: "#1F1F1F", source: "showcase")
        let codexLight = HostThemeProfile(host: .codex, mode: .light, surfaceHex: "#FFFFFF", source: "showcase")
        let codexDark = HostThemeProfile(host: .codex, mode: .dark, surfaceHex: "#181818", source: "showcase")

        let claudeModels = ModelKnowledgeBase.claudeDesktopCatalogModels(overrideURL: nil)
        let agModels = ModelKnowledgeBase.antigravityCatalogModels(overrideURL: nil)
        let codexModels = Array(ModelKnowledgeBase.effectiveCatalog(for: .codex, liveModels: [], overrideURL: nil).prefix(6)).map { $0.asCodexModel() }

        // 1. Toolbar strips across all 3 desktop hosts + states for animations
        try renderBarSnapshot(
            host: .claudeDesktop,
            theme: claudeLight,
            catalog: claudeModels,
            visible: claudeModels,
            selection: CurrentSelection(modelID: "claude-haiku-5-5", effort: "low"),
            busyRecommend: false,
            busyOptimize: false,
            to: outDir.appendingPathComponent("bar_claude_light_haiku.png")
        )
        try renderBarSnapshot(
            host: .claudeDesktop,
            theme: claudeLight,
            catalog: claudeModels,
            visible: claudeModels,
            selection: CurrentSelection(modelID: "claude-sonnet-5-5", effort: "medium"),
            busyRecommend: false,
            busyOptimize: false,
            to: outDir.appendingPathComponent("bar_claude_light_sonnet.png")
        )
        try renderBarSnapshot(
            host: .claudeDesktop,
            theme: claudeLight,
            catalog: claudeModels,
            visible: claudeModels,
            selection: CurrentSelection(modelID: "claude-sonnet-5-5", effort: "high"),
            busyRecommend: false,
            busyOptimize: false,
            to: outDir.appendingPathComponent("bar_claude_light_sonnet_high.png")
        )
        try renderBarSnapshot(
            host: .claudeDesktop,
            theme: claudeLight,
            catalog: claudeModels,
            visible: claudeModels,
            selection: CurrentSelection(modelID: "claude-opus-5-5", effort: "high"),
            busyRecommend: true,
            busyOptimize: false,
            to: outDir.appendingPathComponent("bar_claude_light_busy_rec.png")
        )

        try renderBarSnapshot(
            host: .antigravityIDE,
            theme: agDark,
            catalog: agModels,
            visible: agModels,
            selection: CurrentSelection(modelID: "ag-orchestrator-neon", effort: "auto"),
            busyRecommend: false,
            busyOptimize: false,
            to: outDir.appendingPathComponent("bar_antigravity_dark_orch.png")
        )
        try renderBarSnapshot(
            host: .antigravityIDE,
            theme: agDark,
            catalog: agModels,
            visible: agModels,
            selection: CurrentSelection(modelID: "ag-gemini-4-neon", effort: "medium"),
            busyRecommend: false,
            busyOptimize: false,
            to: outDir.appendingPathComponent("bar_antigravity_dark_neon.png")
        )
        try renderBarSnapshot(
            host: .antigravityIDE,
            theme: agDark,
            catalog: agModels,
            visible: agModels,
            selection: CurrentSelection(modelID: "ag-gemini-4-neon", effort: "xhigh"),
            busyRecommend: false,
            busyOptimize: false,
            to: outDir.appendingPathComponent("bar_antigravity_dark_neon_xhigh.png")
        )
        try renderBarSnapshot(
            host: .antigravityIDE,
            theme: agDark,
            catalog: agModels,
            visible: agModels,
            selection: CurrentSelection(modelID: "ag-gemini-4-carbon", effort: "medium"),
            busyRecommend: false,
            busyOptimize: true,
            to: outDir.appendingPathComponent("bar_antigravity_dark_busy_opt.png")
        )

        try renderBarSnapshot(
            host: .codex,
            theme: codexLight,
            catalog: codexModels,
            visible: codexModels,
            selection: CurrentSelection(modelID: "gpt-6.2-sol", effort: "medium"),
            speed: .standard,
            busyRecommend: false,
            busyOptimize: false,
            to: outDir.appendingPathComponent("bar_codex_light_sol.png")
        )
        try renderBarSnapshot(
            host: .codex,
            theme: codexDark,
            catalog: codexModels,
            visible: codexModels,
            selection: CurrentSelection(modelID: "gpt-6.2-astra", effort: "xhigh"),
            speed: .ultrafast,
            busyRecommend: false,
            busyOptimize: false,
            to: outDir.appendingPathComponent("bar_codex_dark_astra.png")
        )

        // 2. Advisor popovers (Light Claude + Dark Antigravity)
        try renderPopovers(claudeLight: claudeLight, agDark: agDark, outDir: outDir)

        // 3. Settings window (sanitized paths, zero secrets)
        try renderSettingsWindow(to: outDir.appendingPathComponent("window_advisor_settings.png"))
    }

    private func renderBarSnapshot(
        host: TargetHostApp,
        theme: HostThemeProfile,
        catalog: [CodexModel],
        visible: [CodexModel],
        selection: CurrentSelection,
        speed: ResponseSpeed? = nil,
        busyRecommend: Bool,
        busyOptimize: Bool,
        to url: URL
    ) throws {
        let bar = BarView(frame: .zero)
        bar.availableWidth = 1400
        bar.setHostApp(host)
        bar.setCatalogModels(catalog)
        bar.setModels(visible)
        bar.setCurrentSelection(selection)
        if let speed {
            bar.setCurrentSpeed(speed)
        }
        bar.setBusyAdvisor(recommend: busyRecommend, optimize: busyOptimize)
        bar.applyTheme(theme)
        bar.blendingMode = .withinWindow

        let barSize = bar.preferredSize
        let backdropSize = NSSize(width: barSize.width + 24, height: barSize.height + 24)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: backdropSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = HostThemePalette.appearance(for: theme)
        window.isOpaque = false
        window.backgroundColor = .clear

        let hostBackdrop = NSView(frame: NSRect(origin: .zero, size: backdropSize))
        hostBackdrop.wantsLayer = true
        hostBackdrop.layer?.backgroundColor = (
            theme.mode == .dark
                ? NSColor(srgbRed: 0.122, green: 0.122, blue: 0.122, alpha: 1.0)
                : NSColor(srgbRed: 0.968, green: 0.968, blue: 0.976, alpha: 1.0)
        ).cgColor
        window.contentView = hostBackdrop

        bar.frame = NSRect(x: 12, y: 12, width: barSize.width, height: barSize.height)
        hostBackdrop.addSubview(bar)
        bar.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        try savePNG(of: bar, in: window, to: url)
    }

    private func renderPopovers(
        claudeLight: HostThemeProfile,
        agDark: HostThemeProfile,
        outDir: URL
    ) throws {
        let coordinator = AdvisorPopoverCoordinator()
        defer { coordinator.close() }

        let anchorWindow = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 520, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let anchorView = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 80))
        anchorWindow.contentView = anchorView

        // Light Claude Recommendation Loading + Result
        coordinator.setTheme(claudeLight)
        coordinator.showRecommendationLoading(anchor: anchorView, host: .claudeDesktop, modelName: "Gemini · gemini-3.8-flash-medium", progress: AdvisorRunProgress(task: .recommendation, configuration: .defaultEvaluation, history: AdvisorProgressHistory()))
        try savePopoverPNG(coordinator: coordinator, mode: .light, to: outDir.appendingPathComponent("popover_claude_rec_loading.png"))

        let rec = ModelRecommendation(
            recommendedModelID: "claude-sonnet-5-5",
            recommendedModelName: "Sonnet 5.5",
            reasoningEffort: "medium",
            complexityScore: 5,
            confidence: .high,
            explanation: "This task spans 3 files across retry policy, queue backoff, and unit tests. Sonnet 5.5 at Medium effort delivers strong precision without spending Opus 5.5 quota.",
            keyFactors: [
                "Multi-file TypeScript refactor + test coverage",
                "Clear specification — no architectural ambiguity",
                "Saves ~2.5x usage quota compared to Opus 5.5",
            ],
            usageImpact: "Medium quota tier — balanced speed and reasoning depth.",
            evaluatedByModel: "gemini-3.8-flash-medium via Local Proxy",
            latencySeconds: 1.8
        )
        let claudeSnap = PromptSnapshot(
            host: .claudeDesktop,
            promptText: "Update retry backoff in WebhookClient.ts from 2s linear to capped exponential jitter and add tests.",
            currentModelID: "claude-opus-5-5",
            currentEffort: "high"
        )
        coordinator.setTheme(claudeLight)
        coordinator.showRecommendationResult(rec, snapshot: claudeSnap, anchor: anchorView)
        try savePopoverPNG(coordinator: coordinator, mode: .light, to: outDir.appendingPathComponent("popover_claude_rec_result.png"))

        // Dark Antigravity Optimization Loading + Result
        coordinator.setTheme(agDark)
        coordinator.showOptimizationLoading(anchor: anchorView, host: .antigravityIDE, modelName: "Gemini · gemini-4-neon-xhigh", progress: AdvisorRunProgress(task: .optimization, configuration: .defaultOptimization, history: AdvisorProgressHistory()))
        try savePopoverPNG(coordinator: coordinator, mode: .dark, to: outDir.appendingPathComponent("popover_antigravity_opt_loading.png"))

        let opt = PromptOptimizationResult(
            optimizedPrompt: """
            Refactor `WebhookDispatcher.enqueueRetry()` to use capped exponential backoff with full jitter:

            1. Base delay: `2s`, multiplier: `2x`, max delay cap: `60s`, max attempts: `5`.
            2. Keep idempotency-key headers identical across retry attempts.
            3. Add unit tests covering attempt progression, jitter bounds, and permanent failure on HTTP 4xx.

            Verify the test suite passes and summarize modified files.
            """,
            changesSummary: [
                "Structured vague retry request into explicit numeric bounds and acceptance criteria.",
                "Preserved `WebhookDispatcher.enqueueRetry()` identifier and idempotency requirement.",
            ],
            originalPrompt: "make webhook retries backoff better in WebhookDispatcher and add tests",
            optimizedByModel: "gemini-4-neon-xhigh via Antigravity CLI",
            latencySeconds: 4.6
        )
        let agSnap = PromptSnapshot(
            host: .antigravityIDE,
            promptText: opt.originalPrompt,
            currentModelID: "ag-orchestrator-neon",
            currentEffort: "auto"
        )
        coordinator.setTheme(agDark)
        coordinator.showOptimizationResult(opt, snapshot: agSnap, anchor: anchorView)
        try savePopoverPNG(coordinator: coordinator, mode: .dark, to: outDir.appendingPathComponent("popover_antigravity_opt_result.png"))
    }

    private func savePopoverPNG(
        coordinator: AdvisorPopoverCoordinator,
        mode: HostThemeMode,
        to url: URL
    ) throws {
        let panel = try XCTUnwrap(coordinator.panelForTesting)
        if let vfx = panel.contentView as? NSVisualEffectView {
            vfx.blendingMode = .withinWindow
            vfx.state = .active
        }
        panel.isOpaque = false
        panel.backgroundColor = mode == .dark
            ? NSColor(srgbRed: 0.122, green: 0.122, blue: 0.122, alpha: 1.0)
            : NSColor(srgbRed: 0.968, green: 0.968, blue: 0.976, alpha: 1.0)
        panel.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        let contentView = try XCTUnwrap(panel.contentView)
        contentView.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try savePNG(of: contentView, in: panel, to: url)
    }

    private func renderSettingsWindow(to url: URL) throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ShowcaseURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        let client = GeminiClient(
            session: mockSession,
            credentialReader: { account in
                (account == .geminiAPIKey || account == .openAIAPIKey) ? "demo-key-placeholder" : nil
            },
            agyPathProvider: { "~/.gemini/bin/agy" }
        )

        let controller = AdvisorSettingsWindowController(
            geminiClient: client,
            keyReader: { account in
                (account == .geminiAPIKey || account == .openAIAPIKey || account == .anthropicAPIKey) ? "demo-key-placeholder" : nil
            },
            keyWriter: { _, _ in true },
            keyDeleter: { _ in true }
        )
        controller.selectProviderForTesting(.anthropic, section: .optimization)
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))

        // Pump main runloop briefly so inspectAvailableBackends updates statusLabel cleanly.
        let deadline = Date().addingTimeInterval(1.4)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }

        let contentView = try XCTUnwrap(window.contentView)
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor(srgbRed: 0.145, green: 0.149, blue: 0.160, alpha: 1.0).cgColor
        contentView.layoutSubtreeIfNeeded()
        let fitted = contentView.fittingSize
        if fitted.width > 0 && fitted.height > 0 {
            window.setContentSize(NSSize(width: max(700, fitted.width), height: fitted.height))
            contentView.layoutSubtreeIfNeeded()
        }
        window.displayIfNeeded()
        try savePNG(of: contentView, in: window, to: url)
        window.close()
    }

    private func savePNG(of view: NSView, in window: NSWindow, to url: URL) throws {
        let bounds = view.bounds
        let scale: CGFloat = 2.0
        let pxWidth = max(1, Int(ceil(bounds.width * scale)))
        let pxHeight = max(1, Int(ceil(bounds.height * scale)))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxWidth,
            pixelsHigh: pxHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            XCTFail("Failed to allocate bitmap rep for \(url.lastPathComponent)")
            return
        }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }
}
