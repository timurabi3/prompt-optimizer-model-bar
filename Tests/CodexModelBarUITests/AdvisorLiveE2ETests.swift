import AppKit
import ApplicationServices
import XCTest
@testable import CodexModelBar
import CodexModelBarCore
import CodexNativeControls

/// Opt-in live end-to-end verification against real Gemini backends and the real
/// OpenAI Codex and Claude Desktop (Claude Code) macOS GUI applications.
///
/// Enable explicitly with `CODEX_MODEL_BAR_LIVE_E2E=1`. Default `swift test` skips these
/// so normal unit/UI test runs never mutate running desktop windows or depend on live network calls.
final class AdvisorLiveE2ETests: XCTestCase {
    private func requireLiveE2E() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["CODEX_MODEL_BAR_LIVE_E2E"] == "1",
            "Set CODEX_MODEL_BAR_LIVE_E2E=1 to run live Gemini + Desktop E2E tests."
        )
        if Thread.isMainThread {
            _ = NSApplication.shared
        } else {
            DispatchQueue.main.sync { _ = NSApplication.shared }
        }
    }

    func testLiveGeminiEvaluationDifferentiatesComplexity() throws {
        try requireLiveE2E()

        let loadedModels = ModelCatalogService().loadCachedModels()
        let codexModels = loadedModels.isEmpty
            ? ModelKnowledgeBase.builtInProfiles.filter { $0.hostApps.contains(.codex) && !$0.legacy }.map { $0.asCodexModel() }
            : loadedModels
        let service = AdvisorService()

        let followUp = "Go ahead with that."
        let simpleSnapshot = PromptSnapshot(
            host: .codex,
            promptText: followUp,
            conversationContext: "User: Fix the typo 'teh' -> 'the' in the docstring comment of formatDate() in DateUtils.swift."
        )
        let complexSnapshot = PromptSnapshot(
            host: .codex,
            promptText: followUp,
            conversationContext: """
            User: Plan a lock-free distributed rate limiter across four stateless Go services with Redis Lua scripts             and PostgreSQL audit trails. Cover clock skew, replay, split-brain failover, and chaos tests under bursts.
            Assistant: The plan must preserve atomic failover and prevent quota overshoot under concurrent traffic.             The user still needs implementation and verification across all four services.
            User: Keep the current API stable. No global lock or downtime during migration.
            """
        )

        let simpleRec = try awaitRecommend(service: service, snapshot: simpleSnapshot, liveModels: codexModels, timeout: 90)
        let complexRec = try awaitRecommend(service: service, snapshot: complexSnapshot, liveModels: codexModels, timeout: 90)

        print(String(
            format: "[E2E-EVAL-SIMPLE] model=%@ effort=%@ complexity=%d/10 confidence=%@ by=%@ latency=%.2fs explanation=%@",
            simpleRec.recommendedModelID,
            simpleRec.reasoningEffort,
            simpleRec.complexityScore,
            simpleRec.confidence.rawValue,
            simpleRec.evaluatedByModel,
            simpleRec.latencySeconds,
            simpleRec.explanation
        ))
        print(String(
            format: "[E2E-EVAL-COMPLEX] model=%@ effort=%@ complexity=%d/10 confidence=%@ by=%@ latency=%.2fs explanation=%@",
            complexRec.recommendedModelID,
            complexRec.reasoningEffort,
            complexRec.complexityScore,
            complexRec.confidence.rawValue,
            complexRec.evaluatedByModel,
            complexRec.latencySeconds,
            complexRec.explanation
        ))

        let selectableIDs = Set(codexModels.filter { !$0.hidden }.map(\.id))
        XCTAssertTrue(selectableIDs.contains(simpleRec.recommendedModelID))
        XCTAssertTrue(selectableIDs.contains(complexRec.recommendedModelID))
        XCTAssertLessThanOrEqual(simpleRec.complexityScore, 4, "Simple docstring typo should score low complexity")
        XCTAssertGreaterThanOrEqual(complexRec.complexityScore, 7, "Distributed lock-free rate limiter should score high complexity")
        XCTAssertGreaterThan(complexRec.complexityScore, simpleRec.complexityScore)
        XCTAssertNotEqual(simpleRec.recommendedModelID, "gpt-6.2-astra", "Simple typo should not burn flagship quota")
    }

    func testLiveGeminiOptimizationWithGemini4NeonXHigh() throws {
        try requireLiveE2E()

        let service = AdvisorService()
        let original = """
        bitte refactor ClaudeDesktopModelSwitcher.performApply in /workspace/demo-project/Sources/Switcher.swift \
        damit webhook retries gegen https://api.example.invalid/v2/webhooks exponential backoff nutzen. \
        do not add external dependencies and dont break existing AX tests.
        """
        let snapshot = PromptSnapshot(host: .claudeDesktop, promptText: original)
        let opt = try awaitOptimize(
            service: service,
            snapshot: snapshot,
            configuration: .defaultOptimization,
            timeout: 90
        )

        print(String(
            format: "[E2E-OPT] by=%@ latency=%.2fs origChars=%d optChars=%d changes=%@",
            opt.optimizedByModel,
            opt.latencySeconds,
            original.count,
            opt.optimizedPrompt.count,
            opt.changesSummary.joined(separator: " | ")
        ))

        XCTAssertTrue(opt.optimizedByModel.contains("gemini-4-neon"), "Expected Gemini 4 Neon, got \(opt.optimizedByModel)")
        XCTAssertFalse(opt.optimizedPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertTrue(opt.optimizedPrompt.contains("ClaudeDesktopModelSwitcher.performApply"))
        XCTAssertTrue(opt.optimizedPrompt.contains("/workspace/demo-project/Sources/Switcher.swift"))
        XCTAssertTrue(opt.optimizedPrompt.contains("https://api.example.invalid/v2/webhooks"))
        XCTAssertTrue(opt.optimizedPrompt.localizedCaseInsensitiveContains("dependencies"))
        XCTAssertNotEqual(opt.optimizedPrompt, original)
    }

    func testLiveMigratedFlashXHighRecommendAndOptimize() throws {
        try requireLiveE2E()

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
        XCTAssertEqual(migrated.config.resolvedModelID, "gemini-4-hydrogen-xhigh")

        let service = AdvisorService()

        let codexModels = ModelKnowledgeBase.builtInProfiles
            .filter { $0.hostApps.contains(.codex) && !$0.legacy }
            .map { $0.asCodexModel() }
        let codexSnapshot = PromptSnapshot(
            host: .codex,
            promptText: "Rename helper variable tmpVal to parsedHeader in helper.swift without changing behavior."
        )
        let codexRec = try awaitRecommend(
            service: service,
            snapshot: codexSnapshot,
            liveModels: codexModels,
            configuration: legacyConfig,
            timeout: 90
        )
        print("[E2E-FLASH-MIGRATED-CODEX-REC] by=\(codexRec.evaluatedByModel) rec=\(codexRec.recommendedModelID) effort=\(codexRec.reasoningEffort) latency=\(String(format: "%.2f", codexRec.latencySeconds))s")
        XCTAssertTrue(codexRec.evaluatedByModel.contains("gemini-4-hydrogen-xhigh"), "Expected gemini-4-hydrogen-xhigh, got \(codexRec.evaluatedByModel)")

        let agModels = ModelKnowledgeBase.antigravityCatalogModels(overrideURL: nil)
        let agSnapshot = PromptSnapshot(
            host: .antigravityIDE,
            promptText: "Design a multi-service distributed locking protocol with fencing tokens and failover tests.",
            currentModelID: "ag-gemini-4-hydrogen",
            currentEffort: "low"
        )
        let agRec = try awaitRecommend(
            service: service,
            snapshot: agSnapshot,
            liveModels: agModels,
            configuration: migrated.config,
            timeout: 90
        )
        print("[E2E-FLASH-MIGRATED-AG-REC] by=\(agRec.evaluatedByModel) rec=\(agRec.recommendedModelID) effort=\(agRec.reasoningEffort) latency=\(String(format: "%.2f", agRec.latencySeconds))s")
        XCTAssertTrue(agRec.evaluatedByModel.contains("gemini-4-hydrogen-xhigh"), "Expected gemini-4-hydrogen-xhigh, got \(agRec.evaluatedByModel)")
        XCTAssertTrue(agModels.contains { $0.id == agRec.recommendedModelID })

        let optDraft = "fix retry loop in https://api.example.invalid/v1/jobs inside jobRunner.swift without adding packages"
        let optSnapshot = PromptSnapshot(host: .antigravityIDE, promptText: optDraft)
        let opt = try awaitOptimize(
            service: service,
            snapshot: optSnapshot,
            configuration: legacyConfig,
            timeout: 90
        )
        print("[E2E-FLASH-MIGRATED-OPT] by=\(opt.optimizedByModel) latency=\(String(format: "%.2f", opt.latencySeconds))s chars=\(opt.optimizedPrompt.count)")
        XCTAssertTrue(opt.optimizedByModel.contains("gemini-4-hydrogen-xhigh"), "Expected gemini-4-hydrogen-xhigh, got \(opt.optimizedByModel)")
        XCTAssertTrue(opt.optimizedPrompt.contains("https://api.example.invalid/v1/jobs"))
        XCTAssertTrue(opt.optimizedPrompt.contains("jobRunner.swift"))
    }

    func testLiveWarmRecommendationLatencyAndMultimodalOptimization() throws {
        try requireLiveE2E()

        let service = AdvisorService()
        defer { service.shutdown() }

        let codexModels = ModelKnowledgeBase.builtInProfiles
            .filter { $0.hostApps.contains(.codex) && !$0.legacy }
            .map { $0.asCodexModel() }

        let simpleSnap = PromptSnapshot(
            host: .codex,
            promptText: "Go ahead with that.",
            conversationContext: "User: Fix the typo 'teh' -> 'the' in the docstring comment of formatDate() in DateUtils.swift."
        )
        let simpleRec = try awaitRecommend(
            service: service,
            snapshot: simpleSnap,
            liveModels: codexModels,
            configuration: .defaultEvaluation,
            timeout: 45
        )
        print("[E2E-WARM-REC-1-SIMPLE] by=\(simpleRec.evaluatedByModel) rec=\(simpleRec.recommendedModelID)/\(simpleRec.reasoningEffort) c=\(simpleRec.complexityScore) latency=\(String(format: "%.2f", simpleRec.latencySeconds))s")
        XCTAssertLessThanOrEqual(simpleRec.complexityScore, 3)
        XCTAssertEqual(simpleRec.recommendedModelID, "gpt-6-luna")

        let complexSnap = PromptSnapshot(
            host: .codex,
            promptText: "Go ahead with that.",
            conversationContext: """
            User: Plan a lock-free distributed rate limiter across four stateless Go services with Redis Lua scripts and PostgreSQL audit trails. Cover clock skew, replay, split-brain failover, and chaos tests under bursts.
            Assistant: Implementation and verification remain across all four services. Keep API backward-compatible with zero downtime.
            """
        )
        let complexRec = try awaitRecommend(
            service: service,
            snapshot: complexSnap,
            liveModels: codexModels,
            configuration: .defaultEvaluation,
            timeout: 45
        )
        print("[E2E-WARM-REC-2-COMPLEX] by=\(complexRec.evaluatedByModel) rec=\(complexRec.recommendedModelID)/\(complexRec.reasoningEffort) c=\(complexRec.complexityScore) latency=\(String(format: "%.2f", complexRec.latencySeconds))s")
        XCTAssertGreaterThanOrEqual(complexRec.complexityScore, 7)
        XCTAssertEqual(complexRec.recommendedModelID, "gpt-6.2-astra")
        XCTAssertLessThan(complexRec.latencySeconds, 15.0, "Warm agy recommendation should complete well under 15s")

        let redPNG = try makeSolidPNGData(width: 16, height: 16, color: NSColor(red: 1, green: 0, blue: 0, alpha: 1))
        let imgAttachment = PromptAttachment(
            kind: .image,
            source: .composer,
            label: "color-sample.png",
            mimeType: "image/png",
            imageData: redPNG,
            width: 16,
            height: 16
        )
        let optSnap = PromptSnapshot(
            host: .antigravityIDE,
            promptText: "Make the button match the color in the attached picture",
            workspaceContext: "Workspace: DemoApp · Active tab: ButtonStyle.swift",
            attachments: [imgAttachment]
        )
        let opt = try awaitOptimize(
            service: service,
            snapshot: optSnap,
            configuration: .defaultOptimization,
            timeout: 120
        )
        print("[E2E-MULTIMODAL-OPT] by=\(opt.optimizedByModel) latency=\(String(format: "%.2f", opt.latencySeconds))s prompt=\(opt.optimizedPrompt)")
        XCTAssertTrue(opt.optimizedPrompt.localizedCaseInsensitiveContains("red"), "Expected multimodal vision to detect red color in attached PNG; got: \(opt.optimizedPrompt)")
        let preservesAttachmentRef = opt.optimizedPrompt.localizedCaseInsensitiveContains("image")
            || opt.optimizedPrompt.localizedCaseInsensitiveContains("picture")
            || opt.optimizedPrompt.localizedCaseInsensitiveContains("attach")
            || opt.optimizedPrompt.localizedCaseInsensitiveContains("color-sample")
        XCTAssertTrue(preservesAttachmentRef, "Expected optimized prompt to preserve attachment reference; got: \(opt.optimizedPrompt)")
    }

    private func makeSolidPNGData(width: Int, height: Int, color: NSColor) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testLiveCodexDesktopRoundTrip() throws {
        try requireLiveE2E()
        XCTAssertTrue(AX.isTrusted, "Accessibility access must be granted to run Desktop E2E tests")

        let codex = try XCTUnwrap(
            NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.codexBundleID).first(where: { !$0.isTerminated }),
            "OpenAI Codex Desktop (com.openai.codex) must be running"
        )
        let bounds = try XCTUnwrap(
            standardWindowBounds(pid: codex.processIdentifier) { _ in true },
            "Codex Desktop must have an open standard window"
        )
        let activateExp = expectation(description: "activate-codex")
        AX.enqueueAction {
            _ = CodexInputFocus.activate(codex) { true }
            CodexWindowTracker.raise(windowAt: bounds, pid: codex.processIdentifier)
            DispatchQueue.main.async { activateExp.fulfill() }
        }
        _ = XCTWaiter.wait(for: [activateExp], timeout: 5)
        let models = ModelCatalogService().loadCachedModels()
        XCTAssertFalse(models.isEmpty)

        let originalSnapshot = try XCTUnwrap(
            readSnapshotSync(host: .codex, bounds: bounds, pid: codex.processIdentifier, models: models, includeContext: true),
            "Could not read initial Codex composer snapshot"
        )
        print("[E2E-CODEX-INIT] model=\(originalSnapshot.currentModelID ?? "nil") effort=\(originalSnapshot.currentEffort ?? "nil") draftChars=\(originalSnapshot.promptText.count) title=\(originalSnapshot.sessionTitle ?? "")")

        defer {
            _ = replaceDraftSync(
                with: originalSnapshot.promptText,
                expectedOriginal: nil,
                force: true,
                host: .codex,
                bounds: bounds,
                app: codex,
                models: models
            )
            if let origModel = originalSnapshot.currentModelID {
                restoreCodexSelection(modelID: origModel, effort: originalSnapshot.currentEffort, bounds: bounds, codex: codex, models: models)
            }
        }

        let probeDraft = "Rename local helper variable tmpVal to parsedHeader in helper.swift while keeping behavior identical."
        switch replaceDraftSync(with: probeDraft, expectedOriginal: originalSnapshot.promptText, force: true, host: .codex, bounds: bounds, app: codex, models: models) {
        case .replaced:
            break
        case let other:
            XCTFail("Failed replacing Codex draft with test prompt: \(other)")
        }

        let updatedSnapshot = try XCTUnwrap(
            readSnapshotSync(host: .codex, bounds: bounds, pid: codex.processIdentifier, models: models, includeContext: true)
        )
        XCTAssertTrue(updatedSnapshot.promptText.contains("tmpVal"))
        XCTAssertTrue(updatedSnapshot.promptText.contains("parsedHeader"))

        let advisor = AdvisorService()
        let rec = try awaitRecommend(service: advisor, snapshot: updatedSnapshot, liveModels: models, timeout: 45)
        print("[E2E-CODEX-REC] model=\(rec.recommendedModelID) effort=\(rec.reasoningEffort) complexity=\(rec.complexityScore)/10 latency=\(String(format: "%.2f", rec.latencySeconds))s")
        XCTAssertTrue(models.contains { $0.id == rec.recommendedModelID })

        let alternateModelID = (originalSnapshot.currentModelID == "gpt-6.1-terra") ? "gpt-6.2-sol" : "gpt-6.1-terra"
        let alternateEffort = "medium"
        let alternateModel = try XCTUnwrap(models.first { $0.id == alternateModelID })
        try switchCodexAndVerify(to: alternateModel, effort: alternateEffort, bounds: bounds, codex: codex, models: models)
        print("[E2E-CODEX-SWITCH] switched live Codex composer to \(alternateModel.id) \(alternateEffort)")

        let opt = try awaitOptimize(service: advisor, snapshot: updatedSnapshot, timeout: 90)
        print("[E2E-CODEX-OPT] by=\(opt.optimizedByModel) latency=\(String(format: "%.2f", opt.latencySeconds))s optChars=\(opt.optimizedPrompt.count)")
        switch replaceDraftSync(with: opt.optimizedPrompt, expectedOriginal: probeDraft, force: true, host: .codex, bounds: bounds, app: codex, models: models) {
        case .replaced:
            break
        case let other:
            XCTFail("Failed replacing Codex composer with optimized prompt: \(other)")
        }
        let afterOptSnapshot = try XCTUnwrap(
            readSnapshotSync(host: .codex, bounds: bounds, pid: codex.processIdentifier, models: models, includeContext: false)
        )
        XCTAssertTrue(afterOptSnapshot.promptText.contains("parsedHeader"), "Optimized prompt must stay unsent in Codex composer")

        // Verify explicit restoration succeeds cleanly.
        switch replaceDraftSync(with: originalSnapshot.promptText, expectedOriginal: nil, force: true, host: .codex, bounds: bounds, app: codex, models: models) {
        case .replaced:
            break
        case let other:
            XCTFail("Failed restoring original Codex draft: \(other)")
        }
        if let origModel = originalSnapshot.currentModelID {
            restoreCodexSelection(modelID: origModel, effort: originalSnapshot.currentEffort, bounds: bounds, codex: codex, models: models)
        }
        let restored = try XCTUnwrap(
            readSnapshotSync(host: .codex, bounds: bounds, pid: codex.processIdentifier, models: models, includeContext: false)
        )
        XCTAssertEqual(restored.promptText, originalSnapshot.promptText)
        XCTAssertEqual(restored.currentModelID, originalSnapshot.currentModelID)
        XCTAssertEqual(restored.currentEffort, originalSnapshot.currentEffort)
    }

    func testLiveClaudeDesktopClaudeCodeRoundTrip() throws {
        try requireLiveE2E()
        XCTAssertTrue(AX.isTrusted, "Accessibility access must be granted to run Desktop E2E tests")

        let claude = try XCTUnwrap(
            NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.claudeBundleID).first(where: { !$0.isTerminated }),
            "Claude Desktop (com.anthropic.claudefordesktop) must be running"
        )
        let bounds = try XCTUnwrap(
            standardWindowBounds(pid: claude.processIdentifier) { ClaudeDesktopUI.isClaudeCodeWindow($0) },
            "Claude Desktop must have a Claude Code window active"
        )
        let models = ModelKnowledgeBase.claudeDesktopCatalogModels()

        let originalSnapshot = try XCTUnwrap(
            readSnapshotSync(host: .claudeDesktop, bounds: bounds, pid: claude.processIdentifier, models: models, includeContext: true),
            "Could not read initial Claude Code snapshot"
        )
        print("[E2E-CLAUDE-INIT] model=\(originalSnapshot.currentModelID ?? "nil") effort=\(originalSnapshot.currentEffort ?? "nil") usage=\(originalSnapshot.usageNotice ?? "none") draftChars=\(originalSnapshot.promptText.count) title=\(originalSnapshot.sessionTitle ?? "")")

        let switcher = ClaudeDesktopModelSwitcher()
        defer {
            _ = replaceDraftSync(
                with: originalSnapshot.promptText,
                expectedOriginal: nil,
                force: true,
                host: .claudeDesktop,
                bounds: bounds,
                app: claude,
                models: models
            )
            if originalSnapshot.currentModelID != nil || originalSnapshot.currentEffort != nil {
                _ = applyClaudeSync(
                    switcher: switcher,
                    modelID: originalSnapshot.currentModelID,
                    effort: originalSnapshot.currentEffort,
                    models: models,
                    claude: claude,
                    bounds: bounds
                )
            }
        }

        let probeDraft = "Fix an off-by-one bounds check in parseHeader() inside header_parser.ts without modifying public exports."
        switch replaceDraftSync(with: probeDraft, expectedOriginal: originalSnapshot.promptText, force: true, host: .claudeDesktop, bounds: bounds, app: claude, models: models) {
        case .replaced:
            break
        case let other:
            XCTFail("Failed replacing Claude Code draft: \(other)")
        }

        let updatedSnapshot = try XCTUnwrap(
            readSnapshotSync(host: .claudeDesktop, bounds: bounds, pid: claude.processIdentifier, models: models, includeContext: true)
        )
        XCTAssertTrue(updatedSnapshot.promptText.contains("parseHeader()"))
        XCTAssertTrue(updatedSnapshot.promptText.contains("header_parser.ts"))

        let advisor = AdvisorService()
        let rec = try awaitRecommend(service: advisor, snapshot: updatedSnapshot, liveModels: models, timeout: 45)
        print("[E2E-CLAUDE-REC] model=\(rec.recommendedModelID) effort=\(rec.reasoningEffort) complexity=\(rec.complexityScore)/10 latency=\(String(format: "%.2f", rec.latencySeconds))s")
        XCTAssertTrue(models.contains { $0.id == rec.recommendedModelID })

        let alternateEffort = (originalSnapshot.currentEffort == "medium") ? "high" : "medium"
        let effortResult = applyClaudeSync(
            switcher: switcher,
            modelID: originalSnapshot.currentModelID,
            effort: alternateEffort,
            models: models,
            claude: claude,
            bounds: bounds
        )
        switch effortResult {
        case .switched(let sel), .alreadyCurrent(let sel):
            XCTAssertEqual(sel.effort, alternateEffort)
        case let other:
            XCTFail("Failed switching Claude Code effort: \(other)")
        }

        let alternateModelID = (originalSnapshot.currentModelID == "claude-haiku-5-5") ? "claude-sonnet-5-5" : "claude-haiku-5-5"
        let modelResult = applyClaudeSync(
            switcher: switcher,
            modelID: alternateModelID,
            effort: nil,
            models: models,
            claude: claude,
            bounds: bounds
        )
        switch modelResult {
        case .switched(let sel), .alreadyCurrent(let sel):
            XCTAssertEqual(sel.modelID, alternateModelID)
            print("[E2E-CLAUDE-SWITCH] switched live Claude Code to model=\(sel.modelID ?? "nil") effort=\(sel.effort ?? "nil")")
        case let other:
            XCTFail("Failed switching Claude Code model: \(other)")
        }

        let opt = try awaitOptimize(service: advisor, snapshot: updatedSnapshot, timeout: 90)
        print("[E2E-CLAUDE-OPT] by=\(opt.optimizedByModel) latency=\(String(format: "%.2f", opt.latencySeconds))s optChars=\(opt.optimizedPrompt.count)")
        switch replaceDraftSync(with: opt.optimizedPrompt, expectedOriginal: probeDraft, force: true, host: .claudeDesktop, bounds: bounds, app: claude, models: models) {
        case .replaced:
            break
        case let other:
            XCTFail("Failed replacing Claude Code composer with optimized prompt: \(other)")
        }
        let afterOptSnapshot = try XCTUnwrap(
            readSnapshotSync(host: .claudeDesktop, bounds: bounds, pid: claude.processIdentifier, models: models, includeContext: false)
        )
        XCTAssertTrue(afterOptSnapshot.promptText.contains("parseHeader"), "Optimized prompt must remain unsent in Claude Code")

        // Restore original state and verify.
        switch replaceDraftSync(with: originalSnapshot.promptText, expectedOriginal: nil, force: true, host: .claudeDesktop, bounds: bounds, app: claude, models: models) {
        case .replaced:
            break
        case let other:
            XCTFail("Failed restoring original Claude Code draft: \(other)")
        }
        let restoreResult = applyClaudeSync(
            switcher: switcher,
            modelID: originalSnapshot.currentModelID,
            effort: originalSnapshot.currentEffort,
            models: models,
            claude: claude,
            bounds: bounds
        )
        switch restoreResult {
        case .switched, .alreadyCurrent:
            break
        case let other:
            XCTFail("Failed restoring original Claude Code selection: \(other)")
        }
        let restored = try XCTUnwrap(
            readSnapshotSync(host: .claudeDesktop, bounds: bounds, pid: claude.processIdentifier, models: models, includeContext: false)
        )
        XCTAssertEqual(restored.promptText, originalSnapshot.promptText)
        XCTAssertEqual(restored.currentModelID, originalSnapshot.currentModelID)
        XCTAssertEqual(restored.currentEffort, originalSnapshot.currentEffort)
    }

    // MARK: - Sync Helpers

    private func awaitRecommend(
        service: AdvisorService,
        snapshot: PromptSnapshot,
        liveModels: [CodexModel],
        configuration: GeminiTaskConfiguration = AdvisorPreferences.evaluationConfig,
        timeout: TimeInterval
    ) throws -> ModelRecommendation {
        let exp = expectation(description: "recommend")
        var output: Result<ModelRecommendation, Error>?
        service.recommendModel(for: snapshot, liveModels: liveModels, configuration: configuration) { result in
            output = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: timeout)
        return try XCTUnwrap(output).get()
    }

    private func awaitOptimize(
        service: AdvisorService,
        snapshot: PromptSnapshot,
        configuration: GeminiTaskConfiguration = AdvisorPreferences.optimizationConfig,
        timeout: TimeInterval
    ) throws -> PromptOptimizationResult {
        let exp = expectation(description: "optimize")
        var output: Result<PromptOptimizationResult, Error>?
        service.optimizePrompt(for: snapshot, configuration: configuration) { result in
            output = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: timeout)
        return try XCTUnwrap(output).get()
    }

    private func standardWindowBounds(pid: pid_t, filter: @escaping (AXUIElement) -> Bool) -> CGRect? {
        var result: CGRect?
        let exp = expectation(description: "standard-window-bounds")
        AX.enqueueAction {
            AX.enableWebAccessibility(pid: pid)
            let windows: [AXUIElement] = AX.attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute) ?? []
            for win in windows where AX.string(win, kAXSubroleAttribute) == kAXStandardWindowSubrole as String {
                guard let frame = CodexWindowTracker.axFrame(win),
                      frame.width >= 480, frame.height >= 360,
                      filter(win) else { continue }
                result = frame
                break
            }
            DispatchQueue.main.async { exp.fulfill() }
        }
        _ = XCTWaiter.wait(for: [exp], timeout: 10)
        return result
    }

    private func readSnapshotSync(
        host: TargetHostApp,
        bounds: CGRect?,
        pid: pid_t,
        models: [CodexModel],
        includeContext: Bool
    ) -> PromptSnapshot? {
        var snapshot: PromptSnapshot?
        let exp = expectation(description: "read-snapshot")
        AX.enqueueAction {
            snapshot = DesktopPromptBridge.readPromptSnapshot(
                host: host,
                windowBounds: bounds,
                pid: pid,
                models: models,
                includeContext: includeContext
            )
            DispatchQueue.main.async { exp.fulfill() }
        }
        _ = XCTWaiter.wait(for: [exp], timeout: 15)
        return snapshot
    }

    private func replaceDraftSync(
        with newText: String,
        expectedOriginal: String?,
        force: Bool,
        host: TargetHostApp,
        bounds: CGRect?,
        app: NSRunningApplication,
        models: [CodexModel]
    ) -> DesktopPromptBridge.DraftReplaceResult {
        var outcome: DesktopPromptBridge.DraftReplaceResult = .failed("Not run")
        let exp = expectation(description: "replace-draft")
        AX.enqueueAction {
            outcome = DesktopPromptBridge.replaceDraft(
                with: newText,
                expectedOriginal: expectedOriginal,
                force: force,
                host: host,
                windowBounds: bounds,
                app: app,
                models: models
            )
            DispatchQueue.main.async { exp.fulfill() }
        }
        _ = XCTWaiter.wait(for: [exp], timeout: 15)
        return outcome
    }

    private func switchCodexAndVerify(
        to targetModel: CodexModel,
        effort: String,
        bounds: CGRect,
        codex: NSRunningApplication,
        models: [CodexModel]
    ) throws {
        let switcher = ModelSwitcher()
        let switchExp = expectation(description: "codex-model-switch")
        var switchResult: ModelSwitcher.Result?
        switcher.switchModel(to: targetModel, allModels: models, codex: codex) { res in
            switchResult = res
            switchExp.fulfill()
        }
        _ = XCTWaiter.wait(for: [switchExp], timeout: 15)
        switch switchResult {
        case .switched, .alreadyCurrent, .requested:
            break
        case let other:
            XCTFail("Codex switchModel failed: \(String(describing: other))")
        }

        let buttonExp = expectation(description: "codex-button-update")
        var observedEffortAfterModelSwitch: String?
        AX.enqueueAction {
            _ = CodexControlWait.until(timeout: 2.0) {
                guard let win = DesktopPromptBridge.targetWindow(pid: codex.processIdentifier, matching: bounds) else { return false }
                let located = CodexUI.Cache.current(window: win, models: models, forceRefresh: true)
                let sel = CurrentModelMatcher.selection(forButtonTitle: located.modelButton.map(AX.title) ?? "", among: models)
                if sel.modelID == targetModel.id {
                    observedEffortAfterModelSwitch = sel.effort
                    return true
                }
                return false
            }
            DispatchQueue.main.async { buttonExp.fulfill() }
        }
        _ = XCTWaiter.wait(for: [buttonExp], timeout: 10)

        let reasoning = ReasoningSwitcher()
        if CodexShortcuts.reasoning() != nil {
            let effExp = expectation(description: "codex-effort-switch")
            var effResult: ReasoningSwitcher.Result?
            reasoning.change(.select(effort, modelID: targetModel.id), allModels: models, codex: codex) { res in
                effResult = res
                effExp.fulfill()
            }
            _ = XCTWaiter.wait(for: [effExp], timeout: 15)
            switch effResult {
            case .changed, .requested:
                break
            case let other:
                XCTFail("Codex reasoning switch failed: \(String(describing: other))")
            }
            let settled = waitForCodexSelection(modelID: targetModel.id, effort: effort, bounds: bounds, pid: codex.processIdentifier, models: models, timeout: 2.5)
            XCTAssertTrue(settled, "Expected Codex selection \(targetModel.id) / \(effort)")
        } else {
            // Without configured ~/.codex/keybindings.json, matching current effort succeeds cleanly while a distinct effort reports the documented shortcut prerequisite.
            let activeEffort = observedEffortAfterModelSwitch ?? effort
            let noopExp = expectation(description: "codex-effort-noop")
            var noopResult: ReasoningSwitcher.Result?
            reasoning.change(.select(activeEffort, modelID: targetModel.id), allModels: models, codex: codex) { res in
                noopResult = res
                noopExp.fulfill()
            }
            _ = XCTWaiter.wait(for: [noopExp], timeout: 15)
            guard case .changed(let sel) = noopResult else {
                XCTFail("Expected .changed for matching effort '\(activeEffort)', got \(String(describing: noopResult))")
                return
            }
            XCTAssertEqual(sel.modelID, targetModel.id)
            XCTAssertEqual(sel.effort, activeEffort)

            let distinctEffort = (activeEffort == "low") ? "high" : "low"
            if targetModel.supportedEfforts.contains(distinctEffort) {
                let failExp = expectation(description: "codex-effort-missing-shortcuts")
                var failResult: ReasoningSwitcher.Result?
                reasoning.change(.select(distinctEffort, modelID: targetModel.id), allModels: models, codex: codex) { res in
                    failResult = res
                    failExp.fulfill()
                }
                _ = XCTWaiter.wait(for: [failExp], timeout: 15)
                guard case .failed(let msg) = failResult else {
                    XCTFail("Expected .failed when shortcuts missing, got \(String(describing: failResult))")
                    return
                }
                XCTAssertEqual(msg, "Set reasoning shortcuts in Codex")
            }
        }
    }

    private func restoreCodexSelection(
        modelID: String,
        effort: String?,
        bounds: CGRect,
        codex: NSRunningApplication,
        models: [CodexModel]
    ) {
        guard let model = models.first(where: { $0.id == modelID }) else { return }
        let switcher = ModelSwitcher()
        let switchExp = expectation(description: "restore-codex-model")
        switcher.switchModel(to: model, allModels: models, codex: codex) { _ in switchExp.fulfill() }
        _ = XCTWaiter.wait(for: [switchExp], timeout: 15)

        let buttonExp = expectation(description: "restore-codex-button-update")
        AX.enqueueAction {
            _ = CodexControlWait.until(timeout: 2.0) {
                guard let win = DesktopPromptBridge.targetWindow(pid: codex.processIdentifier, matching: bounds) else { return false }
                let located = CodexUI.Cache.current(window: win, models: models, forceRefresh: true)
                return CurrentModelMatcher.model(forButtonTitle: located.modelButton.map(AX.title) ?? "", among: models)?.id == modelID
            }
            DispatchQueue.main.async { buttonExp.fulfill() }
        }
        _ = XCTWaiter.wait(for: [buttonExp], timeout: 10)

        if let effort {
            let reasoning = ReasoningSwitcher()
            let effExp = expectation(description: "restore-codex-effort")
            reasoning.change(.select(effort, modelID: modelID), allModels: models, codex: codex) { _ in effExp.fulfill() }
            _ = XCTWaiter.wait(for: [effExp], timeout: 15)
        }
        _ = waitForCodexSelection(modelID: modelID, effort: effort, bounds: bounds, pid: codex.processIdentifier, models: models, timeout: 2.5)
    }

    private func waitForCodexSelection(
        modelID: String,
        effort: String?,
        bounds: CGRect,
        pid: pid_t,
        models: [CodexModel],
        timeout: TimeInterval
    ) -> Bool {
        var matched = false
        let exp = expectation(description: "wait-codex-selection")
        AX.enqueueAction {
            matched = CodexControlWait.until(timeout: timeout) {
                guard let win = DesktopPromptBridge.targetWindow(pid: pid, matching: bounds) else { return false }
                let located = CodexUI.Cache.current(window: win, models: models, forceRefresh: true)
                let sel = CurrentModelMatcher.selection(forButtonTitle: located.modelButton.map(AX.title) ?? "", among: models)
                return sel.modelID == modelID && (effort == nil || sel.effort == effort)
            }
            DispatchQueue.main.async { exp.fulfill() }
        }
        _ = XCTWaiter.wait(for: [exp], timeout: timeout + 5)
        return matched
    }

    private func applyClaudeSync(
        switcher: ClaudeDesktopModelSwitcher,
        modelID: String?,
        effort: String?,
        models: [CodexModel],
        claude: NSRunningApplication,
        bounds: CGRect?
    ) -> ClaudeDesktopModelSwitcher.Result {
        let exp = expectation(description: "claude-switch")
        var result: ClaudeDesktopModelSwitcher.Result = .failed("Not run")
        switcher.apply(modelID: modelID, effort: effort, allModels: models, claudeApp: claude, windowBounds: bounds) { res in
            result = res
            exp.fulfill()
        }
        _ = XCTWaiter.wait(for: [exp], timeout: 15)
        return result
    }
}
