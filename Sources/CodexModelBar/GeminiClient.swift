import Foundation
import CodexModelBarCore

enum GeminiClientError: Error, LocalizedError, Equatable {
    case cancelled
    case noAuthorizedProvider(String)
    case invalidEndpoint(String)
    case transportFailed(String)
    case httpError(Int, String)
    case timeout(TimeInterval)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Request cancelled."
        case .noAuthorizedProvider(let detail):
            return "No authorized AI provider available (\(detail)). Configure a provider API key, Antigravity CLI, Ollama, or local endpoint in Advisor Settings."
        case .invalidEndpoint(let url):
            return "Invalid endpoint URL: \(url)"
        case .transportFailed(let message):
            return message
        case .httpError(let code, let message):
            return "HTTP \(code): \(message)"
        case .timeout(let seconds):
            return "AI provider request timed out after \(Int(seconds))s."
        }
    }
}

struct GeminiCompletionRequest: Equatable, Sendable {
    let systemPrompt: String
    let userPrompt: String
    let configuration: GeminiTaskConfiguration
    let temperature: Double
    let expectJSON: Bool
    let images: [PromptAttachment]

    init(
        systemPrompt: String,
        userPrompt: String,
        configuration: GeminiTaskConfiguration,
        temperature: Double = 0.15,
        expectJSON: Bool = true,
        images: [PromptAttachment] = []
    ) {
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
        self.configuration = configuration
        self.temperature = temperature
        self.expectJSON = expectJSON
        self.images = images
    }
}

struct GeminiCompletionResponse: Equatable, Sendable {
    let text: String
    let modelUsed: String
    let transportUsed: String
    let latencySeconds: Double
}

/// Thread-safe cancellation and progress handle for in-flight HTTP or `agy acp` subprocess calls.
final class GeminiRequestToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var onCancelHandler: (() -> Void)?
    private var onProgressHandler: ((AdvisorProgressEvent) -> Void)?
    private var progressLog: [AdvisorProgressEvent] = []

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func setCancelHandler(_ handler: @escaping () -> Void) {
        var shouldRunImmediately = false
        lock.lock()
        if cancelled {
            shouldRunImmediately = true
        } else {
            onCancelHandler = handler
        }
        lock.unlock()
        if shouldRunImmediately { handler() }
    }

    func cancel() {
        var handler: (() -> Void)?
        lock.lock()
        if !cancelled {
            cancelled = true
            handler = onCancelHandler
            onCancelHandler = nil
            onProgressHandler = nil
        }
        lock.unlock()
        handler?()
    }

    /// The request is already running when the caller subscribes, so earlier events are replayed first.
    /// The handler runs on whichever queue reports the event.
    func setProgressHandler(_ handler: @escaping (AdvisorProgressEvent) -> Void) {
        lock.lock()
        onProgressHandler = cancelled ? nil : handler
        let replay = cancelled ? [] : progressLog
        lock.unlock()
        replay.forEach(handler)
    }

    func report(_ event: AdvisorProgressEvent) {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        // Answer counts are cumulative, so the log keeps only the latest one in a row.
        if case .answer = event, case .answer? = progressLog.last {
            progressLog[progressLog.count - 1] = event
        } else {
            progressLog.append(event)
        }
        let handler = onProgressHandler
        lock.unlock()
        handler?(event)
    }
}

protocol GeminiCompleting: Sendable {
    @discardableResult
    func complete(
        _ request: GeminiCompletionRequest,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) -> GeminiRequestToken
    func shutdown()
}

extension GeminiCompleting {
    func shutdown() {}
}

/// Executes completions against authorized Gemini integrations:
/// 1. Local / custom OpenAI-compatible proxies (e.g. `:8099` zcode-google-proxy, `:18094` ayra-antigravity-proxy)
/// 2. Authorized Antigravity CLI ACP (`agy acp`, supporting Gemini 4 Neon XHigh & multimodal images)
/// 3. Direct Google Gemini REST API using a Keychain-stored API key
final class GeminiClient: GeminiCompleting, @unchecked Sendable {
    static let macLocalProxyEndpoints = [
        "http://127.0.0.1:8099/v1",
    ]

    static let tunnelFallbackProxyEndpoints = [
        "http://127.0.0.1:18094/v1",
    ]

    static let defaultLocalProxyEndpoints = macLocalProxyEndpoints + tunnelFallbackProxyEndpoints

    private let session: URLSession
    private let credentialReader: (KeychainStore.Account) -> String?
    private let agyPathProvider: () -> String?
    private let agyWorker = AgyACPWorker()
    private let proxyProbeCacheLock = NSLock()
    private var proxyProbeCache: [String: (models: [String], checkedAt: Date)] = [:]

    init(
        session: URLSession = .shared,
        credentialReader: @escaping (KeychainStore.Account) -> String? = KeychainStore.read,
        agyPathProvider: @escaping () -> String? = AdvisorPreferences.resolvedAgyBinaryPath
    ) {
        self.session = session
        self.credentialReader = credentialReader
        self.agyPathProvider = agyPathProvider
    }

    deinit {
        agyWorker.shutdown()
    }

    func shutdown() {
        agyWorker.shutdown()
    }

    struct BackendStatus: Sendable {
        let agyPath: String?
        let reachableProxies: [(endpoint: String, models: [String])]
        let hasAPIKey: Bool
        let discoveredGeminiModels: [String]
        let ollamaModels: [String]
        let configuredKeyProviders: [AdvisorProvider]
    }

    private func readKey(for provider: AdvisorProvider) -> String? {
        guard let account = KeychainStore.account(for: provider) else { return nil }
        if let val = credentialReader(account) {
            return val
        }
        if provider == .customOpenAI {
            return credentialReader(.proxyBearerToken)
        }
        return nil
    }

    func inspectAvailableBackends(extraEndpoints: [String] = [], completion: @escaping (BackendStatus) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let agyPath = self.agyPathProvider()
            let endpoints = Self.uniqueNormalizedEndpoints(extraEndpoints + Self.defaultLocalProxyEndpoints)
            var reachable: [(String, [String])] = []
            var modelsSet = Set<String>()
            for ep in endpoints {
                let models = self.probeProxyModelsSync(baseURL: ep, forceRefresh: true)
                if !models.isEmpty {
                    reachable.append((ep, models))
                    for m in Self.filterDiscoveredGeminiModels(models) where m.lowercased().contains("gemini") {
                        modelsSet.insert(m)
                    }
                }
            }
            if let agyPath {
                for m in Self.filterDiscoveredGeminiModels(self.listAgyModelsSync(agyPath: agyPath)) where m.lowercased().contains("gemini") {
                    modelsSet.insert(m)
                }
            }
            let ollamaModels = self.probeOllamaModelsSync(baseURL: AdvisorProvider.ollama.defaultEndpoint)
            let configuredKeys = AdvisorProvider.keyConfigurableProviders.filter { self.readKey(for: $0) != nil }
            let hasKey = configuredKeys.contains(.gemini)
            let sortedModels = modelsSet.sorted()
            DispatchQueue.main.async {
                completion(BackendStatus(
                    agyPath: agyPath,
                    reachableProxies: reachable,
                    hasAPIKey: hasKey,
                    discoveredGeminiModels: sortedModels,
                    ollamaModels: ollamaModels,
                    configuredKeyProviders: configuredKeys
                ))
            }
        }
    }

    func inspectProviderModels(
        provider: AdvisorProvider,
        endpointURL: String,
        completion: @escaping ([String]) -> Void
    ) {
        let effective = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? provider.defaultEndpoint
            : endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var discovered: [String] = []
            switch provider {
            case .gemini:
                for ep in Self.uniqueNormalizedEndpoints([effective] + Self.defaultLocalProxyEndpoints) {
                    let proxyModels = self.probeProxyModelsSync(baseURL: ep, forceRefresh: true).filter {
                        $0.lowercased().contains("gemini")
                    }
                    discovered.append(contentsOf: Self.filterDiscoveredGeminiModels(proxyModels))
                }
                if let agyPath = self.agyPathProvider() {
                    let agyModels = self.listAgyModelsSync(agyPath: agyPath).filter {
                        $0.lowercased().contains("gemini")
                    }
                    discovered.append(contentsOf: Self.filterDiscoveredGeminiModels(agyModels))
                }
            case .ollama:
                discovered.append(contentsOf: self.probeOllamaModelsSync(baseURL: effective))
                if discovered.isEmpty {
                    discovered.append(contentsOf: self.probeProxyModelsSync(baseURL: effective, forceRefresh: true, timeout: 1.5))
                }
            case .anthropic:
                if let apiKey = self.readKey(for: .anthropic) {
                    discovered.append(contentsOf: self.probeAnthropicModelsSync(baseURL: effective, apiKey: apiKey))
                }
            case .openai, .openrouter, .deepseek, .customOpenAI:
                let bearer = self.readKey(for: provider)
                if provider != .customOpenAI && bearer == nil {
                    break
                }
                discovered.append(contentsOf: self.probeProxyModelsSync(
                    baseURL: effective,
                    forceRefresh: true,
                    bearerToken: bearer,
                    timeout: 2.0
                ))
            }

            let merged = Self.uniquePreservingOrder(discovered + provider.curatedModels)
            DispatchQueue.main.async {
                completion(merged)
            }
        }
    }

    @discardableResult
    func complete(
        _ request: GeminiCompletionRequest,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) -> GeminiRequestToken {
        let token = GeminiRequestToken()
        let started = Date()
        let modelID = request.configuration.resolvedModelID
        let finishOnceLock = NSLock()
        var finished = false
        let finish: (Result<GeminiCompletionResponse, Error>) -> Void = { result in
            finishOnceLock.lock()
            let alreadyFinished = finished
            finished = true
            finishOnceLock.unlock()
            guard !alreadyFinished else { return }
            if case .failure(let err) = result, (err as? GeminiClientError) != .cancelled {
                Log.info("gemini-fail provider=\(request.configuration.provider.rawValue) model=\(modelID) latency-ms=\(Int(Date().timeIntervalSince(started) * 1000)) error=\(err.localizedDescription)")
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard !token.isCancelled else {
                finish(.failure(GeminiClientError.cancelled))
                return
            }
            token.report(.connecting(launchingBackend: false))

            switch request.configuration.provider {
            case .gemini:
                switch request.configuration.transport {
                case .openAICompatible:
                    self.runOpenAICompatible(
                        baseURL: request.configuration.effectiveEndpointURL,
                        request: request,
                        modelID: modelID,
                        started: started,
                        token: token,
                        completion: finish
                    )

                case .agyACP:
                    guard let agyPath = self.agyPathProvider() else {
                        finish(.failure(GeminiClientError.noAuthorizedProvider("agy binary not found")))
                        return
                    }
                    self.runAgyACP(
                        agyPath: agyPath,
                        request: request,
                        modelID: modelID,
                        started: started,
                        token: token,
                        completion: finish
                    )

                case .geminiAPI:
                    guard let apiKey = self.readKey(for: .gemini) else {
                        finish(.failure(GeminiClientError.noAuthorizedProvider("Gemini API key missing in Keychain")))
                        return
                    }
                    self.runDirectGeminiAPI(
                        apiKey: apiKey,
                        request: request,
                        modelID: modelID,
                        started: started,
                        token: token,
                        completion: finish
                    )

                case .auto:
                    self.runAuto(
                        request: request,
                        modelID: modelID,
                        started: started,
                        token: token,
                        completion: finish
                    )
                }

            case .openai:
                guard let apiKey = self.readKey(for: .openai) else {
                    finish(.failure(GeminiClientError.noAuthorizedProvider("OpenAI API key missing in Keychain")))
                    return
                }
                self.runOpenAICompatible(
                    baseURL: request.configuration.effectiveEndpointURL,
                    request: request,
                    modelID: modelID,
                    started: started,
                    token: token,
                    bearerToken: apiKey,
                    providerLabel: "OpenAI",
                    completion: finish
                )

            case .anthropic:
                guard let apiKey = self.readKey(for: .anthropic) else {
                    finish(.failure(GeminiClientError.noAuthorizedProvider("Anthropic API key missing in Keychain")))
                    return
                }
                self.runAnthropicMessagesAPI(
                    baseURL: request.configuration.effectiveEndpointURL,
                    apiKey: apiKey,
                    request: request,
                    modelID: modelID,
                    started: started,
                    token: token,
                    completion: finish
                )

            case .openrouter:
                guard let apiKey = self.readKey(for: .openrouter) else {
                    finish(.failure(GeminiClientError.noAuthorizedProvider("OpenRouter API key missing in Keychain")))
                    return
                }
                self.runOpenAICompatible(
                    baseURL: request.configuration.effectiveEndpointURL,
                    request: request,
                    modelID: modelID,
                    started: started,
                    token: token,
                    bearerToken: apiKey,
                    extraHeaders: [
                        "HTTP-Referer": "https://github.com/timurabi3/prompt-optimizer-model-bar",
                        "X-Title": "Prompt Optimizer & Model Bar",
                    ],
                    providerLabel: "OpenRouter",
                    completion: finish
                )

            case .deepseek:
                guard let apiKey = self.readKey(for: .deepseek) else {
                    finish(.failure(GeminiClientError.noAuthorizedProvider("DeepSeek API key missing in Keychain")))
                    return
                }
                self.runOpenAICompatible(
                    baseURL: request.configuration.effectiveEndpointURL,
                    request: request,
                    modelID: modelID,
                    started: started,
                    token: token,
                    bearerToken: apiKey,
                    providerLabel: "DeepSeek",
                    completion: finish
                )

            case .ollama:
                self.runOpenAICompatible(
                    baseURL: request.configuration.effectiveEndpointURL,
                    request: request,
                    modelID: modelID,
                    started: started,
                    token: token,
                    bearerToken: nil,
                    providerLabel: "Ollama",
                    completion: finish
                )

            case .customOpenAI:
                self.runOpenAICompatible(
                    baseURL: request.configuration.effectiveEndpointURL,
                    request: request,
                    modelID: modelID,
                    started: started,
                    token: token,
                    bearerToken: self.readKey(for: .customOpenAI),
                    providerLabel: "Custom API",
                    completion: finish
                )
            }
        }

        return token
    }

    // MARK: - Auto Router

    private func runAuto(
        request: GeminiCompletionRequest,
        modelID: String,
        started: Date,
        token: GeminiRequestToken,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) {
        let deadline = started.addingTimeInterval(request.configuration.timeoutSeconds)
        let hasVisionImages = request.images.contains(where: \.hasImagePayload)
        let configured = request.configuration.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let tunnelSet = Set(Self.tunnelFallbackProxyEndpoints.map { $0.lowercased() })
        let primaryProxies = Self.uniqueNormalizedEndpoints(
            (configured.isEmpty || tunnelSet.contains(configured.lowercased()) ? [] : [configured]) + Self.macLocalProxyEndpoints
        )
        let primarySet = Set(primaryProxies.map { $0.lowercased() })
        let fallbackProxies = Self.uniqueNormalizedEndpoints(Self.tunnelFallbackProxyEndpoints + [configured])
            .filter { !primarySet.contains($0.lowercased()) }

        func isTimeoutOrCancelled(_ err: Error) -> Bool {
            guard let geminiErr = err as? GeminiClientError else { return false }
            switch geminiErr {
            case .cancelled, .timeout:
                return true
            default:
                return false
            }
        }

        func requestWithRemainingTimeout() -> GeminiCompletionRequest? {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining >= 3.0 else { return nil }
            var cfg = request.configuration
            cfg.timeoutSeconds = max(1.0, remaining)
            return GeminiCompletionRequest(
                systemPrompt: request.systemPrompt,
                userPrompt: request.userPrompt,
                configuration: cfg,
                temperature: request.temperature,
                expectJSON: request.expectJSON,
                images: request.images
            )
        }

        func runRemainingFallbacks(afterError err: Error) {
            guard !token.isCancelled else {
                completion(.failure(GeminiClientError.cancelled))
                return
            }
            if isTimeoutOrCancelled(err) {
                completion(.failure(err))
                return
            }
            guard let boundedRequest = requestWithRemainingTimeout() else {
                completion(.failure(err))
                return
            }

            if !hasVisionImages {
                for fallback in fallbackProxies {
                    let offered = probeProxyModelsSync(baseURL: fallback, forceRefresh: false)
                    if Self.proxySupportsModel(modelID, offered: offered) {
                        Log.info("gemini-route fallback=proxy endpoint=\(fallback) model=\(modelID) reason=\(err.localizedDescription)")
                        runOpenAICompatible(
                            baseURL: fallback,
                            request: boundedRequest,
                            modelID: modelID,
                            started: started,
                            token: token,
                            completion: { proxyResult in
                                switch proxyResult {
                                case .success:
                                    completion(proxyResult)
                                case .failure(let proxyErr):
                                    if !isTimeoutOrCancelled(proxyErr),
                                       let apiRequest = requestWithRemainingTimeout(),
                                       let apiKey = self.credentialReader(.geminiAPIKey),
                                       !token.isCancelled {
                                        Log.info("gemini-route fallback=gemini-api reason=\(proxyErr.localizedDescription)")
                                        self.runDirectGeminiAPI(apiKey: apiKey, request: apiRequest, modelID: modelID, started: started, token: token, completion: completion)
                                    } else {
                                        completion(.failure(proxyErr))
                                    }
                                }
                            }
                        )
                        return
                    }
                }
            }

            if let apiKey = self.credentialReader(.geminiAPIKey),
               let apiRequest = requestWithRemainingTimeout() {
                Log.info("gemini-route fallback=gemini-api reason=\(err.localizedDescription)")
                self.runDirectGeminiAPI(apiKey: apiKey, request: apiRequest, modelID: modelID, started: started, token: token, completion: completion)
            } else {
                completion(.failure(err))
            }
        }

        // Multimodal requests bypass text-only local proxies (:8099/:18094) and go directly to `agy acp` / Gemini API.
        if !hasVisionImages {
            // 1. Prefer fast Mac-local OpenAI-compatible proxies (e.g. :8099) when they serve `modelID`.
            for endpoint in primaryProxies {
                guard !token.isCancelled else { completion(.failure(GeminiClientError.cancelled)); return }
                let offered = probeProxyModelsSync(baseURL: endpoint, forceRefresh: false)
                if Self.proxySupportsModel(modelID, offered: offered) {
                    Log.info("gemini-route mode=auto transport=proxy endpoint=\(endpoint) model=\(modelID)")
                    runOpenAICompatible(
                        baseURL: endpoint,
                        request: request,
                        modelID: modelID,
                        started: started,
                        token: token,
                        completion: { result in
                            switch result {
                            case .success:
                                completion(result)
                            case .failure(let err):
                                guard !token.isCancelled else {
                                    completion(.failure(GeminiClientError.cancelled))
                                    return
                                }
                                if !isTimeoutOrCancelled(err),
                                   let agyRequest = requestWithRemainingTimeout(),
                                   let agyPath = self.agyPathProvider() {
                                    Log.info("gemini-route fallback=agy reason=\(err.localizedDescription)")
                                    self.runAgyACP(agyPath: agyPath, request: agyRequest, modelID: modelID, started: started, token: token) { agyResult in
                                        switch agyResult {
                                        case .success:
                                            completion(agyResult)
                                        case .failure(let agyErr):
                                            runRemainingFallbacks(afterError: agyErr)
                                        }
                                    }
                                } else {
                                    runRemainingFallbacks(afterError: err)
                                }
                            }
                        }
                    )
                    return
                }
            }
        }

        // 2. Otherwise prefer local authorized Antigravity CLI (`agy acp`, supports Gemini 4 & multimodal vision).
        if let agyPath = agyPathProvider() {
            Log.info("gemini-route mode=auto transport=agy-acp model=\(modelID) images=\(request.images.filter(\.hasImagePayload).count)")
            runAgyACP(agyPath: agyPath, request: request, modelID: modelID, started: started, token: token) { agyResult in
                switch agyResult {
                case .success:
                    completion(agyResult)
                case .failure(let agyErr):
                    runRemainingFallbacks(afterError: agyErr)
                }
            }
            return
        }

        // 3. Fall back to tunneled proxy (:18094) for text-only requests or direct Google Gemini REST API.
        if !hasVisionImages {
            for endpoint in fallbackProxies {
                guard !token.isCancelled else { completion(.failure(GeminiClientError.cancelled)); return }
                let offered = probeProxyModelsSync(baseURL: endpoint, forceRefresh: false)
                if Self.proxySupportsModel(modelID, offered: offered) {
                    Log.info("gemini-route mode=auto transport=proxy-fallback endpoint=\(endpoint) model=\(modelID)")
                    runOpenAICompatible(
                        baseURL: endpoint,
                        request: request,
                        modelID: modelID,
                        started: started,
                        token: token,
                        completion: { result in
                            switch result {
                            case .success:
                                completion(result)
                            case .failure(let err):
                                if !isTimeoutOrCancelled(err),
                                   let apiRequest = requestWithRemainingTimeout(),
                                   let apiKey = self.credentialReader(.geminiAPIKey),
                                   !token.isCancelled {
                                    Log.info("gemini-route fallback=gemini-api reason=\(err.localizedDescription)")
                                    self.runDirectGeminiAPI(apiKey: apiKey, request: apiRequest, modelID: modelID, started: started, token: token, completion: completion)
                                } else {
                                    completion(.failure(err))
                                }
                            }
                        }
                    )
                    return
                }
            }
        }

        if let apiKey = credentialReader(.geminiAPIKey) {
            Log.info("gemini-route mode=auto transport=gemini-api model=\(modelID)")
            runDirectGeminiAPI(apiKey: apiKey, request: request, modelID: modelID, started: started, token: token, completion: completion)
            return
        }

        completion(.failure(GeminiClientError.noAuthorizedProvider("no reachable proxy serving \(modelID), no agy CLI, and no Keychain API key")))
    }

    // MARK: - OpenAI-Compatible HTTP Transport

    func runOpenAICompatible(
        baseURL: String,
        request: GeminiCompletionRequest,
        modelID: String,
        started: Date,
        token: GeminiRequestToken,
        bearerToken: String? = nil,
        extraHeaders: [String: String] = [:],
        providerLabel: String? = nil,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) {
        guard let url = Self.chatCompletionsURL(from: baseURL) else {
            completion(.failure(GeminiClientError.invalidEndpoint(baseURL)))
            return
        }
        var urlRequest = URLRequest(url: url, timeoutInterval: request.configuration.timeoutSeconds)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let resolvedBearer = bearerToken ?? (request.configuration.provider == .gemini ? credentialReader(.proxyBearerToken) : nil) {
            urlRequest.setValue("Bearer \(resolvedBearer)", forHTTPHeaderField: "Authorization")
        }
        for (header, value) in extraHeaders {
            urlRequest.setValue(value, forHTTPHeaderField: header)
        }

        let payload = Self.openAIChatPayload(request: request, modelID: modelID)
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            completion(.failure(GeminiClientError.transportFailed("Could not encode OpenAI-compatible request body.")))
            return
        }
        urlRequest.httpBody = body

        let label = providerLabel ?? "Proxy (\(url.host ?? "127.0.0.1"):\(url.port ?? 80))"
        let transportTag = request.configuration.provider.rawValue
        executeHTTPJSONTask(
            urlRequest: urlRequest,
            timeoutSeconds: request.configuration.timeoutSeconds,
            sourceLabel: label,
            modelUsed: modelID,
            transportTag: transportTag,
            started: started,
            token: token,
            parser: Self.parseOpenAIChatCompletion(data:),
            completion: completion
        )
    }

    // MARK: - Anthropic Messages REST API Transport

    func runAnthropicMessagesAPI(
        baseURL: String,
        apiKey: String,
        request: GeminiCompletionRequest,
        modelID: String,
        started: Date,
        token: GeminiRequestToken,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) {
        guard let url = Self.anthropicMessagesURL(from: baseURL) else {
            completion(.failure(GeminiClientError.invalidEndpoint(baseURL)))
            return
        }
        var urlRequest = URLRequest(url: url, timeoutInterval: request.configuration.timeoutSeconds)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let payload = Self.anthropicMessagesPayload(request: request, modelID: modelID)
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            completion(.failure(GeminiClientError.transportFailed("Could not encode Anthropic Messages request body.")))
            return
        }
        urlRequest.httpBody = body

        executeHTTPJSONTask(
            urlRequest: urlRequest,
            timeoutSeconds: request.configuration.timeoutSeconds,
            sourceLabel: "Anthropic",
            modelUsed: modelID,
            transportTag: "anthropic-api",
            started: started,
            token: token,
            parser: Self.parseAnthropicMessagesResponse(data:),
            completion: completion
        )
    }

    private func executeHTTPJSONTask(
        urlRequest: URLRequest,
        timeoutSeconds: TimeInterval,
        sourceLabel: String,
        modelUsed: String,
        transportTag: String,
        started: Date,
        token: GeminiRequestToken,
        parser: @escaping (Data) throws -> String,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) {
        let task = session.dataTask(with: urlRequest) { data, response, error in
            if token.isCancelled {
                completion(.failure(GeminiClientError.cancelled))
                return
            }
            if let error = error as NSError? {
                if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
                    completion(.failure(GeminiClientError.cancelled))
                } else if error.domain == NSURLErrorDomain && error.code == NSURLErrorTimedOut {
                    completion(.failure(GeminiClientError.timeout(timeoutSeconds)))
                } else {
                    completion(.failure(GeminiClientError.transportFailed(error.localizedDescription)))
                }
                return
            }
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data else {
                completion(.failure(GeminiClientError.transportFailed("Empty HTTP response from \(sourceLabel).")))
                return
            }
            guard (200..<300).contains(statusCode) else {
                let message = Self.extractErrorMessage(from: data) ?? "HTTP \(statusCode)"
                completion(.failure(GeminiClientError.httpError(statusCode, message)))
                return
            }
            do {
                let text = try parser(data)
                let elapsed = Date().timeIntervalSince(started)
                Log.info("advisor-complete transport=\(transportTag) model=\(modelUsed) latency-ms=\(Int(elapsed * 1000)) chars=\(text.count)")
                completion(.success(GeminiCompletionResponse(
                    text: text,
                    modelUsed: modelUsed,
                    transportUsed: sourceLabel,
                    latencySeconds: elapsed
                )))
            } catch {
                completion(.failure(error))
            }
        }
        token.setCancelHandler { task.cancel() }
        task.resume()
        token.report(.sent)
    }

    // MARK: - Antigravity CLI ACP Transport (`agy acp`)

    private func runAgyACP(
        agyPath: String,
        request: GeminiCompletionRequest,
        modelID: String,
        started: Date,
        token: GeminiRequestToken,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) {
        agyWorker.run(
            agyPath: agyPath,
            request: request,
            modelID: modelID,
            started: started,
            token: token,
            completion: completion
        )
    }

    // MARK: - Direct Google Gemini REST API Transport

    func runDirectGeminiAPI(
        apiKey: String,
        request: GeminiCompletionRequest,
        modelID: String,
        started: Date,
        token: GeminiRequestToken,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) {
        let apiModel = Self.mapToGoogleAPIModelID(modelID)
        let encodedModel = apiModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? apiModel
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
            completion(.failure(GeminiClientError.invalidEndpoint(apiModel)))
            return
        }
        var urlRequest = URLRequest(url: url, timeoutInterval: request.configuration.timeoutSeconds)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let payload = Self.geminiAPIPayload(request: request)
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            completion(.failure(GeminiClientError.transportFailed("Failed to encode Gemini API request.")))
            return
        }
        urlRequest.httpBody = body

        executeHTTPJSONTask(
            urlRequest: urlRequest,
            timeoutSeconds: request.configuration.timeoutSeconds,
            sourceLabel: "Google Gemini API",
            modelUsed: apiModel,
            transportTag: "gemini-api",
            started: started,
            token: token,
            parser: Self.parseGeminiGenerateContent(data:),
            completion: completion
        )
    }

    // MARK: - Discovery & Pure Parsers

    /// `agy` reports its own failures, such as a used-up quota, as ordinary answer text that starts
    /// with "⚠" and still ends the turn with `end_turn`. Returns that notice, or nil for an answer.
    /// A reply that carries a JSON object is always an answer.
    static func agyFailureNotice(in reply: String) -> String? {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.unicodeScalars.first == "\u{26A0}",
              (try? AdvisorPromptBuilder.extractJSONObject(from: trimmed)) == nil else { return nil }
        // "⚠️" is one Character too, so compare scalars rather than Characters.
        let message = trimmed.drop { $0.unicodeScalars.first == "\u{26A0}" || $0.isWhitespace }
        return String(message.prefix(240))
    }

    func probeProxyModelsSync(
        baseURL: String,
        forceRefresh: Bool,
        bearerToken: String? = nil,
        timeout: TimeInterval = 1.2
    ) -> [String] {
        let key = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let url = Self.modelsURL(from: key) else { return [] }
        if !forceRefresh {
            proxyProbeCacheLock.lock()
            let cached = proxyProbeCache[key]
            proxyProbeCacheLock.unlock()
            if let cached, Date().timeIntervalSince(cached.checkedAt) < 60 {
                return cached.models
            }
        }

        let semaphore = DispatchSemaphore(value: 0)
        var discovered: [String] = []
        var req = URLRequest(url: url, timeoutInterval: timeout)
        if let bearer = bearerToken ?? credentialReader(.proxyBearerToken) {
            req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        session.dataTask(with: req) { data, response, _ in
            defer { semaphore.signal() }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = root["data"] as? [[String: Any]] else { return }
            discovered = rows.compactMap { $0["id"] as? String }
        }.resume()
        _ = semaphore.wait(timeout: .now() + timeout + 0.2)

        if bearerToken == nil {
            proxyProbeCacheLock.lock()
            proxyProbeCache[key] = (discovered, Date())
            proxyProbeCacheLock.unlock()
        }
        return discovered
    }

    private func probeOllamaModelsSync(baseURL: String) -> [String] {
        guard let url = Self.ollamaTagsURL(from: baseURL) else { return [] }
        let semaphore = DispatchSemaphore(value: 0)
        var discovered: [String] = []
        let req = URLRequest(url: url, timeoutInterval: 0.9)
        session.dataTask(with: req) { data, response, _ in
            defer { semaphore.signal() }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let data else { return }
            discovered = Self.parseOllamaTagsResponse(data: data)
        }.resume()
        _ = semaphore.wait(timeout: .now() + 1.1)
        return discovered
    }

    private func probeAnthropicModelsSync(baseURL: String, apiKey: String) -> [String] {
        guard let url = Self.modelsURL(from: baseURL) else { return [] }
        let semaphore = DispatchSemaphore(value: 0)
        var discovered: [String] = []
        var req = URLRequest(url: url, timeoutInterval: 2.0)
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        session.dataTask(with: req) { data, response, _ in
            defer { semaphore.signal() }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = root["data"] as? [[String: Any]] else { return }
            discovered = rows.compactMap { $0["id"] as? String }
        }.resume()
        _ = semaphore.wait(timeout: .now() + 2.2)
        return discovered
    }

    private func listAgyModelsSync(agyPath: String) -> [String] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: agyPath)
        proc.arguments = ["models"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "\(home)/.gemini/bin:/opt/homebrew/bin:/usr/local/bin:\(env["PATH"] ?? "/usr/bin:/bin")"
        proc.environment = env
        do {
            try proc.run()
        } catch {
            return []
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t")
            guard let id = parts.first else { return nil }
            let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.contains(" ") ? nil : clean
        }
    }

    static func uniquePreservingOrder(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    static func uniqueNormalizedEndpoints(_ raw: [String]) -> [String] {
        uniquePreservingOrder(raw)
    }

    static func openAIChatPayload(request: GeminiCompletionRequest, modelID: String) -> [String: Any] {
        let imageParts: [[String: Any]] = request.images.compactMap { img in
            guard let data = img.imageData, !data.isEmpty else { return nil }
            let mime = img.mimeType ?? "image/png"
            return [
                "type": "image_url",
                "image_url": ["url": "data:\(mime);base64,\(data.base64EncodedString())"],
            ]
        }
        let userContent: Any = imageParts.isEmpty
            ? request.userPrompt
            : ([["type": "text", "text": request.userPrompt]] + imageParts)

        var payload: [String: Any] = [
            "model": modelID,
            "messages": [
                ["role": "system", "content": request.systemPrompt],
                ["role": "user", "content": userContent],
            ],
            "stream": false,
        ]
        if request.configuration.provider == .openai {
            if !AdvisorProvider.omitsTemperature(modelID: modelID) {
                payload["temperature"] = request.temperature
            }
            if AdvisorProvider.supportsOpenAIReasoningEffort(modelID: modelID) {
                let effort = request.configuration.reasoningLevel == .xhigh
                    ? "high"
                    : request.configuration.reasoningLevel.rawValue
                payload["reasoning_effort"] = effort
            }
        } else {
            payload["temperature"] = request.temperature
        }
        return payload
    }

    static func anthropicMessagesPayload(request: GeminiCompletionRequest, modelID: String) -> [String: Any] {
        let imageBlocks: [[String: Any]] = request.images.compactMap { img in
            guard let data = img.imageData, !data.isEmpty else { return nil }
            let mime = img.mimeType ?? "image/png"
            return [
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": mime,
                    "data": data.base64EncodedString(),
                ],
            ]
        }
        let userContent: Any = imageBlocks.isEmpty
            ? request.userPrompt
            : (imageBlocks + [["type": "text", "text": request.userPrompt]])

        return [
            "model": modelID,
            "max_tokens": 4096,
            "system": request.systemPrompt,
            "messages": [
                ["role": "user", "content": userContent],
            ],
            "temperature": request.temperature,
        ]
    }

    static func geminiAPIPayload(request: GeminiCompletionRequest) -> [String: Any] {
        var generationConfig: [String: Any] = ["temperature": request.temperature]
        if request.expectJSON {
            generationConfig["responseMimeType"] = "application/json"
        }
        var parts: [[String: Any]] = [["text": request.userPrompt]]
        for img in request.images {
            guard let data = img.imageData, !data.isEmpty else { continue }
            parts.append([
                "inlineData": [
                    "mimeType": img.mimeType ?? "image/png",
                    "data": data.base64EncodedString(),
                ],
            ])
        }
        return [
            "systemInstruction": ["parts": [["text": request.systemPrompt]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": generationConfig,
        ]
    }

    static func agyACPPromptBlocks(combinedPrompt: String, images: [PromptAttachment]) -> [[String: Any]] {
        var blocks: [[String: Any]] = [["type": "text", "text": combinedPrompt]]
        for img in images {
            guard let data = img.imageData, !data.isEmpty else { continue }
            blocks.append([
                "type": "image",
                "data": data.base64EncodedString(),
                "mimeType": img.mimeType ?? "image/png",
            ])
        }
        return blocks
    }

    static func filterDiscoveredGeminiModels(_ models: [String]) -> [String] {
        uniquePreservingOrder(models.filter { raw in
            let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !lower.isEmpty else { return false }
            if lower.hasSuffix(":strict") { return false }
            return !GeminiModelAliases.isRetiredAntigravityModel(lower)
        })
    }

    static func proxySupportsModel(_ requestedID: String, offered: [String]) -> Bool {
        guard !offered.isEmpty, !GeminiModelAliases.isRetiredAntigravityModel(requestedID) else {
            return false
        }
        let target = requestedID.lowercased()
        return offered.contains { $0.lowercased() == target }
    }

    static func bestMatchingModelID(
        requested: String,
        available: [String],
        preferredReasoning: GeminiReasoningLevel = .high
    ) -> String? {
        guard !available.isEmpty else { return nil }
        let cleaned = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        let normalizedRequested: String
        if GeminiModelAliases.isRetiredAntigravityModel(cleaned) {
            let (_, explicitEffort) = GeminiModelAliases.splitGeminiEffortSuffix(cleaned)
            let level = explicitEffort ?? preferredReasoning
            normalizedRequested = "gemini-4-hydrogen-\(level.rawValue)"
        } else {
            normalizedRequested = cleaned
        }

        let lower = normalizedRequested.lowercased()
        if let exact = available.first(where: { $0.lowercased() == lower }) {
            return exact
        }

        let (base, explicitEffort) = GeminiModelAliases.splitGeminiEffortSuffix(normalizedRequested)
        let targetEffort = explicitEffort ?? preferredReasoning
        let effortOrder = effortFallbackOrder(startingFrom: targetEffort)
        let baseLower = base.lowercased()

        for level in effortOrder {
            let candidate = "\(baseLower)-\(level.rawValue)"
            if let match = available.first(where: { $0.lowercased() == candidate }) {
                return match
            }
        }

        if let prefix = available.first(where: { $0.lowercased().hasPrefix(lower) }) {
            return prefix
        }

        if lower.hasPrefix("gemini-") {
            let liveGemini = available.filter { $0.lowercased().hasPrefix("gemini-") }
            if !liveGemini.isEmpty {
                let preferredFamilies: [String]
                if baseLower.contains("hydrogen") || baseLower.contains("flash") || baseLower.contains("argon") {
                    preferredFamilies = ["gemini-4-hydrogen", "gemini-4-carbon", "gemini-4-neon"]
                } else if baseLower.contains("carbon") {
                    preferredFamilies = ["gemini-4-carbon", "gemini-4-hydrogen", "gemini-4-neon"]
                } else {
                    preferredFamilies = ["gemini-4-neon", "gemini-4-hydrogen", "gemini-4-carbon"]
                }
                for family in preferredFamilies {
                    for level in effortOrder {
                        let candidate = "\(family)-\(level.rawValue)"
                        if let match = liveGemini.first(where: { $0.lowercased() == candidate }) {
                            return match
                        }
                    }
                }
                for level in effortOrder {
                    let suffix = "-\(level.rawValue)"
                    if let match = liveGemini.first(where: { $0.lowercased().hasSuffix(suffix) }) {
                        return match
                    }
                }
                return liveGemini.first
            }
        }

        return nil
    }

    private static func effortFallbackOrder(startingFrom level: GeminiReasoningLevel) -> [GeminiReasoningLevel] {
        switch level {
        case .xhigh: return [.xhigh, .high, .medium, .low]
        case .high: return [.high, .medium, .xhigh, .low]
        case .medium: return [.medium, .high, .low, .xhigh]
        case .low: return [.low, .medium, .high, .xhigh]
        }
    }

    static func mapToGoogleAPIModelID(_ id: String) -> String {
        let lower = id.lowercased()
        if lower.hasPrefix("gemini-2.") || lower.hasPrefix("gemini-1.") || lower.contains("preview") {
            // Public Google REST API does not carry Antigravity's `-high`/`-medium` suffixes.
            for suffix in ["-low", "-medium", "-high", "-xhigh"] where lower.hasSuffix(suffix) {
                return String(id.dropLast(suffix.count))
            }
            return id
        }
        if (lower.contains("flash") || lower.contains("hydrogen") || lower.contains("argon")) && !lower.contains("orchestrator") {
            return "gemini-2.5-flash"
        }
        return "gemini-2.5-pro"
    }

    static func chatCompletionsURL(from baseURL: String) -> URL? {
        var clean = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasSuffix("/") { clean.removeLast() }
        guard !clean.isEmpty else { return nil }
        if clean.hasSuffix("/chat/completions") { return URL(string: clean) }
        if clean.hasSuffix("/v1") { return URL(string: clean + "/chat/completions") }
        return URL(string: clean + "/v1/chat/completions")
    }

    static func modelsURL(from baseURL: String) -> URL? {
        var clean = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasSuffix("/") { clean.removeLast() }
        guard !clean.isEmpty else { return nil }
        if clean.hasSuffix("/chat/completions") {
            clean = String(clean.dropLast("/chat/completions".count))
        }
        if clean.hasSuffix("/models") { return URL(string: clean) }
        if clean.hasSuffix("/v1") { return URL(string: clean + "/models") }
        return URL(string: clean + "/v1/models")
    }

    static func anthropicMessagesURL(from baseURL: String) -> URL? {
        var clean = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasSuffix("/") { clean.removeLast() }
        guard !clean.isEmpty else { return nil }
        if clean.hasSuffix("/messages") { return URL(string: clean) }
        if clean.hasSuffix("/v1") { return URL(string: clean + "/messages") }
        return URL(string: clean + "/v1/messages")
    }

    static func ollamaTagsURL(from baseURL: String) -> URL? {
        var clean = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasSuffix("/") { clean.removeLast() }
        guard !clean.isEmpty else { return nil }
        for suffix in ["/chat/completions", "/models", "/v1", "/api/tags"] {
            if clean.hasSuffix(suffix) {
                clean = String(clean.dropLast(suffix.count))
            }
        }
        while clean.hasSuffix("/") { clean.removeLast() }
        guard !clean.isEmpty else { return nil }
        return URL(string: clean + "/api/tags")
    }

    static func parseOpenAIChatCompletion(data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw GeminiClientError.transportFailed("Unexpected JSON shape from OpenAI-compatible provider.")
        }
        if let content = message["content"] as? String {
            return content
        }
        if let parts = message["content"] as? [[String: Any]] {
            let joined = parts.compactMap { $0["text"] as? String }.joined()
            if !joined.isEmpty { return joined }
        }
        throw GeminiClientError.transportFailed("Provider response had empty message content.")
    }

    static func parseAnthropicMessagesResponse(data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = root["content"] as? [[String: Any]] else {
            throw GeminiClientError.transportFailed("Unexpected JSON shape from Anthropic Messages API.")
        }
        let text = blocks
            .filter { ($0["type"] as? String ?? "text") == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GeminiClientError.transportFailed("Anthropic Messages API returned empty text content.")
        }
        return text
    }

    static func parseOllamaTagsResponse(data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else {
            return []
        }
        return models.compactMap { ($0["name"] as? String) ?? ($0["model"] as? String) }
    }

    static func parseGeminiGenerateContent(data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw GeminiClientError.transportFailed("Unexpected JSON shape from Gemini API.")
        }
        let text = parts.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else {
            throw GeminiClientError.transportFailed("Gemini API returned empty text parts.")
        }
        return text
    }

    static func extractErrorMessage(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : String(text.prefix(240))
        }
        if let err = root["error"] as? [String: Any], let msg = err["message"] as? String {
            return msg
        }
        if let detail = root["detail"] as? String {
            return detail
        }
        return nil
    }
}

/// Manages a warm, single-process `agy acp` session worker with per-request isolated `session/new`,
/// idle auto-shutdown (180s), and clean teardown on cancellation, timeout, or app termination.
private final class AgyACPWorker: @unchecked Sendable {
    private let requestQueue = DispatchQueue(label: "com.codexmodelbar.agy-acp.request")
    private let readerQueue = DispatchQueue(label: "com.codexmodelbar.agy-acp.reader", qos: .userInitiated)
    private let stateLock = NSLock()
    private let idleTimeoutSeconds: TimeInterval = 180

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var tempDir: URL?
    private var activeAgyPath: String?
    private var isInitialized = false
    private var nextRPCID = 1
    private var idleGeneration = 0
    private var idleWorkItem: DispatchWorkItem?

    private var pendingWaiters: [Int: (Result<[String: Any], Error>) -> Void] = [:]
    private var activeSessionID: String?
    private var activePromptID: Int?
    private var activeChunks: [String] = []
    private var activeCharacterCount = 0
    private var activeProgressToken: GeminiRequestToken?
    private var lastPromptActivityAt: Date?

    deinit {
        shutdown()
    }

    func run(
        agyPath: String,
        request: GeminiCompletionRequest,
        modelID: String,
        started: Date,
        token: GeminiRequestToken,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) {
        requestQueue.async { [weak self] in
            guard let self else { return }
            guard !token.isCancelled else {
                completion(.failure(GeminiClientError.cancelled))
                return
            }
            self.executeRequest(
                agyPath: agyPath,
                request: request,
                modelID: modelID,
                started: started,
                token: token,
                completion: completion
            )
        }
    }

    func shutdown() {
        let (proc, dir, waiters) = detachProcessState(failWaitersWith: GeminiClientError.cancelled)
        for waiter in waiters {
            waiter(.failure(GeminiClientError.cancelled))
        }
        cleanupDetached(process: proc, tempDir: dir)
    }

    // MARK: - Execution

    private func executeRequest(
        agyPath: String,
        request: GeminiCompletionRequest,
        modelID: String,
        started: Date,
        token: GeminiRequestToken,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) {
        cancelIdleShutdown()
        let deadline = started.addingTimeInterval(request.configuration.timeoutSeconds)

        func remainingTime() -> TimeInterval {
            deadline.timeIntervalSinceNow
        }

        let wasWarm = hasWarmProcess(for: agyPath)
        if !wasWarm {
            token.report(.connecting(launchingBackend: true))
        }
        do {
            try ensureInitialized(agyPath: agyPath, timeout: min(20.0, max(3.0, remainingTime())), token: token)
        } catch {
            tearDown(error: error)
            completion(.failure(error))
            return
        }

        var sessionResult: [String: Any]
        do {
            sessionResult = try createNewSession(timeout: min(15.0, max(2.0, remainingTime())), token: token)
        } catch {
            if wasWarm && !token.isCancelled && remainingTime() >= 5.0 {
                // Warm process may have exited or rotated; respawn cleanly once.
                tearDown(error: error)
                do {
                    try ensureInitialized(agyPath: agyPath, timeout: min(20.0, max(3.0, remainingTime())), token: token)
                    sessionResult = try createNewSession(timeout: min(15.0, max(2.0, remainingTime())), token: token)
                } catch {
                    tearDown(error: error)
                    completion(.failure(error))
                    return
                }
            } else {
                tearDown(error: error)
                completion(.failure(error))
                return
            }
        }

        guard let sid = sessionResult["sessionId"] as? String else {
            tearDown(error: GeminiClientError.transportFailed("agy ACP returned no sessionId."))
            completion(.failure(GeminiClientError.transportFailed("agy ACP returned no sessionId.")))
            return
        }

        var resolvedEffectiveModel = modelID
        if let modelsBlock = sessionResult["models"] as? [String: Any],
           let avail = modelsBlock["availableModels"] as? [[String: Any]] {
            let ids = avail.compactMap { $0["modelId"] as? String }
            if let matched = GeminiClient.bestMatchingModelID(
                requested: modelID,
                available: ids,
                preferredReasoning: request.configuration.reasoningLevel
            ) {
                resolvedEffectiveModel = matched
            }
        }

        do {
            _ = try sendRPCAndWait(
                method: "session/set_model",
                params: ["sessionId": sid, "modelId": resolvedEffectiveModel],
                timeout: min(10.0, max(2.0, remainingTime())),
                totalTimeoutForError: request.configuration.timeoutSeconds,
                token: token
            )
        } catch {
            tearDown(error: error)
            completion(.failure(error))
            return
        }

        let combinedPrompt = """
        [SYSTEM INSTRUCTIONS]
        \(request.systemPrompt)
        Do NOT call any tools, read files, or run shell commands; answer directly using only the provided text and inline images.

        [TASK INPUT]
        \(request.userPrompt)
        """
        let promptBlocks = GeminiClient.agyACPPromptBlocks(combinedPrompt: combinedPrompt, images: request.images)

        let promptTimeout = remainingTime()
        guard promptTimeout > 0.5 else {
            completion(.failure(GeminiClientError.timeout(request.configuration.timeoutSeconds)))
            return
        }

        token.report(.sent)
        do {
            let chunks = try runPromptSession(
                sessionID: sid,
                promptBlocks: promptBlocks,
                timeout: promptTimeout,
                totalTimeoutForError: request.configuration.timeoutSeconds,
                token: token
            )
            let text = chunks.joined()
            let elapsed = Date().timeIntervalSince(started)
            scheduleIdleShutdown()
            if let notice = GeminiClient.agyFailureNotice(in: text) {
                // A failure, not an answer: this is what lets the auto route try its next backend.
                Log.info("gemini-notice transport=agy-acp model=\(resolvedEffectiveModel) latency-ms=\(Int(elapsed * 1000)) chars=\(text.count)")
                completion(.failure(GeminiClientError.transportFailed("Antigravity CLI: \(notice)")))
                return
            }
            Log.info("gemini-complete transport=agy-acp model=\(resolvedEffectiveModel) warm=\(wasWarm) latency-ms=\(Int(elapsed * 1000)) chars=\(text.count)")
            completion(.success(GeminiCompletionResponse(
                text: text,
                modelUsed: resolvedEffectiveModel,
                transportUsed: "Antigravity CLI (agy)",
                latencySeconds: elapsed
            )))
        } catch {
            // Reset worker after an interrupted/timed-out prompt so stale chunks never leak into the next session.
            sendCancelNotification(sessionID: sid)
            tearDown(error: error)
            completion(.failure(error))
        }
    }

    // MARK: - Process & RPC Lifecycle

    private func hasWarmProcess(for agyPath: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return process?.isRunning == true && isInitialized && activeAgyPath == agyPath
    }

    private func ensureInitialized(agyPath: String, timeout: TimeInterval, token: GeminiRequestToken) throws {
        if hasWarmProcess(for: agyPath) {
            return
        }
        tearDown(error: GeminiClientError.cancelled)

        let createdTempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-model-bar-agy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: createdTempDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: agyPath)
        proc.currentDirectoryURL = createdTempDir
        proc.arguments = [
            "acp",
            "--gemini-dir", createdTempDir.path,
            "--include-default-customizations=false",
            "--disable-telemetry",
        ]
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "\(home)/.gemini/bin:/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            try? FileManager.default.removeItem(at: createdTempDir)
            throw GeminiClientError.transportFailed("Failed to launch agy: \(error.localizedDescription)")
        }

        stateLock.lock()
        self.process = proc
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.tempDir = createdTempDir
        self.activeAgyPath = agyPath
        self.isInitialized = false
        self.nextRPCID = 1
        stateLock.unlock()

        let stdoutHandle = stdoutPipe.fileHandleForReading
        readerQueue.async { [weak self] in
            self?.readerLoop(for: proc, handle: stdoutHandle)
        }

        _ = try sendRPCAndWait(
            method: "initialize",
            params: [
                "protocolVersion": 1,
                "clientCapabilities": [:] as [String: Any],
                "clientInfo": ["name": "CodexModelBar", "version": AppInfo.version],
            ],
            timeout: timeout,
            totalTimeoutForError: timeout,
            token: token
        )

        stateLock.lock()
        if self.process === proc {
            self.isInitialized = true
        }
        stateLock.unlock()
    }

    private func createNewSession(timeout: TimeInterval, token: GeminiRequestToken) throws -> [String: Any] {
        stateLock.lock()
        let cwdPath = tempDir?.path ?? FileManager.default.temporaryDirectory.path
        stateLock.unlock()

        return try sendRPCAndWait(
            method: "session/new",
            params: ["cwd": cwdPath, "mcpServers": [] as [Any]],
            timeout: timeout,
            totalTimeoutForError: timeout,
            token: token
        )
    }

    private func runPromptSession(
        sessionID: String,
        promptBlocks: [[String: Any]],
        timeout: TimeInterval,
        totalTimeoutForError: TimeInterval,
        token: GeminiRequestToken
    ) throws -> [String] {
        stateLock.lock()
        let rpcID = nextRPCID
        nextRPCID += 1
        activeSessionID = sessionID
        activePromptID = rpcID
        activeChunks = []
        activeCharacterCount = 0
        activeProgressToken = token
        lastPromptActivityAt = Date()
        stateLock.unlock()

        defer {
            stateLock.lock()
            if activePromptID == rpcID {
                activeSessionID = nil
                activePromptID = nil
                activeChunks = []
                activeProgressToken = nil
                lastPromptActivityAt = nil
            }
            stateLock.unlock()
        }

        _ = try sendRPCAndWait(
            explicitID: rpcID,
            method: "session/prompt",
            params: [
                "sessionId": sessionID,
                "prompt": promptBlocks,
            ],
            timeout: timeout,
            totalTimeoutForError: totalTimeoutForError,
            token: token,
            extendOnStreamActivity: true
        )

        stateLock.lock()
        let collected = activeChunks
        stateLock.unlock()
        return collected
    }

    private func sendRPCAndWait(
        explicitID: Int? = nil,
        method: String,
        params: [String: Any],
        timeout: TimeInterval,
        totalTimeoutForError: TimeInterval,
        token: GeminiRequestToken,
        extendOnStreamActivity: Bool = false
    ) throws -> [String: Any] {
        guard !token.isCancelled else {
            throw GeminiClientError.cancelled
        }

        let semaphore = DispatchSemaphore(value: 0)
        let outcomeLock = NSLock()
        var outcome: Result<[String: Any], Error>?

        func finishWait(_ result: Result<[String: Any], Error>) {
            outcomeLock.lock()
            let shouldSignal = (outcome == nil)
            if shouldSignal {
                outcome = result
            }
            outcomeLock.unlock()
            if shouldSignal {
                semaphore.signal()
            }
        }

        stateLock.lock()
        let rpcID = explicitID ?? {
            let current = nextRPCID
            nextRPCID += 1
            return current
        }()
        pendingWaiters[rpcID] = finishWait
        let handle = stdinHandle
        stateLock.unlock()

        token.setCancelHandler { [weak self] in
            self?.popWaiter(id: rpcID)
            finishWait(.failure(GeminiClientError.cancelled))
        }

        guard let handle, writeJSONLine([
            "jsonrpc": "2.0",
            "id": rpcID,
            "method": method,
            "params": params,
        ], to: handle) else {
            popWaiter(id: rpcID)
            throw GeminiClientError.transportFailed("Failed writing ACP \(method) request.")
        }

        let waitResult: DispatchTimeoutResult
        let waitStarted = Date()
        if extendOnStreamActivity {
            let inactivityWindow = max(0.5, timeout)
            let ceilingDuration = totalTimeoutForError >= 30
                ? max(totalTimeoutForError * 3.0, 360.0)
                : max(inactivityWindow, totalTimeoutForError * 3.0)
            let hardCeiling = waitStarted.addingTimeInterval(ceilingDuration)

            var loopResult: DispatchTimeoutResult = .timedOut
            while true {
                stateLock.lock()
                let lastActivity = lastPromptActivityAt ?? waitStarted
                stateLock.unlock()

                let now = Date()
                let stallDeadline = min(hardCeiling, lastActivity.addingTimeInterval(inactivityWindow))
                let slice = stallDeadline.timeIntervalSince(now)
                if slice <= 0 {
                    loopResult = .timedOut
                    break
                }
                let stepResult = semaphore.wait(timeout: .now() + min(slice, 1.0))
                if stepResult == .success {
                    loopResult = .success
                    break
                }
                if token.isCancelled {
                    popWaiter(id: rpcID)
                    throw GeminiClientError.cancelled
                }
            }
            waitResult = loopResult
        } else {
            waitResult = semaphore.wait(timeout: .now() + max(0.5, timeout))
        }
        popWaiter(id: rpcID)

        if waitResult == .timedOut {
            let reportedSeconds = extendOnStreamActivity
                ? max(totalTimeoutForError, Date().timeIntervalSince(waitStarted).rounded())
                : totalTimeoutForError
            throw GeminiClientError.timeout(reportedSeconds)
        }

        outcomeLock.lock()
        let resolved = outcome ?? .failure(GeminiClientError.transportFailed("ACP \(method) completed without result."))
        outcomeLock.unlock()

        let message = try resolved.get()
        if let rpcError = message["error"] as? [String: Any] {
            let errMsg = rpcError["message"] as? String ?? "ACP RPC error"
            throw GeminiClientError.transportFailed(errMsg)
        }
        return message["result"] as? [String: Any] ?? [:]
    }

    private func sendCancelNotification(sessionID: String) {
        stateLock.lock()
        let handle = stdinHandle
        stateLock.unlock()
        guard let handle else { return }
        _ = writeJSONLine([
            "jsonrpc": "2.0",
            "method": "session/cancel",
            "params": ["sessionId": sessionID],
        ], to: handle)
    }

    private func writeJSONLine(_ object: [String: Any], to handle: FileHandle) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        data.append(0x0A)
        do {
            try handle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    private func popWaiter(id: Int) {
        stateLock.lock()
        pendingWaiters.removeValue(forKey: id)
        stateLock.unlock()
    }

    // MARK: - Reader & Idle Cleanup

    private func readerLoop(for proc: Process, handle: FileHandle) {
        var lineBuffer = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            lineBuffer.append(chunk)

            while let nl = lineBuffer.firstIndex(of: 0x0A) {
                let lineData = lineBuffer[lineBuffer.startIndex..<nl]
                lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
                guard !lineData.isEmpty,
                      let msg = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                    continue
                }
                handleIncomingMessage(msg, from: proc)
            }
        }
        handleReaderEOF(for: proc)
    }

    private func handleIncomingMessage(_ msg: [String: Any], from proc: Process) {
        if let reqID = msg["id"], let method = msg["method"] as? String, method == "session/request_permission" {
            stateLock.lock()
            let handle = (self.process === proc) ? self.stdinHandle : nil
            stateLock.unlock()
            if let handle {
                let options = (msg["params"] as? [String: Any])?["options"] as? [[String: Any]] ?? []
                let rejectOption = options.first { opt in
                    let kind = (opt["kind"] as? String ?? "").lowercased()
                    let oid = (opt["optionId"] as? String ?? "").lowercased()
                    return kind.contains("reject") || oid.contains("reject") || oid.contains("deny")
                }
                let outcomePayload: [String: Any]
                if let optionID = rejectOption?["optionId"] as? String {
                    outcomePayload = ["outcome": "selected", "optionId": optionID]
                } else {
                    outcomePayload = ["outcome": "cancelled"]
                }
                _ = writeJSONLine([
                    "jsonrpc": "2.0",
                    "id": reqID,
                    "result": ["outcome": outcomePayload],
                ], to: handle)
            }
            return
        }

        if let msgID = msg["id"] as? Int {
            stateLock.lock()
            let waiter = (self.process === proc) ? pendingWaiters.removeValue(forKey: msgID) : nil
            stateLock.unlock()
            waiter?(.success(msg))
            return
        }

        guard msg["method"] as? String == "session/update",
              let params = msg["params"] as? [String: Any],
              let update = params["update"] as? [String: Any],
              let kind = update["sessionUpdate"] as? String else { return }
        let content = update["content"] as? [String: Any]
        let textPart = content?["type"] as? String == "text" ? content?["text"] as? String : nil

        var progress: AdvisorProgressEvent?
        stateLock.lock()
        if self.process === proc,
           activePromptID != nil,
           (activeSessionID == nil || (params["sessionId"] as? String) == activeSessionID || params["sessionId"] == nil) {
            if kind == "agent_thought_chunk" {
                // Only a heartbeat for the loading bar and stall detector: reasoning text is never kept or shown.
                lastPromptActivityAt = Date()
                progress = .thought
            } else if kind == "agent_message_chunk", let textPart {
                lastPromptActivityAt = Date()
                activeChunks.append(textPart)
                activeCharacterCount += textPart.count
                progress = .answer(characters: activeCharacterCount)
            }
        }
        let progressToken = activeProgressToken
        stateLock.unlock()
        if let progress { progressToken?.report(progress) }
    }

    private func handleReaderEOF(for proc: Process) {
        stateLock.lock()
        guard self.process === proc else {
            stateLock.unlock()
            return
        }
        let dir = tempDir
        let waiters = Array(pendingWaiters.values)
        pendingWaiters.removeAll()
        process = nil
        stdinHandle = nil
        tempDir = nil
        activeAgyPath = nil
        isInitialized = false
        activeSessionID = nil
        activePromptID = nil
        activeChunks = []
        activeProgressToken = nil
        lastPromptActivityAt = nil
        stateLock.unlock()

        let err = GeminiClientError.transportFailed("agy ACP exited unexpectedly (status \(proc.terminationStatus)).")
        for waiter in waiters {
            waiter(.failure(err))
        }
        if let dir {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func cancelIdleShutdown() {
        stateLock.lock()
        idleGeneration += 1
        idleWorkItem?.cancel()
        idleWorkItem = nil
        stateLock.unlock()
    }

    private func scheduleIdleShutdown() {
        stateLock.lock()
        idleGeneration += 1
        let expectedGen = idleGeneration
        idleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.requestQueue.async { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                let shouldStop = (self.idleGeneration == expectedGen && self.activePromptID == nil)
                self.stateLock.unlock()
                if shouldStop {
                    self.tearDown(error: GeminiClientError.cancelled)
                }
            }
        }
        idleWorkItem = item
        stateLock.unlock()

        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + idleTimeoutSeconds,
            execute: item
        )
    }

    private func tearDown(error: Error) {
        let (proc, dir, waiters) = detachProcessState(failWaitersWith: error)
        for waiter in waiters {
            waiter(.failure(error))
        }
        cleanupDetached(process: proc, tempDir: dir)
    }

    private func detachProcessState(failWaitersWith error: Error) -> (Process?, URL?, [(Result<[String: Any], Error>) -> Void]) {
        stateLock.lock()
        idleGeneration += 1
        idleWorkItem?.cancel()
        idleWorkItem = nil
        let proc = process
        let dir = tempDir
        let waiters = Array(pendingWaiters.values)
        pendingWaiters.removeAll()
        process = nil
        stdinHandle = nil
        tempDir = nil
        activeAgyPath = nil
        isInitialized = false
        activeSessionID = nil
        activePromptID = nil
        activeChunks = []
        activeProgressToken = nil
        lastPromptActivityAt = nil
        stateLock.unlock()
        return (proc, dir, waiters)
    }

    private func cleanupDetached(process proc: Process?, tempDir dir: URL?) {
        if let proc, proc.isRunning {
            proc.terminate()
            proc.waitUntilExit()
        }
        if let dir {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}
