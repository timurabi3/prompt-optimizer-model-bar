import XCTest
@testable import CodexModelBarCore

final class AntigravityModelParsingTests: XCTestCase {
    func testAntigravityCatalogOrderAndHiddenLegacyFiltering() {
        let visible = ModelKnowledgeBase.antigravityCatalogModels(overrideURL: nil)
        XCTAssertEqual(
            visible.map(\.id),
            [
                "ag-gemini-4-hydrogen",
                "ag-gemini-4-carbon",
                "ag-gemini-4-neon",
                "ag-orchestrator-neon",
                "ag-orchestrator-carbon",
                "ag-claude-sonnet-5-5",
                "ag-claude-opus-5-5",
            ]
        )
        XCTAssertEqual(
            visible.map(\.displayName),
            ["Hydrogen", "Carbon", "Neon", "Orchestrator", "Orchestrator Carbon", "Sonnet 5.5", "Opus 5.5"]
        )

        let all = ModelKnowledgeBase.antigravityCatalogModels(overrideURL: nil, includeHidden: true)
        let hiddenIDs = Set(all.map(\.id)).subtracting(visible.map(\.id))
        XCTAssertEqual(
            hiddenIDs,
            ["ag-orchestrator-argon", "ag-gpt-oss-120b", "ag-gemini-3.8-flash", "ag-gemini-4-argon"]
        )
    }

    func testButtonDescriptionParsingAcrossAntigravityModels() {
        let models = ModelKnowledgeBase.antigravityCatalogModels(overrideURL: nil, includeHidden: true)

        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: Orchestrator (Neon)",
                among: models
            ),
            CurrentSelection(modelID: "ag-orchestrator-neon", effort: "auto")
        )
        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: Gemini 4 Neon Medium",
                among: models
            ),
            CurrentSelection(modelID: "ag-gemini-4-neon", effort: "medium")
        )
        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: Gemini 4 Neon Extra High",
                among: models
            ),
            CurrentSelection(modelID: "ag-gemini-4-neon", effort: "xhigh")
        )
        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: Claude Sonnet 5.5 High",
                among: models
            ),
            CurrentSelection(modelID: "ag-claude-sonnet-5-5", effort: "high")
        )
        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: GPT-OSS 120B (Medium)",
                among: models
            ),
            CurrentSelection(modelID: "ag-gpt-oss-120b", effort: "medium")
        )
        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: Gemini 3.8 Flash Low",
                among: models
            ),
            CurrentSelection(modelID: "ag-gemini-3.8-flash", effort: "low")
        )
        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: Gemini 4 Hydrogen Extra High",
                among: models
            ),
            CurrentSelection(modelID: "ag-gemini-4-hydrogen", effort: "xhigh")
        )
        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: Orchestrator (Carbon)",
                among: models
            ),
            CurrentSelection(modelID: "ag-orchestrator-carbon", effort: "auto")
        )
        // Standalone Antigravity Desktop 2.0 button descriptions
        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: Orchestrator Gemini 4 Neon High",
                among: models
            ),
            CurrentSelection(modelID: "ag-orchestrator-neon", effort: "auto")
        )
        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: Orchestrator Gemini 4 Carbon High",
                among: models
            ),
            CurrentSelection(modelID: "ag-orchestrator-carbon", effort: "auto")
        )
        XCTAssertEqual(
            AntigravityModelParsing.selection(
                forButtonDescription: "Select model, current: Orchestrator Gemini 4 Argon Low",
                among: models
            ),
            CurrentSelection(modelID: "ag-orchestrator-argon", effort: "auto")
        )
        XCTAssertTrue(TargetHostApp.antigravity.prefersEnhancedWebAccessibility)
        XCTAssertFalse(TargetHostApp.antigravityIDE.prefersEnhancedWebAccessibility)
        XCTAssertFalse(TargetHostApp.codex.prefersEnhancedWebAccessibility)
        XCTAssertFalse(TargetHostApp.claudeDesktop.prefersEnhancedWebAccessibility)
        XCTAssertFalse(TargetHostApp.zcode.prefersEnhancedWebAccessibility)
    }

    func testMenuItemMatchingStripsBadgesAndFormatsMenuLabels() throws {
        let models = ModelKnowledgeBase.antigravityCatalogModels(overrideURL: nil, includeHidden: true)
        let neon = try XCTUnwrap(models.first { $0.id == "ag-gemini-4-neon" })
        let opus = try XCTUnwrap(models.first { $0.id == "ag-claude-opus-5-5" })
        let gptOss = try XCTUnwrap(models.first { $0.id == "ag-gpt-oss-120b" })
        let orchNeon = try XCTUnwrap(models.first { $0.id == "ag-orchestrator-neon" })
        let orchCarbon = try XCTUnwrap(models.first { $0.id == "ag-orchestrator-carbon" })

        XCTAssertEqual(AntigravityModelParsing.stripMenuBadges("Gemini 4 Neon New"), "Gemini 4 Neon")
        XCTAssertEqual(AntigravityModelParsing.stripMenuBadges("Claude Opus 5.5 Leaving Soon"), "Claude Opus 5.5")
        XCTAssertEqual(AntigravityModelParsing.stripMenuBadges("GPT-OSS 120B (Medium) Notice"), "GPT-OSS 120B (Medium)")

        XCTAssertTrue(AntigravityModelParsing.menuItemMatches(menuTitle: "Gemini 4 Neon New", model: neon))
        XCTAssertTrue(AntigravityModelParsing.menuItemMatches(menuTitle: "Claude Opus 5.5 Leaving Soon", model: opus))
        XCTAssertTrue(AntigravityModelParsing.menuItemMatches(menuTitle: "GPT-OSS 120B (Medium) Notice", model: gptOss))
        XCTAssertTrue(AntigravityModelParsing.menuItemMatches(menuTitle: "Orchestrator (Neon) New", model: orchNeon))
        XCTAssertFalse(AntigravityModelParsing.menuItemMatches(menuTitle: "Orchestrator (Neon) New", model: orchCarbon))

        XCTAssertEqual(AntigravityModelParsing.submenuEffortLabel(forSlug: "low"), "Low")
        XCTAssertEqual(AntigravityModelParsing.submenuEffortLabel(forSlug: "medium"), "Medium")
        XCTAssertEqual(AntigravityModelParsing.submenuEffortLabel(forSlug: "high"), "High")
        XCTAssertEqual(AntigravityModelParsing.submenuEffortLabel(forSlug: "xhigh"), "Extra High")
        XCTAssertEqual(AntigravityModelParsing.submenuEffortLabel(forSlug: "auto"), "Auto")

        XCTAssertEqual(
            AntigravityModelParsing.menuLabel(forModelID: "ag-gemini-4-neon", effort: "xhigh", among: models),
            "Gemini 4 Neon (XHigh)"
        )
        XCTAssertEqual(
            AntigravityModelParsing.menuLabel(forModelID: "ag-orchestrator-neon", effort: "auto", among: models),
            "Orchestrator (Neon)"
        )
    }

    func testEvaluationPromptAndParserForAntigravityIDE() throws {
        let catalog = ModelKnowledgeBase.builtInProfiles.filter {
            $0.hostApps.contains(.antigravityIDE) && !$0.legacy
        }
        let snapshot = PromptSnapshot(
            host: .antigravityIDE,
            promptText: "Design and implement multi-window sync across BarPanel and AppController with tests",
            currentModelID: "ag-orchestrator-neon",
            currentEffort: "auto"
        )

        let built = AdvisorPromptBuilder.buildEvaluationMessages(snapshot: snapshot, catalog: catalog)
        XCTAssertTrue(built.user.contains("Target desktop coding agent: Antigravity IDE"))
        XCTAssertTrue(built.user.contains("ag-orchestrator-neon"))
        XCTAssertTrue(built.user.contains("ag-gemini-4-neon"))

        let orchRaw = """
        {
          "recommended_model_id": "ag-orchestrator-neon",
          "reasoning_effort": "auto",
          "complexity": 7,
          "confidence": "High",
          "explanation": "Orchestrator plans on Neon and delegates execution steps cleanly.",
          "key_factors": ["Multi-file task spans planning, edits, and tests."]
        }
        """
        let orchRec = try AdvisorPromptBuilder.parseRecommendation(
            raw: orchRaw,
            availableCatalog: catalog,
            evaluatedByModel: "gemini-3.8-flash-medium",
            latencySeconds: 0.7
        )
        XCTAssertEqual(orchRec.recommendedModelID, "ag-orchestrator-neon")
        XCTAssertEqual(orchRec.reasoningEffort, "auto")

        let neonRaw = """
        {
          "recommended_model_id": "ag-gemini-4-neon",
          "reasoning_effort": "xhigh",
          "complexity": 8,
          "confidence": "High",
          "explanation": "Direct deep reasoning on Neon Extra High for complex architecture.",
          "key_factors": ["Needs deepest single-model reasoning."]
        }
        """
        let neonRec = try AdvisorPromptBuilder.parseRecommendation(
            raw: neonRaw,
            availableCatalog: catalog,
            evaluatedByModel: "gemini-3.8-flash-medium",
            latencySeconds: 0.8
        )
        XCTAssertEqual(neonRec.recommendedModelID, "ag-gemini-4-neon")
        XCTAssertEqual(neonRec.reasoningEffort, "xhigh")
    }
}
