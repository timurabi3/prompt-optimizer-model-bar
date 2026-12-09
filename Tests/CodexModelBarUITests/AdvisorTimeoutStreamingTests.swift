import AppKit
import XCTest
@testable import CodexModelBar
import CodexModelBarCore

final class AdvisorTimeoutStreamingTests: XCTestCase {
    private let trackedKeys = [
        "advisor.evaluationConfig.v1",
        "advisor.optimizationConfig.v1",
        "advisor.agyBinaryPath.v1",
        "advisor.includeConversationContext.v1",
        "advisor.promptBarDisabledHosts.v1",
    ]
    private var savedDefaults: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        for key in trackedKeys {
            if let existing = UserDefaults.standard.object(forKey: key) {
                savedDefaults[key] = existing
            }
        }
    }

    override func tearDown() {
        for key in trackedKeys {
            if let prior = savedDefaults[key] {
                UserDefaults.standard.set(prior, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        savedDefaults.removeAll()
        super.tearDown()
    }

    private func makeFakeAgyClient(scriptBody: String) throws -> GeminiClient {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-stream-timeout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

        let fakeAgy = directory.appendingPathComponent("agy")
        try scriptBody.write(to: fakeAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgy.path)

        let client = GeminiClient(
            credentialReader: { _ in nil },
            agyPathProvider: { fakeAgy.path }
        )
        addTeardownBlock { client.shutdown() }
        return client
    }

    func testActiveThoughtStreamExtendsAgyPromptPastInitialTimeout() throws {
        // Initial timeout is 1.2s, but the fake backend emits a thought chunk every 0.25s for 2.0s
        // before emitting the final JSON answer. Active streaming must prevent a premature timeout.
        let client = try makeFakeAgyClient(scriptBody: #"""
        #!/usr/bin/env python3
        import json, sys, time

        def send(message):
            sys.stdout.write(json.dumps(message) + "\n")
            sys.stdout.flush()

        for line in sys.stdin:
            message = json.loads(line)
            method = message.get("method")
            if method == "session/new":
                send({"jsonrpc": "2.0", "id": message["id"], "result": {"sessionId": "s1"}})
            elif method == "session/prompt":
                for _ in range(8):
                    time.sleep(0.25)
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1",
                          "update": {"sessionUpdate": "agent_thought_chunk",
                                     "content": {"type": "text", "text": "thinking"}}}})
                send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1",
                      "update": {"sessionUpdate": "agent_message_chunk",
                                 "content": {"type": "text", "text": "{\"optimized_prompt\":\"done\"}"}}}})
                send({"jsonrpc": "2.0", "id": message["id"], "result": {"stopReason": "end_turn"}})
            elif "id" in message:
                send({"jsonrpc": "2.0", "id": message["id"], "result": {}})
        """#)

        let finished = expectation(description: "streaming-completion")
        var outcome: Result<GeminiCompletionResponse, Error>?
        _ = client.complete(GeminiCompletionRequest(
            systemPrompt: "sys",
            userPrompt: "usr",
            configuration: GeminiTaskConfiguration(
                provider: .gemini,
                transport: .agyACP,
                model: "gemini-pro-orchestrator",
                reasoningLevel: .medium,
                endpointURL: "",
                timeoutSeconds: 1.2
            )
        )) { result in
            outcome = result
            finished.fulfill()
        }
        wait(for: [finished], timeout: 6)

        let response = try XCTUnwrap(outcome).get()
        XCTAssertEqual(response.text, #"{"optimized_prompt":"done"}"#)
        XCTAssertGreaterThanOrEqual(response.latencySeconds, 1.8)
    }

    func testSilentStalledAgyPromptTimesOutPromptly() throws {
        // Fake backend emits zero chunks and sleeps 5s; must time out around 1.2s.
        let client = try makeFakeAgyClient(scriptBody: #"""
        #!/usr/bin/env python3
        import json, sys, time

        def send(message):
            sys.stdout.write(json.dumps(message) + "\n")
            sys.stdout.flush()

        for line in sys.stdin:
            message = json.loads(line)
            method = message.get("method")
            if method == "session/new":
                send({"jsonrpc": "2.0", "id": message["id"], "result": {"sessionId": "s1"}})
            elif method == "session/prompt":
                time.sleep(5.0)
                if "id" in message:
                    send({"jsonrpc": "2.0", "id": message["id"], "result": {"stopReason": "end_turn"}})
            elif "id" in message:
                send({"jsonrpc": "2.0", "id": message["id"], "result": {}})
        """#)

        let finished = expectation(description: "stalled-timeout")
        var outcome: Result<GeminiCompletionResponse, Error>?
        _ = client.complete(GeminiCompletionRequest(
            systemPrompt: "sys",
            userPrompt: "usr",
            configuration: GeminiTaskConfiguration(
                provider: .gemini,
                transport: .agyACP,
                model: "gemini-pro-orchestrator",
                reasoningLevel: .medium,
                endpointURL: "",
                timeoutSeconds: 1.2
            )
        )) { result in
            outcome = result
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)

        guard case .failure(let error) = try XCTUnwrap(outcome),
              case GeminiClientError.timeout = error else {
            return XCTFail("Expected GeminiClientError.timeout for silent stalled session, got \(String(describing: outcome))")
        }
    }

    @MainActor func testSettingsAutoBumpsTimeoutForOrchestratorAndDisablesEffortControl() {
        _ = NSApplication.shared
        AdvisorPreferences.resetDefaults()
        let controller = AdvisorSettingsWindowController(
            geminiClient: GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { nil }),
            keyReader: { _ in nil },
            keyWriter: { _, _ in true },
            keyDeleter: { _ in true }
        )
        defer { controller.window?.close() }

        XCTAssertEqual(controller.currentEvaluationConfigForTesting.timeoutSeconds, 45)
        XCTAssertTrue(controller.isEffortEnabledForTesting(section: .evaluation))

        controller.selectModelForTesting("gemini-pro-orchestrator", section: .evaluation)
        XCTAssertFalse(controller.isEffortEnabledForTesting(section: .evaluation))
        XCTAssertEqual(controller.currentEvaluationConfigForTesting.timeoutSeconds, 120)

        controller.selectTimeoutForTesting(240, section: .evaluation)
        controller.saveForTesting()

        XCTAssertEqual(AdvisorPreferences.evaluationConfig.model, "gemini-pro-orchestrator")
        XCTAssertEqual(AdvisorPreferences.evaluationConfig.timeoutSeconds, 240)

        let reopened = AdvisorSettingsWindowController(
            geminiClient: GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { nil }),
            keyReader: { _ in nil },
            keyWriter: { _, _ in true },
            keyDeleter: { _ in true }
        )
        defer { reopened.window?.close() }
        XCTAssertEqual(reopened.currentEvaluationConfigForTesting.timeoutSeconds, 240)
        XCTAssertFalse(reopened.isEffortEnabledForTesting(section: .evaluation))
    }

    func testLiveOrchestratorRecommendationCompletesWithout45sTimeout() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["CODEX_MODEL_BAR_LIVE_E2E"] == "1",
            "Set CODEX_MODEL_BAR_LIVE_E2E=1 to run live gemini-pro-orchestrator smoke check."
        )
        _ = NSApplication.shared

        let service = AdvisorService()
        defer { service.shutdown() }

        let models = ModelKnowledgeBase.antigravityCatalogModels(overrideURL: nil)
        let snapshot = PromptSnapshot(
            host: .antigravityIDE,
            promptText: "Fix the typo 'teh' -> 'the' in README.md.",
            currentModelID: "ag-gemini-4-carbon",
            currentEffort: "medium"
        )
        // Intentionally pass legacy timeoutSeconds: 45 to verify AdvisorService raises it to the orchestrator floor
        // and streams to completion without hitting a 45s timeout.
        let legacyConfig = GeminiTaskConfiguration(
            provider: .gemini,
            transport: .auto,
            model: "gemini-pro-orchestrator",
            reasoningLevel: .medium,
            endpointURL: "http://127.0.0.1:8099/v1",
            timeoutSeconds: 45
        )

        let finished = expectation(description: "live-orchestrator-rec")
        var outcome: Result<ModelRecommendation, Error>?
        _ = service.recommendModel(for: snapshot, liveModels: models, configuration: legacyConfig) { result in
            outcome = result
            finished.fulfill()
        }
        wait(for: [finished], timeout: 180)

        let rec = try XCTUnwrap(outcome).get()
        XCTAssertFalse(rec.recommendedModelID.isEmpty)
        XCTAssertFalse(rec.explanation.isEmpty)
        print("[LIVE-ORCH-REC] model=\(rec.recommendedModelID) effort=\(rec.reasoningEffort) by=\(rec.evaluatedByModel) latency=\(String(format: "%.2f", rec.latencySeconds))s")
    }
}
