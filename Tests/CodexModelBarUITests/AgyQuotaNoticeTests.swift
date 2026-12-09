import XCTest
@testable import CodexModelBar
import CodexModelBarCore

/// Stands in for the two local proxies of the auto route: `:8099` serves only an older model,
/// `:18094` serves whatever `tunnelModels` lists and answers with a valid optimization.
private final class QuotaProxyURLProtocol: URLProtocol {
    static var tunnelModels: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let body: Data
        if url.path.hasSuffix("/models") {
            let ids = url.port == 18094 ? Self.tunnelModels : ["gemini-3.8-flash"]
            body = try! JSONSerialization.data(withJSONObject: ["data": ids.map { ["id": $0] }])
        } else {
            body = Data(#"{"choices":[{"message":{"content":"{\"optimized_prompt\":\"from the tunnel\"}"}}]}"#.utf8)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class AgyQuotaNoticeTests: XCTestCase {
    /// Captured from `agy acp` 1.5.24: sent as answer text, and the turn ends with `end_turn`.
    private let quotaReply = "\n⚠ Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 64h22m27s.\n"

    /// Runs one auto-routed request against a fake `agy` that always answers `agyReply`.
    private func complete(
        agyReply: String,
        tunnelModels: [String]
    ) throws -> Result<GeminiCompletionResponse, Error> {
        QuotaProxyURLProtocol.tunnelModels = tunnelModels

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-quota-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try agyReply.write(to: directory.appendingPathComponent("reply.txt"), atomically: true, encoding: .utf8)
        let fakeAgy = directory.appendingPathComponent("agy")
        try #"""
        #!/usr/bin/env python3
        import json, os, sys

        here = os.path.dirname(os.path.abspath(__file__))
        reply = open(os.path.join(here, "reply.txt"), encoding="utf-8").read()

        def send(message):
            sys.stdout.write(json.dumps(message) + "\n")
            sys.stdout.flush()

        for line in sys.stdin:
            message = json.loads(line)
            method = message.get("method")
            if method == "session/prompt":
                send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1",
                      "update": {"sessionUpdate": "agent_message_chunk",
                                 "content": {"type": "text", "text": reply}}}})
            if "id" in message:
                result = {"sessionId": "s1"} if method == "session/new" else {"stopReason": "end_turn"}
                send({"jsonrpc": "2.0", "id": message["id"], "result": result})
        """#.write(to: fakeAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgy.path)

        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [QuotaProxyURLProtocol.self]
        let client = GeminiClient(
            session: URLSession(configuration: session),
            credentialReader: { _ in nil },
            agyPathProvider: { fakeAgy.path }
        )
        addTeardownBlock { client.shutdown() }

        let finished = expectation(description: "completion")
        var outcome: Result<GeminiCompletionResponse, Error>?
        _ = client.complete(GeminiCompletionRequest(
            systemPrompt: "system",
            userPrompt: "user",
            configuration: GeminiTaskConfiguration(
                provider: .gemini,
                transport: .auto,
                model: "gemini-4-hydrogen",
                reasoningLevel: .xhigh,
                endpointURL: "http://127.0.0.1:8099/v1",
                timeoutSeconds: 20
            )
        )) { result in
            outcome = result
            finished.fulfill()
        }
        wait(for: [finished], timeout: 15)
        return try XCTUnwrap(outcome)
    }

    func testQuotaNoticeFromAgyFallsBackToTheProxyThatServesTheModel() throws {
        let response = try complete(agyReply: quotaReply, tunnelModels: ["gemini-4-hydrogen-xhigh"]).get()

        XCTAssertEqual(response.text, #"{"optimized_prompt":"from the tunnel"}"#)
        XCTAssertEqual(response.transportUsed, "Proxy (127.0.0.1:18094)")
    }

    func testQuotaNoticeIsReportedAsTheErrorWhenNoOtherRouteExists() throws {
        let outcome = try complete(agyReply: quotaReply, tunnelModels: [])

        guard case .failure(let error) = outcome else {
            return XCTFail("a quota notice must not count as an answer: \(outcome)")
        }
        XCTAssertEqual(
            error.localizedDescription,
            "Antigravity CLI: Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 64h22m27s."
        )
    }

    func testNoticeLosesItsWarningSignInEitherForm() {
        XCTAssertEqual(GeminiClient.agyFailureNotice(in: "⚠️ Model is overloaded."), "Model is overloaded.")
        XCTAssertNil(GeminiClient.agyFailureNotice(in: "Sure, here is the improved prompt."))
        XCTAssertNil(GeminiClient.agyFailureNotice(in: ""))
    }

    func testAnswerThatContainsAWarningSignIsStillAnAnswer() throws {
        for reply in [
            #"{"optimized_prompt":"⚠ keep this warning in the prompt"}"#,
            "⚠ Note before the answer\n{\"optimized_prompt\":\"x\"}",
        ] {
            let response = try complete(agyReply: reply, tunnelModels: ["gemini-4-hydrogen-xhigh"]).get()

            XCTAssertEqual(response.text, reply)
            XCTAssertEqual(response.transportUsed, "Antigravity CLI (agy)")
        }
    }
}
