import XCTest
@testable import CodexModelBarCore

final class ZCodeModelParsingTests: XCTestCase {
    private let models = ModelKnowledgeBase.zcodeCatalogModels(overrideURL: nil, includeHidden: true)

    func testTheCatalogHoldsTheGLMModelsInPickerOrder() {
        let visible = ModelKnowledgeBase.zcodeCatalogModels(overrideURL: nil).map(\.id)

        XCTAssertEqual(visible, ["zcode-glm-5-4", "zcode-glm-5-3", "zcode-glm-5-3-flash"])
        XCTAssertEqual(models.map(\.id), ["zcode-glm-5-4", "zcode-glm-5-3", "zcode-glm-5-3-flash", "zcode-glm-5-2"])
        XCTAssertTrue(models.allSatisfy { $0.supportedEfforts.contains("max") })
    }

    func testTheButtonLabelGivesTheModelAndItsEffort() {
        let flash = ZCodeModelParsing.selection(forButtonLabel: "GLM-5.3-Flash Max", among: models)
        XCTAssertEqual(flash.modelID, "zcode-glm-5-3-flash")
        XCTAssertEqual(flash.effort, "max")

        let standard = ZCodeModelParsing.selection(forButtonLabel: "GLM-5.3 Low", among: models)
        XCTAssertEqual(standard.modelID, "zcode-glm-5-3", "GLM-5.3 is not mistaken for GLM-5.3-Flash")
        XCTAssertEqual(standard.effort, "low")

        let flagship = ZCodeModelParsing.selection(forButtonLabel: "GLM-5.4 Vision High", among: models)
        XCTAssertEqual(flagship.modelID, "zcode-glm-5-4", "a Vision badge is ignored")
        XCTAssertEqual(flagship.effort, "high")

        let prefixed = ZCodeModelParsing.selection(forButtonLabel: "zai/GLM-5.4 High", among: models)
        XCTAssertEqual(prefixed.modelID, "zcode-glm-5-4", "optional provider prefix is stripped")
        XCTAssertEqual(prefixed.effort, "high")

        let deepseekSplit = ZCodeModelParsing.splitEffort(from: "deepseek/deepseek-flash Max")
        XCTAssertEqual(deepseekSplit.name, "deepseek/deepseek-flash")
        XCTAssertEqual(deepseekSplit.effort, "max")
        XCTAssertNil(ZCodeModelParsing.selection(forButtonLabel: "deepseek/deepseek-flash Max", among: models).modelID)
    }

    func testALabelWithoutAnEffortFallsBackToTheModelDefault() {
        let selection = ZCodeModelParsing.selection(forButtonLabel: "GLM-5.4", among: models)

        XCTAssertEqual(selection.modelID, "zcode-glm-5-4")
        XCTAssertEqual(selection.effort, "high")
    }

    func testUnknownOrEmptyLabelsSelectNothing() {
        XCTAssertNil(ZCodeModelParsing.selection(forButtonLabel: "", among: models).modelID)
        XCTAssertNil(ZCodeModelParsing.selection(forButtonLabel: "Kimi-K3 High", among: models).modelID)
        XCTAssertNil(ZCodeModelParsing.selection(forButtonLabel: "Switch mode", among: models).modelID)
    }

    func testEffortLabelsRoundTrip() {
        for slug in ZCodeModelParsing.effortOrder {
            XCTAssertEqual(ZCodeModelParsing.canonicalEffort(fromLabel: ZCodeModelParsing.effortLabel(forSlug: slug)), slug)
        }
        XCTAssertEqual(ZCodeModelParsing.canonicalEffort(fromLabel: "Extra High"), "xhigh")
        XCTAssertNil(ZCodeModelParsing.canonicalEffort(fromLabel: "Turbo"))
    }

    func testListEntriesMatchTheirOwnModelOnly() throws {
        let flash = try XCTUnwrap(models.first { $0.id == "zcode-glm-5-3-flash" })
        let standard = try XCTUnwrap(models.first { $0.id == "zcode-glm-5-3" })

        XCTAssertTrue(ZCodeModelParsing.listEntryMatches(title: "GLM-5.3-Flash Vision", model: flash))
        XCTAssertFalse(ZCodeModelParsing.listEntryMatches(title: "GLM-5.3-Flash Vision", model: standard))
        XCTAssertTrue(ZCodeModelParsing.listEntryMatches(title: "GLM-5.3", model: standard))
        XCTAssertFalse(ZCodeModelParsing.listEntryMatches(title: "GLM-5.3", model: flash))
        XCTAssertFalse(ZCodeModelParsing.listEntryMatches(title: "", model: flash))
    }

    func testEffortStepsFollowTheModelsOwnLevels() {
        let levels = ["low", "high", "max"]

        XCTAssertEqual(ZCodeModelParsing.effortSteps(from: "low", to: "max", supported: levels), 2)
        XCTAssertEqual(ZCodeModelParsing.effortSteps(from: "max", to: "high", supported: levels), -1)
        XCTAssertEqual(ZCodeModelParsing.effortSteps(from: "high", to: "high", supported: levels), 0)
        XCTAssertNil(ZCodeModelParsing.effortSteps(from: nil, to: "high", supported: levels))
        XCTAssertNil(ZCodeModelParsing.effortSteps(from: "low", to: "medium", supported: levels), "medium is not one of this model's steps")
    }

    func testTheEffectiveCatalogForZCodeOffersOnlyGLMModels() {
        let catalog = ModelKnowledgeBase.effectiveCatalog(
            for: .zcode,
            liveModels: ModelKnowledgeBase.zcodeCatalogModels(overrideURL: nil),
            overrideURL: nil
        )

        XCTAssertEqual(catalog.map(\.id), ["zcode-glm-5-4", "zcode-glm-5-3", "zcode-glm-5-3-flash"])
        XCTAssertTrue(catalog.allSatisfy { $0.hostApps.contains(.zcode) })
    }

    func testAntigravityAndTheIDEShareOneModelCatalog() {
        let ide = ModelKnowledgeBase.effectiveCatalog(for: .antigravityIDE, liveModels: [], overrideURL: nil).map(\.id)
        let app = ModelKnowledgeBase.effectiveCatalog(for: .antigravity, liveModels: [], overrideURL: nil).map(\.id)

        XCTAssertFalse(ide.isEmpty)
        XCTAssertEqual(ide, app)
        XCTAssertFalse(app.contains { $0.hasPrefix("zcode-") })
    }
}
