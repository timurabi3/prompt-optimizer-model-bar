import XCTest
@testable import CodexModelBarCore

final class AdvisorCoreTests: XCTestCase {
    func testModelKnowledgeBaseFiltersAndEnrichesLiveCodexCatalog() {
        let live = [
            CodexModel(id: "gpt-6.2-sol", displayName: "GPT-6.2-Sol",
                       description: "Fast, go-to model", hidden: false,
                       supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"], defaultEffort: "low"),
            CodexModel(id: "gpt-6.1-terra", displayName: "GPT-6.1 Terra",
                       description: "Visual/efficient", hidden: false,
                       supportedEfforts: ["low", "medium", "high"], defaultEffort: "low"),
            CodexModel(id: "codex-auto-review", displayName: "Codex Auto Review",
                       description: "Internal review", hidden: true,
                       supportedEfforts: ["medium"]),
        ]

        let effective = ModelKnowledgeBase.effectiveCatalog(for: .codex, liveModels: live, overrideURL: nil)
        XCTAssertEqual(effective.map(\.id), ["gpt-6.2-sol", "gpt-6.1-terra"])
        XCTAssertEqual(effective[0].relativeUsageCost, 1.0)
        XCTAssertFalse(effective[0].benchmarks.isEmpty)
        XCTAssertEqual(effective[1].supportedEfforts, ["low", "medium", "high"])
    }

    func testModelKnowledgeBaseLoadsAndMergesUserOverrides() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let overrideURL = dir.appendingPathComponent("model-database.json")
        let custom = ModelProfile(
            id: "gpt-6.1-terra",
            displayName: "GPT-6.1 Terra",
            hostApps: [.codex],
            tier: .efficient,
            supportedEfforts: ["low", "medium", "high"],
            defaultEffort: "medium",
            contextWindow: 500_000,
            relativeUsageCost: 0.42,
            referencePricing: "Custom test override",
            benchmarks: ["CustomBench": "99%"],
            strengths: ["Custom strength"],
            weaknesses: [],
            bestFor: "Custom override test"
        )
        let data = try JSONEncoder().encode([custom])
        try data.write(to: overrideURL)

        let loaded = ModelKnowledgeBase.loadProfiles(overrideURL: overrideURL)
        let matched = try XCTUnwrap(loaded.first { $0.id == "gpt-6.1-terra" })
        XCTAssertEqual(matched.relativeUsageCost, 0.42)
        XCTAssertEqual(matched.benchmarks["CustomBench"], "99%")
    }

    func testEvaluationPromptIncludesLiveCatalogContextAndUsagePressure() {
        let snapshot = PromptSnapshot(
            host: .claudeDesktop,
            promptText: "Update retry delay in webhook.ts from 2s to 5s",
            currentModelID: "claude-opus-5-5",
            currentModelDisplayName: "Opus 5.5",
            currentEffort: "xhigh",
            usageNotice: "Usage: 99% of 5-hour limit, Resets at 3:00 PM",
            sessionTitle: "Fix webhook retries",
            conversationContext: "User: webhook.ts currently uses delayMs = 2000"
        )
        let catalog = ModelKnowledgeBase.effectiveCatalog(
            for: .claudeDesktop,
            liveModels: ModelKnowledgeBase.claudeDesktopCatalogModels(overrideURL: nil),
            overrideURL: nil
        )
        let messages = AdvisorPromptBuilder.buildEvaluationMessages(snapshot: snapshot, catalog: catalog)

        XCTAssertTrue(messages.system.contains("LEAST resource-intensive"))
        XCTAssertTrue(messages.system.contains("Do NOT execute"))
        XCTAssertTrue(messages.user.contains("Usage: 99% of 5-hour limit"))
        XCTAssertTrue(messages.user.contains("Fix webhook retries"))
        XCTAssertTrue(messages.user.contains("webhook.ts currently uses delayMs = 2000"))
        XCTAssertTrue(messages.system.contains("Resolve follow-ups before scoring"))
        XCTAssertTrue(messages.system.contains("Fast Tie-Break"))
        XCTAssertTrue(messages.user.contains("claude-haiku-5-5"))
        XCTAssertTrue(messages.user.contains("Terminal-Bench 4.0"))
        XCTAssertTrue(messages.user.contains("Update retry delay in webhook.ts"))
    }

    func testParseRecommendationHandlesMarkdownFencesAliasesAndEffortSnapping() throws {
        let catalog = ModelKnowledgeBase.effectiveCatalog(
            for: .codex,
            liveModels: [
                CodexModel(id: "gpt-6.1-terra", displayName: "GPT-6.1 Terra", supportedEfforts: ["low", "medium", "high"]),
                CodexModel(id: "gpt-6.2-sol", displayName: "GPT-6.2-Sol", supportedEfforts: ["low", "medium", "high", "xhigh"]),
            ],
            overrideURL: nil
        )

        let raw = """
        Here is my analysis:
        ```json
        {
          "recommended_model_id": "GPT-6.1 Terra",
          "reasoning_effort": "Extra High",
          "complexity": 3,
          "confidence": "High",
          "explanation": "The prompt requires straightforward changes to existing automation logic and does not justify a flagship model.",
          "key_factors": ["localized change", "no architectural risk"],
          "usage_impact": "0.5x baseline quota"
        }
        ```
        """
        let rec = try AdvisorPromptBuilder.parseRecommendation(
            raw: raw,
            availableCatalog: catalog,
            evaluatedByModel: "gemini-3.8-flash-medium",
            latencySeconds: 1.8
        )
        XCTAssertEqual(rec.recommendedModelID, "gpt-6.1-terra")
        XCTAssertEqual(rec.recommendedModelName, "GPT-6.1 Terra")
        // Effort snapped from xhigh -> high because live Terra fixture only exposes low/medium/high.
        XCTAssertEqual(rec.reasoningEffort, "high")
        XCTAssertEqual(rec.complexityScore, 3)
        XCTAssertEqual(rec.confidence, .high)
        XCTAssertEqual(rec.keyFactors, ["localized change", "no architectural risk"])
    }

    func testParseRecommendationRejectsUnknownModelOrMalformedJSONWithoutHeuristicFallback() {
        let catalog = ModelKnowledgeBase.effectiveCatalog(for: .claudeDesktop, liveModels: [], overrideURL: nil)

        let unknownModel = """
        {"recommended_model_id":"gpt-99-imaginary","reasoning_effort":"medium","complexity":5,"confidence":"High","explanation":"test"}
        """
        XCTAssertThrowsError(try AdvisorPromptBuilder.parseRecommendation(
            raw: unknownModel, availableCatalog: catalog, evaluatedByModel: "gemini", latencySeconds: 1
        )) { error in
            XCTAssertEqual(error as? AdvisorParseError, .unknownRecommendedModel("gpt-99-imaginary"))
        }

        XCTAssertThrowsError(try AdvisorPromptBuilder.parseRecommendation(
            raw: "not json at all", availableCatalog: catalog, evaluatedByModel: "gemini", latencySeconds: 1
        ))
    }

    func testOptimizationPromptAndParserPreserveIdentifiersAndLanguage() throws {
        let draft = "Fix timeout in https://api.example.com/v2/hooks inside `retryHandler()` auf Deutsch bitte"
        let snapshot = PromptSnapshot(host: .claudeDesktop, promptText: draft)
        let built = AdvisorPromptBuilder.buildOptimizationMessages(snapshot: snapshot)

        XCTAssertTrue(built.system.contains("Preserve All Technical Artifacts Verbatim"))
        XCTAssertTrue(built.system.contains("Preserve Language"))
        XCTAssertTrue(built.user.contains("https://api.example.com/v2/hooks"))

        let rawResponse = """
        {
          "optimized_prompt": "Behebe das Timeout-Problem in `retryHandler()` für den Endpunkt https://api.example.com/v2/hooks.\\n\\nAnforderungen:\\n- Bestehende Retry-Semantik beibehalten\\n- Abschließend Unit-Tests ausführen",
          "changes_summary": ["Added structured verification step", "Preserved URL, function identifier, and German phrasing"]
        }
        """
        let parsed = try AdvisorPromptBuilder.parseOptimization(
            raw: rawResponse,
            originalPrompt: draft,
            optimizedByModel: "gemini-4-neon-xhigh",
            latencySeconds: 4.2
        )
        XCTAssertTrue(parsed.optimizedPrompt.contains("https://api.example.com/v2/hooks"))
        XCTAssertTrue(parsed.optimizedPrompt.contains("retryHandler()"))
        XCTAssertEqual(parsed.changesSummary.count, 2)
    }

    func testClaudeModelParsingHandlesButtonTitlesEffortsAndProseMirrorEmptyValues() {
        let models = ModelKnowledgeBase.claudeDesktopCatalogModels(overrideURL: nil)

        let sonnetExtra = ClaudeModelParsing.selection(forButtonTitle: "Model: Sonnet 5.5 Extra", among: models)
        XCTAssertEqual(sonnetExtra.modelID, "claude-sonnet-5-5")
        XCTAssertEqual(sonnetExtra.effort, "xhigh")

        let opusHigh = ClaudeModelParsing.selection(forButtonTitle: "Model: Opus 5.5 High", among: models)
        XCTAssertEqual(opusHigh.modelID, "claude-opus-5-5")
        XCTAssertEqual(opusHigh.effort, "high")

        let haikuPlain = ClaudeModelParsing.selection(forButtonTitle: "Model: Haiku 5.5", among: models)
        XCTAssertEqual(haikuPlain.modelID, "claude-haiku-5-5")
        XCTAssertNil(haikuPlain.effort)

        XCTAssertEqual(ClaudeModelParsing.claudeMenuLabel(forEffortSlug: "xhigh"), "Extra")
        XCTAssertEqual(ClaudeModelParsing.claudeMenuLabel(forEffortSlug: "medium"), "Medium")

        XCTAssertEqual(ClaudeModelParsing.cleanComposerText(value: "\n", title: "Prompt", placeholder: "Type / for commands"), "")
        XCTAssertEqual(ClaudeModelParsing.cleanComposerText(value: "Type / for commands", title: "Prompt", placeholder: "Type / for commands"), "")
        XCTAssertEqual(ClaudeModelParsing.cleanComposerText(value: "Refactor auth", title: "Prompt", placeholder: "Type / for commands"), "Refactor auth")
    }

    func testGeminiTaskConfigurationResolvesModelAndReasoningLevels() {
        XCTAssertEqual(GeminiTaskConfiguration.defaultEvaluation.resolvedModelID, "gemini-4-hydrogen-medium")
        XCTAssertEqual(GeminiTaskConfiguration.defaultEvaluation.timeoutSeconds, 45)
        XCTAssertEqual(GeminiTaskConfiguration.defaultOptimization.resolvedModelID, "gemini-4-neon-xhigh")
        // Retired 3.8 Flash / Argon / gemini-flash remap cleanly to Gemini 4 Hydrogen, preserving XHigh.
        XCTAssertEqual(GeminiReasoningLevel.xhigh.resolvedModelID(baseModel: "gemini-3.8-flash"), "gemini-4-hydrogen-xhigh")
        XCTAssertEqual(GeminiReasoningLevel.medium.resolvedModelID(baseModel: "gemini-3.8-flash"), "gemini-4-hydrogen-medium")
        XCTAssertEqual(GeminiReasoningLevel.low.resolvedModelID(baseModel: "gemini-4-neon"), "gemini-4-neon-low")
        XCTAssertEqual(GeminiReasoningLevel.xhigh.resolvedModelID(baseModel: "gemini-4-hydrogen"), "gemini-4-hydrogen-xhigh")
        XCTAssertEqual(GeminiReasoningLevel.xhigh.resolvedModelID(baseModel: "gemini-4-carbon"), "gemini-4-carbon-high")
        XCTAssertEqual(GeminiReasoningLevel.xhigh.resolvedModelID(baseModel: "gemini-2.5-flash"), "gemini-2.5-flash")
        XCTAssertEqual(GeminiReasoningLevel.high.resolvedModelID(baseModel: "gemini-2.5-pro"), "gemini-2.5-pro")
    }

    func testRetiredGeminiAliasesRemapToGemini4HydrogenPreservingEffort() {
        XCTAssertEqual(GeminiReasoningLevel.xhigh.resolvedModelID(baseModel: "gemini-3.8-flash-high"), "gemini-4-hydrogen-high")
        XCTAssertEqual(GeminiReasoningLevel.xhigh.resolvedModelID(baseModel: "gemini-3.8-flash-low"), "gemini-4-hydrogen-low")
        XCTAssertEqual(GeminiReasoningLevel.high.resolvedModelID(baseModel: "gemini-4-argon"), "gemini-4-hydrogen-high")
        XCTAssertEqual(GeminiReasoningLevel.low.resolvedModelID(baseModel: "gemini-flash"), "gemini-4-hydrogen-low")
        XCTAssertEqual(GeminiModelAliases.canonicalBaseModel("gemini-3.8-flash-high"), "gemini-4-hydrogen")
        XCTAssertTrue(GeminiModelAliases.isRetiredAntigravityModel("gemini-3.8-flash-high"))
        XCTAssertTrue(GeminiModelAliases.isRetiredAntigravityModel("gemini-4-argon"))
        XCTAssertFalse(GeminiModelAliases.isRetiredAntigravityModel("gemini-pro-orchestrator-argon"))
        XCTAssertFalse(GeminiModelAliases.isRetiredAntigravityModel("gemini-2.5-flash"))

        let legacyConfig = GeminiTaskConfiguration(
            provider: .gemini,
            transport: .auto,
            model: "gemini-3.8-flash",
            reasoningLevel: .xhigh,
            endpointURL: "http://127.0.0.1:8099/v1",
            timeoutSeconds: 90
        )
        let migrated = GeminiModelAliases.migrateConfiguration(legacyConfig)
        XCTAssertTrue(migrated.didMigrate)
        XCTAssertEqual(migrated.config.model, "gemini-4-hydrogen")
        XCTAssertEqual(migrated.config.reasoningLevel, .xhigh)
        XCTAssertEqual(migrated.config.resolvedModelID, "gemini-4-hydrogen-xhigh")

        let suffixedConfig = GeminiTaskConfiguration(
            provider: .gemini,
            transport: .auto,
            model: "gemini-3.8-flash-low",
            reasoningLevel: .xhigh,
            endpointURL: "http://127.0.0.1:8099/v1",
            timeoutSeconds: 90
        )
        let migratedSuffixed = GeminiModelAliases.migrateConfiguration(suffixedConfig)
        XCTAssertTrue(migratedSuffixed.didMigrate)
        XCTAssertEqual(migratedSuffixed.config.model, "gemini-4-hydrogen")
        XCTAssertEqual(migratedSuffixed.config.reasoningLevel, .low)

        let currentConfig = GeminiTaskConfiguration.defaultEvaluation
        let notMigrated = GeminiModelAliases.migrateConfiguration(currentConfig)
        XCTAssertFalse(notMigrated.didMigrate)
        XCTAssertEqual(notMigrated.config, currentConfig)
    }

    func testClaudeCatalogContainsOnlyAnthropicModelsAndMigratesLegacyV1Database() throws {
        let claudeModels = ModelKnowledgeBase.claudeDesktopCatalogModels(overrideURL: nil)
        XCTAssertEqual(claudeModels.map(\.id), ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5", "claude-fable-5-2"])
        XCTAssertTrue(claudeModels.allSatisfy { $0.id.hasPrefix("claude-") })

        let codexEffective = ModelKnowledgeBase.effectiveCatalog(for: .codex, liveModels: [], overrideURL: nil)
        XCTAssertFalse(codexEffective.contains { $0.id.hasPrefix("claude-") })

        let claudeEffective = ModelKnowledgeBase.effectiveCatalog(for: .claudeDesktop, liveModels: [], overrideURL: nil)
        XCTAssertTrue(claudeEffective.allSatisfy { $0.id.hasPrefix("claude-") })

        // Test v1 raw-array migration preserves custom entries while upgrading built-in metadata.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("model-database.json")
        let customExtra = ModelProfile(
            id: "claude-custom-test",
            displayName: "Custom Claude",
            hostApps: [.claudeDesktop],
            tier: .efficient,
            supportedEfforts: ["medium", "high"],
            defaultEffort: "medium",
            contextWindow: 500_000,
            relativeUsageCost: 0.7,
            referencePricing: "Test",
            benchmarks: [:],
            strengths: [],
            weaknesses: [],
            bestFor: "Test"
        )
        let v1ArrayData = try JSONEncoder().encode([customExtra])
        try v1ArrayData.write(to: dbURL)

        ModelKnowledgeBase.ensureDefaultDatabaseFile(at: dbURL)

        let backupURL = dir.appendingPathComponent("model-database.v1.bak.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
        let upgradedData = try Data(contentsOf: dbURL)
        let upgradedDoc = try JSONDecoder().decode(ModelKnowledgeBase.ModelDatabaseDocument.self, from: upgradedData)
        XCTAssertEqual(upgradedDoc.schemaVersion, ModelKnowledgeBase.currentSchemaVersion)
        XCTAssertTrue(upgradedDoc.profiles.contains { $0.id == "claude-custom-test" })
        let sonnet = try XCTUnwrap(upgradedDoc.profiles.first { $0.id == "claude-sonnet-5-5" })
        XCTAssertEqual(sonnet.hostApps, [.claudeDesktop])
    }

    func testAdvisorProviderCatalogDefaultsAndLegacyDecoding() throws {
        XCTAssertEqual(AdvisorProvider.allCases.count, 7)
        XCTAssertEqual(AdvisorProvider.openai.defaultEndpoint, "https://api.openai.com/v1")
        XCTAssertEqual(AdvisorProvider.anthropic.defaultEndpoint, "https://api.anthropic.com/v1")
        XCTAssertEqual(AdvisorProvider.openrouter.defaultEndpoint, "https://openrouter.ai/api/v1")
        XCTAssertEqual(AdvisorProvider.deepseek.defaultEndpoint, "https://api.deepseek.com/v1")
        XCTAssertEqual(AdvisorProvider.ollama.defaultEndpoint, "http://127.0.0.1:11434/v1")

        XCTAssertTrue(AdvisorProvider.gemini.supportsTransportSelector)
        XCTAssertFalse(AdvisorProvider.openai.supportsTransportSelector)
        XCTAssertFalse(AdvisorProvider.anthropic.supportsTransportSelector)
        XCTAssertFalse(AdvisorProvider.ollama.requiresAPIKey)
        XCTAssertTrue(AdvisorProvider.anthropic.requiresAPIKey)

        // Legacy UserDefaults JSON without `"provider"` key decodes seamlessly to `.gemini` and remaps retired Flash 3.8.
        let legacyJSON = Data(#"""
        {"transport":"auto","model":"gemini-3.8-flash","reasoningLevel":"medium","endpointURL":"http://127.0.0.1:8099/v1","timeoutSeconds":45}
        """#.utf8)
        let decodedLegacy = try JSONDecoder().decode(GeminiTaskConfiguration.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.provider, .gemini)
        XCTAssertEqual(decodedLegacy.resolvedModelID, "gemini-4-hydrogen-medium")

        XCTAssertTrue(AdvisorProvider.gemini.curatedModels.contains("gemini-4-hydrogen"))
        XCTAssertTrue(AdvisorProvider.gemini.curatedModels.contains("gemini-4-carbon"))
        XCTAssertTrue(AdvisorProvider.gemini.curatedModels.contains("gemini-4-neon"))
        XCTAssertFalse(AdvisorProvider.gemini.curatedModels.contains("gemini-3.8-flash"))
        XCTAssertFalse(AdvisorProvider.gemini.curatedModels.contains("gemini-4-argon"))

        // Non-Gemini providers never append Gemini reasoning suffixes (`-high`, `-xhigh`) to model IDs.
        let openAIConfig = GeminiTaskConfiguration(
            provider: .openai,
            transport: .auto,
            model: "o4-mini",
            reasoningLevel: .high,
            endpointURL: "",
            timeoutSeconds: 45
        )
        XCTAssertEqual(openAIConfig.resolvedModelID, "o4-mini")
        XCTAssertEqual(openAIConfig.effectiveEndpointURL, "https://api.openai.com/v1")
        XCTAssertTrue(AdvisorProvider.supportsOpenAIReasoningEffort(modelID: "o4-mini"))
        XCTAssertTrue(AdvisorProvider.omitsTemperature(modelID: "o4-mini"))
        XCTAssertFalse(AdvisorProvider.supportsOpenAIReasoningEffort(modelID: "gpt-4.1"))
        XCTAssertFalse(AdvisorProvider.omitsTemperature(modelID: "gpt-4.1"))

        let anthropicConfig = GeminiTaskConfiguration(
            provider: .anthropic,
            transport: .auto,
            model: "claude-sonnet-4-6",
            reasoningLevel: .xhigh,
            endpointURL: "",
            timeoutSeconds: 120
        )
        XCTAssertEqual(anthropicConfig.resolvedModelID, "claude-sonnet-4-6")
        XCTAssertEqual(anthropicConfig.effectiveEndpointURL, "https://api.anthropic.com/v1")
    }

    func testPromptMediaHelpersSniffDecodeAndSelectionRules() {
        let jpegPayload = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        XCTAssertEqual(PromptMediaHelpers.sniffImageMimeType(from: jpegPayload, fallback: "image/png"), "image/jpeg")

        let pngPayload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(PromptMediaHelpers.sniffImageMimeType(from: pngPayload, fallback: "image/jpeg"), "image/png")

        let gifPayload = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])
        XCTAssertEqual(PromptMediaHelpers.sniffImageMimeType(from: gifPayload, fallback: "image/png"), "image/gif")

        let webpPayload = Data("RIFF\u{00}\u{00}\u{00}\u{00}WEBP".utf8)
        XCTAssertEqual(PromptMediaHelpers.sniffImageMimeType(from: webpPayload, fallback: "image/png"), "image/webp")

        // Antigravity wraps JPEG bytes in `data:image/png;base64,...` URIs; sniffing recovers image/jpeg.
        let mislabeledURI = "data:image/png;base64,\(jpegPayload.base64EncodedString())"
        let decoded = PromptMediaHelpers.decodeDataURIImage(mislabeledURI)
        XCTAssertEqual(decoded?.mimeType, "image/jpeg")
        XCTAssertEqual(decoded?.data, jpegPayload)

        XCTAssertEqual(PromptMediaHelpers.localFileURL(fromAXURL: "file:///tmp/screen%201.png")?.path, "/tmp/screen 1.png")
        XCTAssertEqual(PromptMediaHelpers.localFileURL(fromAXURL: "vscode-file://vscode-app/tmp/app.png")?.path, "/tmp/app.png")
        XCTAssertNil(PromptMediaHelpers.localFileURL(fromAXURL: "https://example.com/a.png"))

        XCTAssertTrue(PromptMediaHelpers.promptReferencesVisualContext("fix the bug in the attached screenshot"))
        XCTAssertTrue(PromptMediaHelpers.promptReferencesVisualContext("schau dir das Bild oben an"))
        XCTAssertTrue(PromptMediaHelpers.promptReferencesVisualContext("ekran görüntüsündeki hatayı düzelt"))
        XCTAssertFalse(PromptMediaHelpers.promptReferencesVisualContext("rename foo to bar in utils.swift"))

        let compImg = PromptAttachment(kind: .image, source: .composer, label: "composer.png", mimeType: "image/png", imageData: pngPayload)
        let chatImg = PromptAttachment(kind: .image, source: .conversation, label: "chat.jpg", mimeType: "image/jpeg", imageData: jpegPayload)
        let blobImg = PromptAttachment(kind: .image, source: .composer, label: "blob-preview", mimeType: "image/png", imageData: nil)
        let swiftFile = PromptAttachment(kind: .file, source: .composer, label: "AppController.swift")

        let nonVisual = PromptMediaHelpers.selectAttachmentsForOptimization(
            from: [compImg, chatImg, blobImg, swiftFile],
            promptText: "rename foo to bar in utils.swift"
        )
        XCTAssertEqual(nonVisual.visionImages, [compImg])
        XCTAssertEqual(nonVisual.metadataOnly, [chatImg, blobImg, swiftFile])

        let visual = PromptMediaHelpers.selectAttachmentsForOptimization(
            from: [compImg, chatImg, blobImg, swiftFile],
            promptText: "fix the error shown in the attached screenshot"
        )
        XCTAssertEqual(visual.visionImages, [compImg, chatImg])
        XCTAssertEqual(visual.metadataOnly, [blobImg, swiftFile])

        XCTAssertEqual(
            PromptMediaHelpers.parseAntigravityWorkspaceContext(windowTitle: "All my Ai Projects — Antigravity Settings"),
            "Workspace: All my Ai Projects · Active tab: Antigravity Settings"
        )
    }

    func testEvaluationAdaptiveContextBudgetAndCompactCatalog() {
        XCTAssertEqual(PromptMediaHelpers.recommendedEvaluationContextLimit(forDraft: "Go ahead with that."), 10_000)
        XCTAssertEqual(PromptMediaHelpers.recommendedEvaluationContextLimit(forDraft: String(repeating: "a", count: 400)), 5_000)
        XCTAssertEqual(PromptMediaHelpers.recommendedEvaluationContextLimit(forDraft: String(repeating: "a", count: 1_800)), 2_500)

        let catalog = ModelKnowledgeBase.effectiveCatalog(for: .claudeDesktop, liveModels: [], overrideURL: nil)
        let snapshot = PromptSnapshot(
            host: .claudeDesktop,
            promptText: "fix the screenshot bug",
            workspaceContext: "Workspace: 70_AI_Prompt_Advisor · Active tab: AdvisorService.swift",
            attachments: [
                PromptAttachment(kind: .image, source: .composer, label: "shot.png", mimeType: "image/png", imageData: Data([0x89, 0x50, 0x4E, 0x47])),
                PromptAttachment(kind: .file, source: .composer, label: "AdvisorService.swift"),
            ]
        )
        let messages = AdvisorPromptBuilder.buildEvaluationMessages(snapshot: snapshot, catalog: catalog)
        XCTAssertFalse(messages.user.contains("\n  \"id\" :"))
        XCTAssertTrue(messages.user.contains("claude-sonnet-5-5"))
        XCTAssertTrue(messages.user.contains("Terminal-Bench 4.0"))
        XCTAssertTrue(messages.user.contains("Workspace: 70_AI_Prompt_Advisor"))
        XCTAssertTrue(messages.user.contains("1 image(s)"))
        XCTAssertTrue(messages.user.contains("1 file(s)"))
    }

    func testOptimizationMessagesIncludeWorkspaceTargetModelAndAttachments() {
        let pngPayload = Data([0x89, 0x50, 0x4E, 0x47])
        let composerImage = PromptAttachment(kind: .image, source: .composer, label: "error-dialog.png", mimeType: "image/png", imageData: pngPayload, width: 800, height: 600)
        let metadataOnlyBlob = PromptAttachment(kind: .image, source: .composer, label: "clipboard-preview.png", mimeType: nil, imageData: nil)
        let attachedSwift = PromptAttachment(kind: .file, source: .composer, label: "AppController.swift")

        let snapshot = PromptSnapshot(
            host: .claudeDesktop,
            promptText: "Fix the error shown in the attached picture",
            currentModelID: "claude-sonnet-5-5",
            currentModelDisplayName: "Sonnet 5.5",
            currentEffort: "high",
            sessionTitle: "Fix dialog",
            conversationContext: "User: previously checked GeminiClient.swift",
            workspaceContext: "Workspace: All my Ai Projects · Active tab: AppController.swift",
            attachments: [composerImage, metadataOnlyBlob, attachedSwift]
        )
        let built = AdvisorPromptBuilder.buildOptimizationMessages(snapshot: snapshot)

        XCTAssertTrue(built.system.contains("Attached Images & Visual Context"))
        XCTAssertTrue(built.user.contains("Sonnet 5.5"))
        XCTAssertTrue(built.user.contains("high"))
        XCTAssertTrue(built.user.contains("Workspace: All my Ai Projects · Active tab: AppController.swift"))
        XCTAssertTrue(built.user.contains("error-dialog.png"))
        XCTAssertTrue(built.user.contains("clipboard-preview.png"))
        XCTAssertTrue(built.user.contains("AppController.swift"))
    }

    func testRecommendedAndEffectiveTimeoutsScaleWithModelEffortAndPromptSize() {
        let fastEval = GeminiTaskConfiguration.defaultEvaluation
        XCTAssertFalse(fastEval.isFixedReasoningModel)
        XCTAssertFalse(fastEval.isHeavyReasoningSelection)
        XCTAssertEqual(fastEval.recommendedMinimumTimeoutSeconds(isOptimization: false), 45)
        XCTAssertEqual(fastEval.effectiveTimeoutSeconds(promptCharacterCount: 500, isOptimization: false), 45)

        let orchestratorEval = GeminiTaskConfiguration(
            provider: .gemini,
            transport: .auto,
            model: "gemini-pro-orchestrator",
            reasoningLevel: .medium,
            endpointURL: "http://127.0.0.1:8099/v1",
            timeoutSeconds: 45
        )
        XCTAssertTrue(orchestratorEval.isFixedReasoningModel)
        XCTAssertTrue(orchestratorEval.isHeavyReasoningSelection)
        XCTAssertEqual(orchestratorEval.recommendedMinimumTimeoutSeconds(isOptimization: false), 120)
        XCTAssertEqual(orchestratorEval.recommendedMinimumTimeoutSeconds(isOptimization: true), 180)
        XCTAssertEqual(orchestratorEval.effectiveTimeoutSeconds(promptCharacterCount: 1_385, isOptimization: false), 120)
        XCTAssertGreaterThan(orchestratorEval.effectiveTimeoutSeconds(promptCharacterCount: 26_500, isOptimization: false), 160)

        let orchestratorNeon = GeminiTaskConfiguration(
            provider: .gemini,
            transport: .auto,
            model: "gemini-pro-orchestrator-neon",
            reasoningLevel: .low,
            endpointURL: "http://127.0.0.1:8099/v1",
            timeoutSeconds: 45
        )
        XCTAssertTrue(orchestratorNeon.isFixedReasoningModel)
        XCTAssertEqual(orchestratorNeon.recommendedMinimumTimeoutSeconds(isOptimization: false), 120)
        XCTAssertEqual(orchestratorNeon.recommendedMinimumTimeoutSeconds(isOptimization: true), 180)

        let neonXHigh = GeminiTaskConfiguration.defaultOptimization
        XCTAssertEqual(neonXHigh.recommendedMinimumTimeoutSeconds(isOptimization: false), 120)
        XCTAssertEqual(neonXHigh.recommendedMinimumTimeoutSeconds(isOptimization: true), 180)
        XCTAssertEqual(neonXHigh.effectiveTimeoutSeconds(promptCharacterCount: 500, isOptimization: true), 180)

        // Explicit short test timeouts (< 30s) remain intact.
        let testShort = GeminiTaskConfiguration(
            provider: .gemini,
            transport: .agyACP,
            model: "gemini-pro-orchestrator",
            reasoningLevel: .xhigh,
            endpointURL: "",
            timeoutSeconds: 20
        )
        XCTAssertEqual(testShort.effectiveTimeoutSeconds(promptCharacterCount: 30_000, isOptimization: true), 20)
    }

    func testOrchestratorTimeoutMigratesWhileDefaultEvaluationStaysUntouched() {
        let evalDefault = GeminiModelAliases.migrateConfiguration(.defaultEvaluation, isOptimization: false)
        XCTAssertFalse(evalDefault.didMigrate)
        XCTAssertEqual(evalDefault.config.timeoutSeconds, 45)

        let storedEval = GeminiTaskConfiguration(
            provider: .gemini,
            transport: .auto,
            model: "gemini-pro-orchestrator",
            reasoningLevel: .medium,
            endpointURL: "http://127.0.0.1:8099/v1",
            timeoutSeconds: 45
        )
        let migratedEval = GeminiModelAliases.migrateConfiguration(storedEval, isOptimization: false)
        XCTAssertTrue(migratedEval.didMigrate)
        XCTAssertEqual(migratedEval.config.timeoutSeconds, 120)

        let storedOpt = GeminiTaskConfiguration(
            provider: .gemini,
            transport: .auto,
            model: "gemini-pro-orchestrator",
            reasoningLevel: .xhigh,
            endpointURL: "http://127.0.0.1:8099/v1",
            timeoutSeconds: 120
        )
        let migratedOpt = GeminiModelAliases.migrateConfiguration(storedOpt, isOptimization: true)
        XCTAssertTrue(migratedOpt.didMigrate)
        XCTAssertEqual(migratedOpt.config.timeoutSeconds, 180)
    }
}
