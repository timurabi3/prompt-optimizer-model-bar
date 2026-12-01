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

    init(
        systemPrompt: String,
        userPrompt: String,
        configuration: GeminiTaskConfiguration,
        temperature: Double = 0.15,
        expectJSON: Bool = true
    ) {
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
        self.configuration = configuration
        self.temperature = temperature
        self.expectJSON = expectJSON
    }
}

struct GeminiCompletionResponse: Equatable, Sendable {
    let text: String
    let modelUsed: String
    let transportUsed: String
    let latencySeconds: Double
}

/// Thread-safe cancellation handle for in-flight HTTP or `agy acp` subprocess calls.
final class GeminiRequestToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var onCancelHandler: (() -> Void)?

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
        }
        lock.unlock()
        handler?()
    }
}

protocol GeminiCompleting: Sendable {
    @discardableResult
    func complete(
        _ request: GeminiCompletionRequest,
        completion: @escaping (Result<GeminiCompletionResponse, Error>) -> Void
    ) -> GeminiRequestToken
}

/// Executes completions against authorized Gemini integrations:
/// 1. Local / custom OpenAI-compatible proxies (e.g. `:8099` zcode-google-proxy, `:18094` ayra-antigravity-proxy)
/// 2. Authorized Antigravity CLI ACP (`agy acp`, supporting Gemini 4 Neon XHigh)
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
            DispatchQueue.main.async {
                completion(result)
            }
        }

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard !token.isCancelled else {
                finish(.failure(GeminiClientError.cancelled))
                return
            }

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
        let configured = request.configuration.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let tunnelSet = Set(Self.tunnelFallbackProxyEndpoints.map { $0.lowercased() })
        let primaryProxies = Self.uniqueNormalizedEndpoints(
            (configured.isEmpty || tunnelSet.contains(configured.lowercased()) ? [] : [configured]) + Self.macLocalProxyEndpoints
        )
        let primarySet = Set(primaryProxies.map { $0.lowercased() })
        let fallbackProxies = Self.uniqueNormalizedEndpoints(Self.tunnelFallbackProxyEndpoints + [configured])
            .filter { !primarySet.contains($0.lowercased()) }

        func runRemainingFallbacks(afterError err: Error) {
            guard !token.isCancelled else {
                completion(.failure(GeminiClientError.cancelled))
                return
            }
            for fallback in fallbackProxies {
                let offered = probeProxyModelsSync(baseURL: fallback, forceRefresh: false)
                if Self.proxySupportsModel(modelID, offered: offered) {
                    Log.info("gemini-route fallback=proxy endpoint=\(fallback) model=\(modelID) reason=\(err.localizedDescription)")
                    runOpenAICompatible(
                        baseURL: fallback,
                        request: request,
                        modelID: modelID,
                        started: started,
                        token: token,
                        completion: { proxyResult in
                            switch proxyResult {
                            case .success:
                                completion(proxyResult)
                            case .failure(let proxyErr):
                                if let apiKey = self.credentialReader(.geminiAPIKey), !token.isCancelled {
                                    Log.info("gemini-route fallback=gemini-api reason=\(proxyErr.localizedDescription)")
                                    self.runDirectGeminiAPI(apiKey: apiKey, request: request, modelID: modelID, started: started, token: token, completion: completion)
                                } else {
                                    completion(.failure(proxyErr))
                                }
                            }
                        }
                    )
                    return
                }
            }
            if let apiKey = self.credentialReader(.geminiAPIKey) {
                Log.info("gemini-route fallback=gemini-api reason=\(err.localizedDescription)")
                self.runDirectGeminiAPI(apiKey: apiKey, request: request, modelID: modelID, started: started, token: token, completion: completion)
            } else {
                completion(.failure(err))
            }
        }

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
                            if let agyPath = self.agyPathProvider() {
                                Log.info("gemini-route fallback=agy reason=\(err.localizedDescription)")
                                self.runAgyACP(agyPath: agyPath, request: request, modelID: modelID, started: started, token: token) { agyResult in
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

        // 2. Otherwise prefer local authorized Antigravity CLI (`agy acp`, fast on M5, supports Gemini 4 Neon XHigh).
        if let agyPath = agyPathProvider() {
            Log.info("gemini-route mode=auto transport=agy-acp model=\(modelID)")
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

        // 3. Fall back to tunneled proxy (:18094) or direct Google Gemini REST API.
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
                            if let apiKey = self.credentialReader(.geminiAPIKey), !token.isCancelled {
                                Log.info("gemini-route fallback=gemini-api reason=\(err.localizedDescription)")
                                self.runDirectGeminiAPI(apiKey: apiKey, request: request, modelID: modelID, started: started, token: token, completion: completion)
                            } else {
                                completion(.failure(err))
                            }
                        }
                    }
                )
                return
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

        let payload: [String: Any] = [
            "model": modelID,
            "max_tokens": 4096,
            "system": request.systemPrompt,
            "messages": [
                ["role": "user", "content": request.userPrompt],
            ],
            "temperature": request.temperature,
        ]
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
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-model-bar-agy-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            completion(.failure(GeminiClientError.transportFailed("Failed to create temp directory for agy: \(error.localizedDescription)")))
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: agyPath)
        process.currentDirectoryURL = tempDir
        process.arguments = [
            "acp",
            "--gemini-dir", tempDir.path,
            "--include-default-customizations=false",
            "--disable-telemetry",
        ]
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "\(home)/.gemini/bin:/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        let cleanup = {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            try? FileManager.default.removeItem(at: tempDir)
        }

        var timedOut = false
        let timeoutWork = DispatchWorkItem {
            timedOut = true
            cleanup()
        }
        token.setCancelHandler {
            timeoutWork.cancel()
            cleanup()
        }

        do {
            try process.run()
        } catch {
            cleanup()
            completion(.failure(GeminiClientError.transportFailed("Failed to launch agy: \(error.localizedDescription)")))
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + request.configuration.timeoutSeconds,
            execute: timeoutWork
        )

        defer {
            timeoutWork.cancel()
            cleanup()
        }

        func sendRPC(_ object: [String: Any]) -> Bool {
            guard var data = try? JSONSerialization.data(withJSONObject: object) else { return false }
            data.append(0x0A)
            do {
                try stdinPipe.fileHandleForWriting.write(contentsOf: data)
                return true
            } catch {
                return false
            }
        }

        let combinedPrompt = """
        [SYSTEM INSTRUCTIONS]
        \(request.systemPrompt)

        [TASK INPUT]
        \(request.userPrompt)
        """

        guard sendRPC([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "protocolVersion": 1,
                "clientCapabilities": [:] as [String: Any],
                "clientInfo": ["name": "CodexModelBar", "version": AppInfo.version],
            ],
        ]) else {
            completion(.failure(GeminiClientError.transportFailed("Failed writing ACP initialize request.")))
            return
        }

        let stdoutHandle = stdoutPipe.fileHandleForReading
        var lineBuffer = Data()
        var sessionID: String?
        var resolvedEffectiveModel = modelID
        var chunks: [String] = []
        var promptSent = false

        while !token.isCancelled && !timedOut {
            let chunk = stdoutHandle.availableData
            if chunk.isEmpty { break }
            lineBuffer.append(chunk)

            while let nl = lineBuffer.firstIndex(of: 0x0A) {
                let lineData = lineBuffer[lineBuffer.startIndex..<nl]
                lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
                guard !lineData.isEmpty,
                      let msg = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                    continue
                }

                // Refuse any tool permission request so Gemini strictly evaluates/optimizes text only.
                if let reqID = msg["id"], let method = msg["method"] as? String, method == "session/request_permission" {
                    _ = sendRPC([
                        "jsonrpc": "2.0",
                        "id": reqID,
                        "result": ["outcome": ["outcome": "cancelled"]],
                    ])
                    continue
                }

                if let msgID = msg["id"] as? Int {
                    if let rpcError = msg["error"] as? [String: Any] {
                        let errMsg = rpcError["message"] as? String ?? "ACP RPC error"
                        completion(.failure(GeminiClientError.transportFailed(errMsg)))
                        return
                    }
                    switch msgID {
                    case 1:
                        _ = sendRPC([
                            "jsonrpc": "2.0",
                            "id": 2,
                            "method": "session/new",
                            "params": ["cwd": tempDir.path, "mcpServers": [] as [Any]],
                        ])
                    case 2:
                        let result = msg["result"] as? [String: Any]
                        guard let sid = result?["sessionId"] as? String else {
                            completion(.failure(GeminiClientError.transportFailed("agy ACP returned no sessionId.")))
                            return
                        }
                        sessionID = sid
                        if let modelsBlock = result?["models"] as? [String: Any],
                           let avail = modelsBlock["availableModels"] as? [[String: Any]] {
                            let ids = avail.compactMap { $0["modelId"] as? String }
                            if let matched = Self.bestMatchingModelID(
                                requested: modelID,
                                available: ids,
                                preferredReasoning: request.configuration.reasoningLevel
                            ) {
                                resolvedEffectiveModel = matched
                            }
                        }
                        _ = sendRPC([
                            "jsonrpc": "2.0",
                            "id": 3,
                            "method": "session/set_model",
                            "params": ["sessionId": sid, "modelId": resolvedEffectiveModel],
                        ])
                    case 3:
                        guard let sid = sessionID, !promptSent else { break }
                        promptSent = true
                        _ = sendRPC([
                            "jsonrpc": "2.0",
                            "id": 4,
                            "method": "session/prompt",
                            "params": [
                                "sessionId": sid,
                                "prompt": [["type": "text", "text": combinedPrompt]],
                            ],
                        ])
                    case 4:
                        let text = chunks.joined()
                        let elapsed = Date().timeIntervalSince(started)
                        Log.info("gemini-complete transport=agy-acp model=\(resolvedEffectiveModel) latency-ms=\(Int(elapsed * 1000)) chars=\(text.count)")
                        completion(.success(GeminiCompletionResponse(
                            text: text,
                            modelUsed: resolvedEffectiveModel,
                            transportUsed: "Antigravity CLI (agy)",
                            latencySeconds: elapsed
                        )))
                        return
                    default:
                        break
                    }
                } else if msg["method"] as? String == "session/update",
                          let params = msg["params"] as? [String: Any],
                          let update = params["update"] as? [String: Any],
                          update["sessionUpdate"] as? String == "agent_message_chunk",
                          let content = update["content"] as? [String: Any],
                          content["type"] as? String == "text",
                          let textPart = content["text"] as? String {
                    chunks.append(textPart)
                }
            }
        }

        if token.isCancelled {
            completion(.failure(GeminiClientError.cancelled))
        } else if timedOut {
            completion(.failure(GeminiClientError.timeout(request.configuration.timeoutSeconds)))
        } else {
            let partial = chunks.joined()
            if !partial.isEmpty && promptSent {
                let elapsed = Date().timeIntervalSince(started)
                completion(.success(GeminiCompletionResponse(
                    text: partial,
                    modelUsed: resolvedEffectiveModel,
                    transportUsed: "Antigravity CLI (agy)",
                    latencySeconds: elapsed
                )))
            } else {
                completion(.failure(GeminiClientError.transportFailed("agy ACP exited unexpectedly (status \(process.terminationStatus)).")))
            }
        }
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

        var generationConfig: [String: Any] = ["temperature": request.temperature]
        if request.expectJSON {
            generationConfig["responseMimeType"] = "application/json"
        }
        let payload: [String: Any] = [
            "systemInstruction": ["parts": [["text": request.systemPrompt]]],
            "contents": [["role": "user", "parts": [["text": request.userPrompt]]]],
            "generationConfig": generationConfig,
        ]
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
            if let cached, Date().timeIntervalSince(cached.checkedAt) < 15 {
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
        var payload: [String: Any] = [
            "model": modelID,
            "messages": [
                ["role": "system", "content": request.systemPrompt],
                ["role": "user", "content": request.userPrompt],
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
