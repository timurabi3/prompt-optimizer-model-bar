import XCTest
@testable import CodexModelBar
import CodexModelBarCore

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AdvisorProgressEvent] = []

    var events: [AdvisorProgressEvent] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func record(_ event: AdvisorProgressEvent) {
        lock.lock()
        recorded.append(event)
        lock.unlock()
    }
}

/// Answers every request with a minimal chat completion after a short delay.
private final class SlowChatURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Thread.sleep(forTimeInterval: 0.2)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"choices":[{"message":{"content":"{}"}}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class AdvisorProgressReportingTests: XCTestCase {
    private func request(provider: AdvisorProvider, transport: GeminiTransportKind, endpoint: String) -> GeminiCompletionRequest {
        GeminiCompletionRequest(
            systemPrompt: "system",
            userPrompt: "user",
            configuration: GeminiTaskConfiguration(
                provider: provider,
                transport: transport,
                model: "test-model",
                reasoningLevel: .medium,
                endpointURL: endpoint,
                timeoutSeconds: 20
            )
        )
    }

    func testTokenReplaysOnlyTheLatestProgressToALateSubscriber() {
        let token = GeminiRequestToken()
        let recorder = ProgressRecorder()
        token.report(AdvisorProgressEvent(stage: .connecting))
        token.report(AdvisorProgressEvent(stage: .waiting))

        token.setProgressHandler(recorder.record)
        token.report(AdvisorProgressEvent(stage: .thinking))

        XCTAssertEqual(recorder.events.map(\.stage), [.waiting, .thinking])
    }

    func testCancelledTokenStopsReportingProgress() {
        let token = GeminiRequestToken()
        let recorder = ProgressRecorder()
        token.setProgressHandler(recorder.record)
        token.report(AdvisorProgressEvent(stage: .connecting))

        token.cancel()
        token.report(AdvisorProgressEvent(stage: .waiting))

        XCTAssertEqual(recorder.events.map(\.stage), [.connecting])
    }

    func testAgyTransportReportsConnectingThinkingAndEveryAnswerChunk() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("advisor-progress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fakeAgy = directory.appendingPathComponent("agy")
        try #"""
        #!/usr/bin/env python3
        import json, sys, time

        def send(message):
            sys.stdout.write(json.dumps(message) + "\n")
            sys.stdout.flush()

        def update(kind, text):
            time.sleep(0.05)
            send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1",
                  "update": {"sessionUpdate": kind, "content": {"type": "text", "text": text}}}})

        for line in sys.stdin:
            message = json.loads(line)
            method = message.get("method")
            if method == "initialize":
                time.sleep(0.2)
            if method == "session/prompt":
                update("agent_thought_chunk", "private reasoning")
                update("agent_message_chunk", '{"a":')
                update("agent_message_chunk", "1}")
            if "id" in message:
                result = {"sessionId": "s1"} if method == "session/new" else {}
                send({"jsonrpc": "2.0", "id": message["id"], "result": result})
        """#.write(to: fakeAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgy.path)

        let client = GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { fakeAgy.path })
        defer { client.shutdown() }
        let recorder = ProgressRecorder()
        let finished = expectation(description: "agy completion")
        var answer: String?

        let token = client.complete(request(provider: .gemini, transport: .agyACP, endpoint: "")) { result in
            answer = try? result.get().text
            finished.fulfill()
        }
        token.setProgressHandler(recorder.record)
        wait(for: [finished], timeout: 15)

        XCTAssertEqual(answer, #"{"a":1}"#, "Reasoning chunks must not leak into the answer")
        XCTAssertEqual(recorder.events, [
            AdvisorProgressEvent(stage: .connecting),
            AdvisorProgressEvent(stage: .waiting),
            AdvisorProgressEvent(stage: .thinking),
            AdvisorProgressEvent(stage: .receiving, receivedCharacters: 5),
            AdvisorProgressEvent(stage: .receiving, receivedCharacters: 7),
        ])
    }

    func testHTTPTransportReportsThatItIsWaitingForTheModel() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SlowChatURLProtocol.self]
        let client = GeminiClient(session: URLSession(configuration: configuration), credentialReader: { _ in nil })
        let recorder = ProgressRecorder()
        let finished = expectation(description: "http completion")

        let token = client.complete(request(provider: .ollama, transport: .openAICompatible, endpoint: "http://127.0.0.1:1/v1")) { _ in
            finished.fulfill()
        }
        token.setProgressHandler(recorder.record)
        wait(for: [finished], timeout: 10)

        let stages = recorder.events.map(\.stage)
        XCTAssertEqual(stages.last, .waiting)
        XCTAssertEqual(stages, stages.sorted())
    }
}
