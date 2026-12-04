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

    func testTokenReplaysEveryEarlierEventToALateSubscriber() {
        let token = GeminiRequestToken()
        let recorder = ProgressRecorder()
        token.report(.connecting(launchingBackend: false))
        token.report(.connecting(launchingBackend: true))
        token.report(.sent)

        token.setProgressHandler(recorder.record)
        token.report(.thought)

        XCTAssertEqual(recorder.events, [
            .connecting(launchingBackend: false), .connecting(launchingBackend: true), .sent, .thought,
        ])
    }

    func testCancelledTokenStopsReportingProgress() {
        let token = GeminiRequestToken()
        let recorder = ProgressRecorder()
        token.setProgressHandler(recorder.record)
        token.report(.connecting(launchingBackend: false))

        token.cancel()
        token.report(.sent)

        XCTAssertEqual(recorder.events, [.connecting(launchingBackend: false)])
    }

    func testAgyTransportReportsItsColdStartReasoningAndEveryAnswerChunk() throws {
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

        func run() -> (answer: String?, events: [AdvisorProgressEvent]) {
            let recorder = ProgressRecorder()
            let finished = expectation(description: "agy completion")
            var answer: String?
            let token = client.complete(request(provider: .gemini, transport: .agyACP, endpoint: "")) { result in
                answer = try? result.get().text
                finished.fulfill()
            }
            token.setProgressHandler(recorder.record)
            wait(for: [finished], timeout: 15)
            return (answer, recorder.events)
        }

        let cold = run()
        XCTAssertEqual(cold.answer, #"{"a":1}"#, "reasoning chunks must not leak into the answer")
        XCTAssertEqual(cold.events, [
            .connecting(launchingBackend: false),
            .connecting(launchingBackend: true),
            .sent,
            .thought,
            .answer(characters: 5),
            .answer(characters: 7),
        ])

        let warm = run()
        XCTAssertEqual(warm.events, [
            .connecting(launchingBackend: false), .sent, .thought, .answer(characters: 5), .answer(characters: 7),
        ])
    }

    func testHTTPTransportReportsWhenTheRequestIsSent() {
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

        XCTAssertEqual(recorder.events, [.connecting(launchingBackend: false), .sent])
    }
}
