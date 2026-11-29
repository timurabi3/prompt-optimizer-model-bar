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
        XCTAssertEqual(client.lastRequest?.configuration.resolvedModelID, "gemini-3.8-flash-medium")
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

        var lastDirect: pid_t?
        snapshot.updateForeground(pid: 777, isCompanion: false, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .claudeDesktop)
        XCTAssertTrue(snapshot.claudeIsFrontmost)
        XCTAssertTrue(snapshot.shouldShowToolbar)

        // Accessory popover taking temporary focus keeps Claude bar active.
        snapshot.updateForeground(pid: 999, isCompanion: true, lastDirectApplicationPID: &lastDirect)
        XCTAssertEqual(snapshot.activeHost, .claudeDesktop)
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

        let openAIResponse = Data(#"{"choices":[{"message":{"content":"{\"ok\":true}"}}]}"#.utf8)
        XCTAssertEqual(try GeminiClient.parseOpenAIChatCompletion(data: openAIResponse), "{\"ok\":true}")

        let geminiResponse = Data(#"{"candidates":[{"content":{"parts":[{"text":"{\"ok\":true}"}]}}]}"#.utf8)
        XCTAssertEqual(try GeminiClient.parseGeminiGenerateContent(data: geminiResponse), "{\"ok\":true}")
    }

    @MainActor func testAdvisorPopoverCoordinatorLifecycleStates() {
        _ = NSApplication.shared
        let coordinator = AdvisorPopoverCoordinator()
        defer { coordinator.close() }

        coordinator.showRecommendationLoading(anchor: nil, host: .codex, modelName: "gemini-3.8-flash-medium")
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

        coordinator.close()
        XCTAssertFalse(coordinator.isVisible)
        XCTAssertNil(coordinator.activeMode)
    }
}
