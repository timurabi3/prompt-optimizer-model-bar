import Foundation
import CodexModelBarCore

/// High-level coordinator for AI Model Recommendation and AI Prompt Optimization.
final class AdvisorService: @unchecked Sendable {
    private let client: GeminiCompleting

    init(client: GeminiCompleting = GeminiClient()) {
        self.client = client
    }

    func shutdown() {
        client.shutdown()
    }

    @discardableResult
    func recommendModel(
        for snapshot: PromptSnapshot,
        liveModels: [CodexModel],
        configuration: GeminiTaskConfiguration = AdvisorPreferences.evaluationConfig,
        databaseOverrideURL: URL? = ModelKnowledgeBase.defaultOverrideURL,
        completion: @escaping (Result<ModelRecommendation, Error>) -> Void
    ) -> GeminiRequestToken {
        let catalog = ModelKnowledgeBase.effectiveCatalog(
            for: snapshot.host,
            liveModels: liveModels,
            overrideURL: databaseOverrideURL
        )
        let messages = AdvisorPromptBuilder.buildEvaluationMessages(snapshot: snapshot, catalog: catalog)
        var effectiveConfig = configuration
        effectiveConfig.timeoutSeconds = configuration.effectiveTimeoutSeconds(
            promptCharacterCount: snapshot.promptText.count + (snapshot.conversationContext?.count ?? 0),
            isOptimization: false
        )
        let request = GeminiCompletionRequest(
            systemPrompt: messages.system,
            userPrompt: messages.user,
            configuration: effectiveConfig,
            temperature: 0.1,
            expectJSON: true
        )
        return client.complete(request) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let response):
                do {
                    let recommendation = try AdvisorPromptBuilder.parseRecommendation(
                        raw: response.text,
                        availableCatalog: catalog,
                        evaluatedByModel: "\(response.modelUsed) via \(response.transportUsed)",
                        latencySeconds: response.latencySeconds
                    )
                    completion(.success(recommendation))
                } catch {
                    completion(.failure(error))
                }
            }
        }
    }

    @discardableResult
    func optimizePrompt(
        for snapshot: PromptSnapshot,
        configuration: GeminiTaskConfiguration = AdvisorPreferences.optimizationConfig,
        completion: @escaping (Result<PromptOptimizationResult, Error>) -> Void
    ) -> GeminiRequestToken {
        let selectedAttachments = PromptMediaHelpers.selectAttachmentsForOptimization(
            from: snapshot.attachments,
            promptText: snapshot.promptText
        )
        let messages = AdvisorPromptBuilder.buildOptimizationMessages(snapshot: snapshot)
        var effectiveConfig = configuration
        effectiveConfig.timeoutSeconds = configuration.effectiveTimeoutSeconds(
            promptCharacterCount: snapshot.promptText.count + (snapshot.conversationContext?.count ?? 0),
            isOptimization: true
        )
        let request = GeminiCompletionRequest(
            systemPrompt: messages.system,
            userPrompt: messages.user,
            configuration: effectiveConfig,
            temperature: 0.2,
            expectJSON: true,
            images: selectedAttachments.visionImages
        )
        return client.complete(request) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let response):
                do {
                    let optimized = try AdvisorPromptBuilder.parseOptimization(
                        raw: response.text,
                        originalPrompt: snapshot.promptText,
                        optimizedByModel: "\(response.modelUsed) via \(response.transportUsed)",
                        latencySeconds: response.latencySeconds
                    )
                    completion(.success(optimized))
                } catch {
                    completion(.failure(error))
                }
            }
        }
    }
}
