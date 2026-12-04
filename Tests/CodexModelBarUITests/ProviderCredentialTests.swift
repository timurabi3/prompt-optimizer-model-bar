import AppKit
import XCTest
@testable import CodexModelBar
import CodexModelBarCore

final class ProviderCredentialTests: XCTestCase {
    @MainActor func testSwitchingProviderDoesNotReuseCustomEndpoint() {
        _ = NSApplication.shared
        let controller = AdvisorSettingsWindowController(
            geminiClient: GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { nil }),
            keyReader: { _ in nil }, keyWriter: { _, _ in true }, keyDeleter: { _ in true })
        defer { controller.window?.close() }
        controller.selectProviderForTesting(.customOpenAI, section: .evaluation)
        controller.setEndpointForTesting("https://example.invalid/v1", section: .evaluation)
        controller.selectProviderForTesting(.deepseek, section: .evaluation)
        XCTAssertEqual(controller.currentEvaluationConfigForTesting.endpointURL, AdvisorProvider.deepseek.defaultEndpoint)
    }
    @MainActor func testSettingsAreScrollableWithinScreen() throws {
        _ = NSApplication.shared
        let controller = AdvisorSettingsWindowController(
            geminiClient: GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { nil }),
            keyReader: { _ in nil }, keyWriter: { _, _ in true }, keyDeleter: { _ in true })
        defer { controller.window?.close() }
        let window = try XCTUnwrap(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(window.contentView?.subviews.first as? NSScrollView)
        XCTAssertTrue(scroll.hasVerticalScroller)
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, 400)
        if let screen = NSScreen.main { XCTAssertLessThanOrEqual(window.frame.height, screen.visibleFrame.height) }
    }
    func testDeepSeekRetiredDefaultsMigrate() {
        XCTAssertEqual(AdvisorProvider.deepseek.defaultEvalModel, "deepseek-flash")
        XCTAssertEqual(AdvisorProvider.deepseek.defaultOptModel, "deepseek-v4-pro")
        for legacy in ["deepseek-chat", "deepseek-reasoner"] {
            var config = GeminiTaskConfiguration.defaultEvaluation
            config.provider = .deepseek
            config.model = legacy
            XCTAssertEqual(GeminiModelAliases.migrateConfiguration(config).config.model, "deepseek-flash")
        }
    }
    @MainActor func testEveryProviderHasCorrectSectionCredentialAction() {
        _ = NSApplication.shared
        var saved: [KeychainStore.Account: String] = [:]
        let controller = AdvisorSettingsWindowController(
            geminiClient: GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { nil }),
            keyReader: { saved[$0] }, keyWriter: { value, account in saved[account] = value; return true },
            keyDeleter: { saved.removeValue(forKey: $0); return true })
        defer { controller.window?.close() }
        for section in [AdvisorSettingsWindowController.TaskSection.evaluation, .optimization] {
            for provider in AdvisorProvider.allCases {
                controller.selectProviderForTesting(provider, section: section)
                XCTAssertEqual(controller.keyActionEnabledForTesting(section: section), provider != .ollama)
                if let account = KeychainStore.account(for: provider) {
                    XCTAssertTrue(controller.saveSectionKeyForTesting("example", section: section))
                    XCTAssertEqual(saved[account], "example")
                }
            }
        }
    }

    @MainActor func testFailedKeychainWriteIsReported() {
        _ = NSApplication.shared
        let controller = AdvisorSettingsWindowController(
            geminiClient: GeminiClient(credentialReader: { _ in nil }, agyPathProvider: { nil }),
            keyReader: { _ in nil }, keyWriter: { _, _ in false }, keyDeleter: { _ in false })
        defer { controller.window?.close() }
        controller.selectProviderForTesting(.deepseek, section: .evaluation)
        XCTAssertFalse(controller.saveSectionKeyForTesting("example", section: .evaluation))
    }
}

private final class ProviderRequestStub: URLProtocol {
    static var handler: ((URLRequest) -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let (status, data) = Self.handler?(request), let url = request.url else { return }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension ProviderCredentialTests {
    func testProviderRequestsUseExpectedCredentialAndProtocol() {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [ProviderRequestStub.self]
        let session = URLSession(configuration: sessionConfig)
        defer { session.invalidateAndCancel(); ProviderRequestStub.handler = nil }
        for provider in AdvisorProvider.allCases {
            let expectation = expectation(description: provider.rawValue)
            ProviderRequestStub.handler = { request in
                XCTAssertEqual(request.httpMethod, "POST")
                switch provider {
                case .gemini:
                    XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "fixture-key")
                    return (200, Data(#"{"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}"#.utf8))
                case .anthropic:
                    XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture-key")
                    XCTAssertTrue(request.url!.path.hasSuffix("/messages"))
                    return (200, Data(#"{"content":[{"type":"text","text":"ok"}]}"#.utf8))
                default:
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), provider == .ollama ? nil : "Bearer fixture-key")
                    XCTAssertTrue(request.url!.path.hasSuffix("/chat/completions"))
                    return (200, Data(#"{"choices":[{"message":{"content":"ok"}}]}"#.utf8))
                }
            }
            let client = GeminiClient(session: session, credentialReader: { _ in "fixture-key" }, agyPathProvider: { nil })
            let config = GeminiTaskConfiguration(provider: provider, transport: provider == .gemini ? .geminiAPI : .auto, model: provider.defaultEvalModel, reasoningLevel: .medium, endpointURL: provider.defaultEndpoint, timeoutSeconds: 10)
            let request = GeminiCompletionRequest(systemPrompt: "test", userPrompt: "test", configuration: config, temperature: 0, expectJSON: false)
            _ = client.complete(request) { result in
                switch result {
                case .success(let response): XCTAssertEqual(response.text, "ok")
                case .failure(let error): XCTFail("\(provider.rawValue): \(error)")
                }
                expectation.fulfill()
            }
            wait(for: [expectation], timeout: 15)
        }
    }
}
