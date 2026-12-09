import AppKit
import XCTest
@testable import CodexModelBar
import CodexModelBarCore

final class AdvisorIntegrationTests: XCTestCase {
    private final class MockGeminiClient: GeminiCompleting, @unchecked Sendable {
        var lastRequest: GeminiCompletionRequest?
        var nextResult: Result<GeminiCompletionResponse, Error>
        var simulateDelaySeconds: TimeInterval = 0

        init(result: Result<GeminiCompletionResponse, Error>) {
            self.nextResult = result
        }

        func complete(
            _ request: GeminiCompletionRequest,
            completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
        ) -> GeminiRequestToken {
            lastRequest = request
            let token = GeminiRequestToken()
            if simulateDelaySeconds > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + simulateDelaySeconds) {
                    if token.isCancelled {
                        completion(.failure(GeminiClientError.cancelled))
                    } else {
                        completion(self.nextResult)
                    }
                }
            } else {
                completion(nextResult)
            }
            return token
        }
    }

    func testAdvisorServiceRecommendModelViaMockClient() {
        let json = """
        {"recommended_model_id":"gpt-6.1-terra","reasoning_effort":"medium","complexity":3,"confidence":"High","explanation":"Localized automation tweak does not require Sol or Astra.","key_factors":["single file"],"usage_impact":"0.5x"}
        """
        let client = MockGeminiClient(result: .success(GeminiCompletionResponse(
            text: json, modelUsed: "gemini-3.8-flash-medium", transportUsed: "MockProxy", latencySeconds: 0.4
        )))
        let service = AdvisorService(client: client)
        let snapshot = PromptSnapshot(host: .codex, promptText: "Update retry delay in automation.py from 5s to 10s")
        let liveModels = [
            CodexModel(id: "gpt-6.1-terra", displayName: "GPT-6.1 Terra", supportedEfforts: ["low", "medium", "high"]),
            CodexModel(id: "gpt-6.2-astra", displayName: "GPT-6.2-Astra", supportedEfforts: ["low", "medium", "high", "xhigh"]),
        ]

        let exp = expectation(description: "recommend")
        service.recommendModel(for: snapshot, liveModels: liveModels, databaseOverrideURL: nil) { result in
            switch result {
            case .success(let rec):
                XCTAssertEqual(rec.recommendedModelID, "gpt-6.1-terra")
                XCTAssertEqual(rec.reasoningEffort, "medium")
                XCTAssertEqual(rec.complexityScore, 3)
                XCTAssertEqual(rec.confidence, .high)
            case .failure(let err):
                XCTFail("Unexpected error: \(err)")
            }
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)
        XCTAssertEqual(client.lastRequest?.configuration.resolvedModelID, "gemini-4-hydrogen-medium")
    }

    func testAdvisorServiceOptimizePromptViaMockClient() {
        let json = """
        {"optimized_prompt":"Refactor `CacheManager.prune()` to evict expired entries in O(n).","changes_summary":["Clarified complexity target"]}
        """
        let client = MockGeminiClient(result: .success(GeminiCompletionResponse(
            text: json, modelUsed: "gemini-4-neon-xhigh", transportUsed: "MockAgy", latencySeconds: 1.9
        )))
        let service = AdvisorService(client: client)
        let snapshot = PromptSnapshot(host: .claudeDesktop, promptText: "make CacheManager.prune faster")

        let exp = expectation(description: "optimize")
        service.optimizePrompt(for: snapshot) { result in
            switch result {
            case .success(let opt):
                XCTAssertTrue(opt.optimizedPrompt.contains("CacheManager.prune()"))
                XCTAssertEqual(opt.originalPrompt, "make CacheManager.prune faster")
                XCTAssertEqual(opt.changesSummary, ["Clarified complexity target"])
            case .failure(let err):
                XCTFail("Unexpected error: \(err)")
            }
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)
        XCTAssertEqual(client.lastRequest?.configuration.resolvedModelID, "gemini-4-neon-xhigh")
    }

    func testWindowTrackerSnapshotTracksClaudeCodeAndHidesOnUnrelatedApp() {
        var snapshot = CodexWindowTracker.Snapshot(codexPID: 42, windowFrame: CGRect(x: 0, y: 0, width: 900, height: 700), codexIsFrontmost: false)
        snapshot.claudePID = 777
        snapshot.claudeWindowFrame = CGRect(x: 100, y: 100, width: 900, height: 700)
        snapshot.claudeTaskWindows = [.init(id: 901, bounds: CGRect(x: 100, y: 100, width: 900, height: 700), frame: CGRect(x: 100, y: 100, width: 900, height: 700), isMostlyCovered: false)]
        snapshot.claudeFocusedWindowID = 901
        snapshot.antigravityPID = 1234
        snapshot.antigravityWindowFrame = CGRect(x: 200, y: 120, width: 1000, height: 750)
        snapshot.antigravityTaskWindows = [.init(id: 902, bounds: CGRect(x: 200, y: 120, width: 1000, height: 750), frame: CGRect(x: 200, y: 120, width: 1000, height: 750), isMostlyCovered: false)]
        snapshot.antigravityFocusedWindowID = 902

        var lastDirect: pid_t?
        snapshot.updateForeground(pid: 777, isCompanion: false, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .claudeDesktop)
        XCTAssertTrue(snapshot.claudeIsFrontmost)
        XCTAssertTrue(snapshot.shouldShowToolbar)

        // Accessory popover taking temporary focus keeps Claude bar active.
        snapshot.updateForeground(pid: 999, isCompanion: true, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .claudeDesktop)
        XCTAssertTrue(snapshot.shouldShowToolbar)

        // Switching to Antigravity IDE switches activeHost and shows toolbar.
        snapshot.updateForeground(pid: 1234, isCompanion: false, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .antigravityIDE)
        XCTAssertTrue(snapshot.antigravityIsFrontmost)
        XCTAssertFalse(snapshot.claudeIsFrontmost)
        XCTAssertTrue(snapshot.shouldShowToolbar)

        // Switching to an unrelated app hides toolbar.
        snapshot.updateForeground(pid: 888, isCompanion: false, lastDirectApplicationPID: &lastDirect)
        XCTAssertFalse(snapshot.shouldShowToolbar)

        // Switching to Codex switches activeHost to .codex.
        snapshot.updateForeground(pid: 42, isCompanion: false, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .codex)
        XCTAssertTrue(snapshot.shouldShowToolbar)
    }

    func testBarViewExposesRecommendAndOptimizeButtonsAndHandlesHostToggle() throws {
        let bar = BarView(frame: .zero)
        bar.setModels([CodexModel(id: "gpt-6.2-sol", displayName: "GPT-6.2-Sol", supportedEfforts: ["low", "medium", "high"])])
        bar.frame.size = bar.preferredSize
        bar.layoutSubtreeIfNeeded()

        let recommendBtn = try XCTUnwrap(bar.subviews.compactMap { $0 as? AdvisorActionButton }.first { $0.accessibilityLabel() == "Recommend Model" })
        let optimizeBtn = try XCTUnwrap(bar.subviews.compactMap { $0 as? AdvisorActionButton }.first { $0.accessibilityLabel() == "Optimize Prompt" })

        var recommendClicks = 0
        var optimizeClicks = 0
        bar.onRecommendModel = { _ in recommendClicks += 1 }
        bar.onOptimizePrompt = { _ in optimizeClicks += 1 }
        recommendBtn.performClick(nil)
        optimizeBtn.performClick(nil)
        XCTAssertEqual(recommendClicks, 1)
        XCTAssertEqual(optimizeClicks, 1)

        let codexWidth = bar.preferredWidth
        bar.setHostApp(.claudeDesktop)
        let claudeWidth = bar.preferredWidth
        XCTAssertLessThan(claudeWidth, codexWidth, "Speed control hides on Claude Desktop")
    }

    func testBarViewAndPopoverApplyLightAndDarkHostThemesAndIsolateModels() {
        _ = NSApplication.shared
        let bar = BarView(frame: .zero)
        let codexModels = [CodexModel(id: "gpt-6.2-sol", displayName: "GPT-6.2-Sol", supportedEfforts: ["low", "medium", "high"])]
        bar.setHostApp(.codex)
        bar.setCatalogModels(codexModels)
        bar.setModels(codexModels)
        bar.setCurrentSelection(CurrentSelection(modelID: "gpt-6.2-sol", effort: "high"))
        XCTAssertEqual(bar.currentModelIdentifier, "gpt-6.2-sol")

        // Switching to Claude resets active Codex model and accepts strictly Anthropic buttons.
        let claudeModels = ModelKnowledgeBase.claudeDesktopCatalogModels(overrideURL: nil)
        bar.setHostApp(.claudeDesktop)
        XCTAssertNil(bar.currentModelIdentifier)
        bar.setCatalogModels(claudeModels)
        bar.setModels(claudeModels)
        let modelButtonIDs = bar.subviews.compactMap { $0 as? ModelButton }.map(\.model.id)
        XCTAssertEqual(modelButtonIDs, ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5", "claude-fable-5-2"])

        let claudeLight = HostThemeProfile(host: .claudeDesktop, mode: .light, surfaceHex: "#FFFFFF", source: "test")
        bar.applyTheme(claudeLight)
        XCTAssertEqual(bar.appearance?.name, .aqua)

        let darkProfile = HostThemeProfile(host: .codex, mode: .dark, surfaceHex: "#181818", source: "test")
        bar.applyTheme(darkProfile)
        XCTAssertEqual(bar.appearance?.name, .darkAqua)

        let coordinator = AdvisorPopoverCoordinator()
        defer { coordinator.close() }
        coordinator.setTheme(claudeLight)
        coordinator.showRecommendationLoading(anchor: nil, host: .claudeDesktop, modelName: "gemini-3.8-flash-medium", progress: AdvisorRunProgress(task: .recommendation, configuration: .defaultEvaluation, history: AdvisorProgressHistory()))
        XCTAssertEqual(coordinator.currentPanelAppearanceNameForTesting, .aqua)
        coordinator.setTheme(darkProfile)
        XCTAssertEqual(coordinator.currentPanelAppearanceNameForTesting, .darkAqua)

        // Switching to Antigravity IDE isolates models and applies dark #1F1F1F appearance.
        let agModels = ModelKnowledgeBase.antigravityCatalogModels(overrideURL: nil)
        bar.setHostApp(.antigravityIDE)
        XCTAssertNil(bar.currentModelIdentifier)
        bar.setCatalogModels(agModels)
        bar.setModels(agModels)
        let agButtonTitles = bar.subviews.compactMap { $0 as? ModelButton }.map(\.model.displayName)
        XCTAssertEqual(agButtonTitles, ["Hydrogen", "Carbon", "Neon", "Orchestrator", "Orchestrator Carbon", "Sonnet 5.5", "Opus 5.5"])

        let agDark = HostThemeProfile(host: .antigravityIDE, mode: .dark, surfaceHex: "#1F1F1F", source: "test")
        bar.applyTheme(agDark)
        XCTAssertEqual(bar.currentHostAppForTesting, .antigravityIDE)
        XCTAssertEqual(bar.currentThemeProfileForTesting, agDark)
        XCTAssertEqual(bar.appearance?.name, .darkAqua)

        coordinator.setTheme(agDark)
        coordinator.showRecommendationLoading(anchor: nil, host: .antigravityIDE, modelName: "gemini-3.8-flash-medium", progress: AdvisorRunProgress(task: .recommendation, configuration: .defaultEvaluation, history: AdvisorProgressHistory()))
        XCTAssertEqual(coordinator.currentPanelAppearanceNameForTesting, .darkAqua)
    }

    func testGeminiClientURLBuildersAndResponseParsers() throws {
        XCTAssertEqual(
            GeminiClient.chatCompletionsURL(from: "http://127.0.0.1:8099/v1")?.absoluteString,
            "http://127.0.0.1:8099/v1/chat/completions"
        )
        XCTAssertEqual(
            GeminiClient.modelsURL(from: "http://127.0.0.1:8099")?.absoluteString,
            "http://127.0.0.1:8099/v1/models"
        )
        XCTAssertEqual(GeminiClient.mapToGoogleAPIModelID("gemini-4-neon-xhigh"), "gemini-2.5-pro")
        XCTAssertEqual(GeminiClient.mapToGoogleAPIModelID("gemini-3.8-flash-medium"), "gemini-2.5-flash")
        XCTAssertEqual(GeminiClient.mapToGoogleAPIModelID("gemini-4-hydrogen-xhigh"), "gemini-2.5-flash")

        let openAIResponse = Data(#"{"choices":[{"message":{"content":"{\"ok\":true}"}}]}"#.utf8)
        XCTAssertEqual(try GeminiClient.parseOpenAIChatCompletion(data: openAIResponse), "{\"ok\":true}")

        let geminiResponse = Data(#"{"candidates":[{"content":{"parts":[{"text":"{\"ok\":true}"}]}}]}"#.utf8)
        XCTAssertEqual(try GeminiClient.parseGeminiGenerateContent(data: geminiResponse), "{\"ok\":true}")

        XCTAssertEqual(
            GeminiClient.anthropicMessagesURL(from: "https://api.anthropic.com/v1")?.absoluteString,
            "https://api.anthropic.com/v1/messages"
        )
        XCTAssertEqual(
            GeminiClient.anthropicMessagesURL(from: "https://api.anthropic.com")?.absoluteString,
            "https://api.anthropic.com/v1/messages"
        )
        XCTAssertEqual(
            GeminiClient.ollamaTagsURL(from: "http://127.0.0.1:11434/v1")?.absoluteString,
            "http://127.0.0.1:11434/api/tags"
        )

        let anthropicResp = Data(#"{"content":[{"type":"text","text":"{\"recommended_model_id\":\"claude-sonnet-5-5\"}"}]}"#.utf8)
        XCTAssertEqual(
            try GeminiClient.parseAnthropicMessagesResponse(data: anthropicResp),
            "{\"recommended_model_id\":\"claude-sonnet-5-5\"}"
        )

        let ollamaTagsResp = Data(#"{"models":[{"name":"qwen2.5-coder:7b"},{"name":"llama3.3:70b"}]}"#.utf8)
        XCTAssertEqual(
            GeminiClient.parseOllamaTagsResponse(data: ollamaTagsResp),
            ["qwen2.5-coder:7b", "llama3.3:70b"]
        )

        let o4Config = GeminiTaskConfiguration(
            provider: .openai,
            transport: .auto,
            model: "o4-mini",
            reasoningLevel: .xhigh,
            endpointURL: "https://api.openai.com/v1",
            timeoutSeconds: 45
        )
        let o4Payload = GeminiClient.openAIChatPayload(
            request: GeminiCompletionRequest(systemPrompt: "sys", userPrompt: "usr", configuration: o4Config, temperature: 0.2),
            modelID: "o4-mini"
        )
        XCTAssertEqual(o4Payload["reasoning_effort"] as? String, "high")
        XCTAssertNil(o4Payload["temperature"])

        let gpt41Config = GeminiTaskConfiguration(
            provider: .openai,
            transport: .auto,
            model: "gpt-4.1",
            reasoningLevel: .medium,
            endpointURL: "https://api.openai.com/v1",
            timeoutSeconds: 45
        )
        let gpt41Payload = GeminiClient.openAIChatPayload(
            request: GeminiCompletionRequest(systemPrompt: "sys", userPrompt: "usr", configuration: gpt41Config, temperature: 0.2),
            modelID: "gpt-4.1"
        )
        XCTAssertNil(gpt41Payload["reasoning_effort"])
        XCTAssertEqual(gpt41Payload["temperature"] as? Double, 0.2)
    }

    func testMultiProviderFailClosedMissingAPIKeyErrors() {
        let client = GeminiClient(
            credentialReader: { _ in nil },
            agyPathProvider: { nil }
        )

        for provider in [AdvisorProvider.openai, .anthropic, .openrouter, .deepseek] {
            let exp = expectation(description: "missing-key-\(provider.rawValue)")
            let config = GeminiTaskConfiguration(
                provider: provider,
                transport: .auto,
                model: provider.defaultEvalModel,
                reasoningLevel: .medium,
                endpointURL: provider.defaultEndpoint,
                timeoutSeconds: 10
            )
            let req = GeminiCompletionRequest(systemPrompt: "s", userPrompt: "u", configuration: config)
            client.complete(req) { result in
                switch result {
                case .success:
                    XCTFail("Expected fail-closed missing API key error for \(provider.rawValue)")
                case .failure(let error):
                    guard case GeminiClientError.noAuthorizedProvider = error else {
                        XCTFail("Expected GeminiClientError.noAuthorizedProvider, got \(error)")
                        exp.fulfill()
                        return
                    }
                }
                exp.fulfill()
            }
            wait(for: [exp], timeout: 2)
        }
    }

    @MainActor func testAdvisorSettingsIndependentProviderSwitching() {
        _ = NSApplication.shared
        let client = GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { nil })
        let controller = AdvisorSettingsWindowController(
            geminiClient: client,
            keyReader: { _ in nil },
            keyWriter: { _, _ in true },
            keyDeleter: { _ in true }
        )
        defer { controller.window?.close() }

        controller.selectProviderForTesting(.anthropic, section: .evaluation)
        controller.selectProviderForTesting(.openai, section: .optimization)

        let evalCfg = controller.currentEvaluationConfigForTesting
        let optCfg = controller.currentOptimizationConfigForTesting

        XCTAssertEqual(evalCfg.provider, .anthropic)
        XCTAssertEqual(evalCfg.model, AdvisorProvider.anthropic.defaultEvalModel)
        XCTAssertEqual(evalCfg.endpointURL, AdvisorProvider.anthropic.defaultEndpoint)
        XCTAssertFalse(controller.isTransportEnabledForTesting(section: .evaluation))
        XCTAssertTrue(controller.modelItemsForTesting(section: .evaluation).contains("claude-sonnet-4-6"))

        XCTAssertEqual(optCfg.provider, .openai)
        XCTAssertEqual(optCfg.model, AdvisorProvider.openai.defaultOptModel)
        XCTAssertEqual(optCfg.endpointURL, AdvisorProvider.openai.defaultEndpoint)
        XCTAssertFalse(controller.isTransportEnabledForTesting(section: .optimization))
        XCTAssertTrue(controller.modelItemsForTesting(section: .optimization).contains("gpt-4.1"))

        // Switching Evaluation back to Gemini restores transport without touching Optimization.
        controller.selectProviderForTesting(.gemini, section: .evaluation)
        XCTAssertTrue(controller.isTransportEnabledForTesting(section: .evaluation))
        XCTAssertFalse(controller.isTransportEnabledForTesting(section: .optimization))
        XCTAssertEqual(controller.currentOptimizationConfigForTesting.provider, .openai)
        XCTAssertEqual(controller.currentOptimizationConfigForTesting.model, AdvisorProvider.openai.defaultOptModel)
    }

    @MainActor func testAdvisorPopoverCoordinatorLifecycleStates() {
        _ = NSApplication.shared
        let coordinator = AdvisorPopoverCoordinator()
        defer { coordinator.close() }

        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "gemini-3.8-flash-medium", progress: AdvisorRunProgress(task: .recommendation, configuration: .defaultEvaluation, history: AdvisorProgressHistory()))
        XCTAssertEqual(coordinator.activeMode, .recommendation)
        XCTAssertTrue(coordinator.isVisible)

        let rec = ModelRecommendation(
            recommendedModelID: "gpt-6.1-terra",
            recommendedModelName: "GPT-6.1 Terra",
            reasoningEffort: "medium",
            complexityScore: 3,
            confidence: .high,
            explanation: "Straightforward edit.",
            evaluatedByModel: "gemini-3.8-flash-medium",
            latencySeconds: 1.2
        )
        let snap = PromptSnapshot(host: .codex, promptText: "Change port", currentModelID: "gpt-6.2-sol", currentEffort: "high")
        coordinator.showRecommendationResult(rec, snapshot: snap, anchor: nil)
        XCTAssertEqual(coordinator.activeMode, .recommendation)
        XCTAssertTrue(coordinator.isVisible)
        coordinator.markRecommendationApplied(success: true)

        let opt = PromptOptimizationResult(
            optimizedPrompt: "Change the HTTP port in config.yaml from 8080 to 8099.",
            changesSummary: ["Specified file and port values"],
            originalPrompt: "Change port",
            optimizedByModel: "gemini-4-neon-xhigh",
            latencySeconds: 3.1
        )
        coordinator.showOptimizationResult(opt, snapshot: snap, anchor: nil)
        XCTAssertEqual(coordinator.activeMode, .optimization)
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.primaryActionButtonTitleForTesting, "Apply to Codex")

        let claudeSnap = PromptSnapshot(host: .claudeDesktop, promptText: "Change port", currentModelID: "claude-sonnet-5-5", currentEffort: "xhigh")
        coordinator.showOptimizationResult(opt, snapshot: claudeSnap, anchor: nil)
        XCTAssertEqual(coordinator.activeMode, .optimization)
        XCTAssertEqual(coordinator.primaryActionButtonTitleForTesting, "Apply to Claude Code")

        let agSnap = PromptSnapshot(host: .antigravityIDE, promptText: "Change port", currentModelID: "ag-orchestrator-neon", currentEffort: "auto")
        coordinator.showOptimizationResult(opt, snapshot: agSnap, anchor: nil)
        XCTAssertEqual(coordinator.activeMode, .optimization)
        XCTAssertEqual(coordinator.primaryActionButtonTitleForTesting, "Apply to Antigravity IDE")

        let appSnap = PromptSnapshot(host: .antigravity, promptText: "Change port")
        coordinator.showOptimizationResult(opt, snapshot: appSnap, anchor: nil)
        XCTAssertEqual(coordinator.primaryActionButtonTitleForTesting, "Apply to Antigravity", "the standalone app keeps the plain name")

        let zcodeSnap = PromptSnapshot(host: .zcode, promptText: "Change port")
        coordinator.showOptimizationResult(opt, snapshot: zcodeSnap, anchor: nil)
        XCTAssertEqual(coordinator.primaryActionButtonTitleForTesting, "Apply to zCode")

        coordinator.close()
        XCTAssertFalse(coordinator.isVisible)
        XCTAssertNil(coordinator.activeMode)
    }

    func testBestMatchingModelIDHandlesRetiredFlashAndEffortFallback() {
        let liveAgyModels = [
            "gemini-4-neon-high",
            "gemini-4-neon-xhigh",
            "gemini-4-neon-medium",
            "gemini-4-neon-low",
            "gemini-4-carbon-medium",
            "gemini-4-carbon-high",
            "gemini-4-carbon-low",
            "gemini-4-hydrogen-high",
            "gemini-4-hydrogen-xhigh",
            "gemini-4-hydrogen-medium",
            "gemini-4-hydrogen-low",
            "gemini-pro-orchestrator-neon",
            "gemini-pro-orchestrator",
            "gemini-pro-orchestrator-argon",
            "claude-opus-5-5-low",
            "claude-opus-5-5-medium",
            "claude-opus-5-5-high",
            "claude-sonnet-5-5-low",
            "claude-sonnet-5-5-medium",
            "claude-sonnet-5-5-high",
        ]

        XCTAssertEqual(
            GeminiClient.bestMatchingModelID(requested: "gemini-3.8-flash-high", available: liveAgyModels),
            "gemini-4-hydrogen-high"
        )
        XCTAssertEqual(
            GeminiClient.bestMatchingModelID(requested: "gemini-3.8-flash-xhigh", available: liveAgyModels, preferredReasoning: .xhigh),
            "gemini-4-hydrogen-xhigh"
        )
        XCTAssertEqual(
            GeminiClient.bestMatchingModelID(requested: "gemini-4-argon-low", available: liveAgyModels),
            "gemini-4-hydrogen-low"
        )
        XCTAssertEqual(
            GeminiClient.bestMatchingModelID(requested: "gemini-4-carbon-xhigh", available: liveAgyModels, preferredReasoning: .xhigh),
            "gemini-4-carbon-high"
        )
        XCTAssertEqual(
            GeminiClient.bestMatchingModelID(requested: "gemini-4-hydrogen", available: liveAgyModels, preferredReasoning: .xhigh),
            "gemini-4-hydrogen-xhigh"
        )

        // Future-proof fallback: if Gemini 4 Hydrogen is later retired in favor of a new generation, pick a valid Gemini model instead of nil.
        let futureModels = ["gemini-5-helium-low", "gemini-5-helium-high", "claude-sonnet-6-0-high"]
        XCTAssertEqual(
            GeminiClient.bestMatchingModelID(requested: "gemini-4-hydrogen-xhigh", available: futureModels, preferredReasoning: .xhigh),
            "gemini-5-helium-high"
        )
    }

    func testFilterRetiredAntigravityModelsStripsDeadFlashAndArgonFromProxies() {
        let raw = [
            "gemini-3.8-flash",
            "gemini-3.8-flash-high",
            "gemini-4-argon-medium",
            "gemini-4-hydrogen-xhigh",
            "gemini-4-hydrogen-xhigh:strict",
            "gemini-4-neon-high",
            "gemini-2.5-flash",
        ]
        XCTAssertEqual(
            GeminiClient.filterDiscoveredGeminiModels(raw),
            ["gemini-4-hydrogen-xhigh", "gemini-4-neon-high", "gemini-2.5-flash"]
        )
        XCTAssertFalse(GeminiClient.proxySupportsModel("gemini-3.8-flash-high", offered: raw))
        XCTAssertTrue(GeminiClient.proxySupportsModel("gemini-4-hydrogen-xhigh", offered: raw))
    }

    func testGeminiClientMapToGoogleAPIModelIDMapsHydrogenToFlash() {
        XCTAssertEqual(GeminiClient.mapToGoogleAPIModelID("gemini-4-hydrogen-xhigh"), "gemini-2.5-flash")
        XCTAssertEqual(GeminiClient.mapToGoogleAPIModelID("gemini-4-hydrogen-low"), "gemini-2.5-flash")
        XCTAssertEqual(GeminiClient.mapToGoogleAPIModelID("gemini-4-argon-medium"), "gemini-2.5-flash")
        XCTAssertEqual(GeminiClient.mapToGoogleAPIModelID("gemini-4-carbon-high"), "gemini-2.5-pro")
    }

    func testAdvisorServiceOptimizePromptForwardsSelectedVisionImages() {
        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let jpegData = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let composerImage = PromptAttachment(kind: .image, source: .composer, label: "composer.png", mimeType: "image/png", imageData: pngData)
        let chatImage = PromptAttachment(kind: .image, source: .conversation, label: "chat.jpg", mimeType: "image/jpeg", imageData: jpegData)
        let fileChip = PromptAttachment(kind: .file, source: .composer, label: "Package.swift")

        let client = MockGeminiClient(result: .success(GeminiCompletionResponse(
            text: #"{"optimized_prompt":"Updated prompt","changes_summary":["Clarified"]}"#,
            modelUsed: "gemini-4-neon-xhigh",
            transportUsed: "MockAgy",
            latencySeconds: 0.3
        )))
        let service = AdvisorService(client: client)

        let nonVisualExp = expectation(description: "non-visual-opt")
        let nonVisualSnap = PromptSnapshot(
            host: .antigravityIDE,
            promptText: "Refactor retryHandler()",
            attachments: [composerImage, chatImage, fileChip]
        )
        service.optimizePrompt(for: nonVisualSnap) { _ in nonVisualExp.fulfill() }
        wait(for: [nonVisualExp], timeout: 2.0)
        XCTAssertEqual(client.lastRequest?.images, [composerImage])

        let visualExp = expectation(description: "visual-opt")
        let visualSnap = PromptSnapshot(
            host: .antigravityIDE,
            promptText: "Fix the layout issue shown in the screenshot above",
            attachments: [composerImage, chatImage, fileChip]
        )
        service.optimizePrompt(for: visualSnap) { _ in visualExp.fulfill() }
        wait(for: [visualExp], timeout: 2.0)
        XCTAssertEqual(client.lastRequest?.images, [composerImage, chatImage])
    }

    func testMultimodalPayloadsForOpenAIAnthropicGeminiAPIAndAgyACP() throws {
        let pngData = Data([0x89, 0x50, 0x4E, 0x47])
        let img = PromptAttachment(kind: .image, source: .composer, label: "shot.png", mimeType: "image/png", imageData: pngData)
        let config = GeminiTaskConfiguration.defaultOptimization

        let textOnlyReq = GeminiCompletionRequest(systemPrompt: "sys", userPrompt: "usr", configuration: config)
        let textOnlyOpenAI = GeminiClient.openAIChatPayload(request: textOnlyReq, modelID: "gpt-4.1")
        let textMessages = try XCTUnwrap(textOnlyOpenAI["messages"] as? [[String: Any]])
        XCTAssertEqual(textMessages[1]["content"] as? String, "usr")

        let mmReq = GeminiCompletionRequest(systemPrompt: "sys", userPrompt: "usr", configuration: config, images: [img])

        let openAI = GeminiClient.openAIChatPayload(request: mmReq, modelID: "gpt-4.1")
        let openAIMsgs = try XCTUnwrap(openAI["messages"] as? [[String: Any]])
        let openAIUserParts = try XCTUnwrap(openAIMsgs[1]["content"] as? [[String: Any]])
        XCTAssertEqual(openAIUserParts.count, 2)
        XCTAssertEqual(openAIUserParts[0]["type"] as? String, "text")
        XCTAssertEqual(openAIUserParts[1]["type"] as? String, "image_url")

        let anthropic = GeminiClient.anthropicMessagesPayload(request: mmReq, modelID: "claude-sonnet-4-6")
        let anthropicMsgs = try XCTUnwrap(anthropic["messages"] as? [[String: Any]])
        let anthropicParts = try XCTUnwrap(anthropicMsgs[0]["content"] as? [[String: Any]])
        XCTAssertEqual(anthropicParts.count, 2)
        XCTAssertEqual(anthropicParts[0]["type"] as? String, "image")
        XCTAssertEqual(anthropicParts[1]["type"] as? String, "text")

        let geminiAPI = GeminiClient.geminiAPIPayload(request: mmReq)
        let contents = try XCTUnwrap(geminiAPI["contents"] as? [[String: Any]])
        let parts = try XCTUnwrap(contents[0]["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.count, 2)
        XCTAssertNotNil(parts[1]["inlineData"])

        let acpBlocks = GeminiClient.agyACPPromptBlocks(combinedPrompt: "sys + usr", images: [img])
        XCTAssertEqual(acpBlocks.count, 2)
        XCTAssertEqual(acpBlocks[0]["type"] as? String, "text")
        XCTAssertEqual(acpBlocks[1]["type"] as? String, "image")
        XCTAssertEqual(acpBlocks[1]["mimeType"] as? String, "image/png")
        XCTAssertEqual(acpBlocks[1]["data"] as? String, pngData.base64EncodedString())
    }

    @MainActor func testAdvisorPopoverShowsAttachmentAndContextMetadata() {
        _ = NSApplication.shared
        let coordinator = AdvisorPopoverCoordinator()
        defer { coordinator.close() }

        let img = PromptAttachment(kind: .image, source: .composer, label: "shot.png", mimeType: "image/png", imageData: Data([0x89, 0x50, 0x4E, 0x47]))
        let snap = PromptSnapshot(
            host: .antigravityIDE,
            promptText: "Fix screenshot",
            conversationContext: "Earlier trace",
            workspaceContext: "Workspace: Demo",
            attachments: [img]
        )
        let opt = PromptOptimizationResult(
            optimizedPrompt: "Inspect the attached UI screenshot and fix the button alignment.",
            changesSummary: ["Grounded against attached screenshot"],
            originalPrompt: "Fix screenshot",
            optimizedByModel: "gemini-4-neon-xhigh",
            latencySeconds: 2.1
        )
        coordinator.showOptimizationResult(opt, snapshot: snap, anchor: nil)
        let meta = coordinator.metaLabelTextForTesting ?? ""
        XCTAssertTrue(meta.contains("1 image"))
        XCTAssertTrue(meta.contains("Chat context"))
    }
}
