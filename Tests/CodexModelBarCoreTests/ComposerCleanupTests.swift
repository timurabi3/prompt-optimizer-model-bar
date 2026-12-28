import XCTest
@testable import CodexModelBarCore

final class ComposerCleanupTests: XCTestCase {
    func testUnavailableInputDoesNotClaimTheRecentDigitWasLeftInDraft() {
        XCTAssertEqual(ComposerText.cleanupState("3", before: "draft", after: nil), .unverified)
        XCTAssertEqual(ComposerText.cleanupState("3", before: "", after: nil), .unverified)
        XCTAssertEqual(ComposerText.cleanupState("3", before: "draft", after: ""), .unverified)
    }

    func testOnlyAnExactReadableInsertionCanBeReportedAsRemaining() {
        XCTAssertEqual(ComposerText.cleanupState("3", before: "draft", after: "draft3"), .remaining)
        XCTAssertEqual(ComposerText.cleanupState("3", before: "draft", after: "draft"), .restored)
        XCTAssertEqual(ComposerText.cleanupState("opus", before: "draft", after: "draftopus"), .remaining)
        XCTAssertEqual(ComposerText.cleanupState("opus", before: "draft", after: "draft opus edited"), .unverified)
    }

    func testBeforeWritingOnlyLineEndingChangesAreEquivalent() {
        let expected = "first\nsecond"
        XCTAssertTrue(ComposerText.matchesOriginalDraft(live: "first\r\nsecond", expected: expected))
        XCTAssertTrue(ComposerText.matchesOriginalDraft(live: "first\rsecond", expected: expected))
        for changed in ["first\n\nsecond", "first\nsecond ", "first\t\nsecond", "first\nsecond\n"] {
            XCTAssertFalse(ComposerText.matchesOriginalDraft(live: changed, expected: expected))
        }
    }

    func testAWhitespaceOnlyEditIsStillANewDraft() {
        XCTAssertFalse(ComposerText.matchesOriginalDraft(live: " ", expected: ""))
        XCTAssertFalse(ComposerText.matchesOriginalDraft(live: "a\u{00A0}b", expected: "a b"))
    }

    func testSnapshotAndReadbackKeepUnicodeJoiners() {
        for joiner in ["\u{200C}", "\u{200D}"] {
            let text = "a" + joiner + "b"
            XCTAssertEqual(ClaudeModelParsing.cleanComposerText(value: text, title: "", placeholder: ""), text)
            XCTAssertFalse(ComposerText.matchesOriginalDraft(live: text, expected: "ab"))
            XCTAssertFalse(ComposerText.matchesReplacedDraft(live: text, expected: "ab"))
        }
    }

    func testRichTextPasteToleranceDoesNotAuthorizeOverwrite() {
        let live = "a\nb"
        let requested = "a\n\nb  "
        XCTAssertTrue(ComposerText.matchesReplacedDraft(live: live, expected: requested))
        XCTAssertFalse(ComposerText.matchesOriginalDraft(live: live, expected: requested))
    }

    func testMatchesReplacedDraftToleratesRichTextEditorWhitespaceQuirks() {
        let expected = "Fix text capture.\n\n1. Check AXEnhancedUserInterface\n2. Verify zCode  "
        let proseMirrorReadback = "\u{200B}Fix text capture.\r\n1. Check\u{00A0}AXEnhancedUserInterface\n2. Verify zCode\n"
        XCTAssertTrue(ComposerText.matchesReplacedDraft(live: proseMirrorReadback, expected: expected))

        let truncatedReadback = "Fix text capture.\n1. Check AXEnhancedUserInterface"
        XCTAssertFalse(ComposerText.matchesReplacedDraft(live: truncatedReadback, expected: expected))
        XCTAssertFalse(ComposerText.matchesReplacedDraft(live: "", expected: expected))
        XCTAssertTrue(ComposerText.matchesReplacedDraft(live: "\u{200B}\n  ", expected: ""))
    }

    func testCleanComposerTextStripsZeroWidthPlaceholders() {
        XCTAssertEqual(ClaudeModelParsing.cleanComposerText(value: "\u{200B}\n", title: "Prompt", placeholder: "Tippe / für Befehle"), "")
        XCTAssertEqual(ClaudeModelParsing.cleanComposerText(value: "\u{FEFF}Tippe / für Befehle", title: "Prompt", placeholder: "Tippe / für Befehle"), "")
        XCTAssertEqual(ClaudeModelParsing.cleanComposerText(value: "Real prompt", title: "Prompt", placeholder: "Tippe / für Befehle"), "Real prompt")
    }

    func testGermanClaudeDesktopModelAndEffortParsing() {
        let models = ModelKnowledgeBase.claudeDesktopCatalogModels(overrideURL: nil)
        let opusHoch = ClaudeModelParsing.selection(forButtonTitle: "Modell: Opus 5.5 Hoch", among: models)
        XCTAssertEqual(opusHoch.modelID, "claude-opus-5-5")
        XCTAssertEqual(opusHoch.effort, "high")

        let sonnetMittel = ClaudeModelParsing.selection(forButtonTitle: "Modell: Sonnet 5.5 Mittel", among: models)
        XCTAssertEqual(sonnetMittel.modelID, "claude-sonnet-5-5")
        XCTAssertEqual(sonnetMittel.effort, "medium")

        let haikuNiedrig = ClaudeModelParsing.selection(forButtonTitle: "Modell: Haiku 5.5 Niedrig", among: models)
        XCTAssertEqual(haikuNiedrig.modelID, "claude-haiku-5-5")
        XCTAssertEqual(haikuNiedrig.effort, "low")

        XCTAssertTrue(ClaudeModelParsing.claudeMenuLabels(forEffortSlug: "high").contains("Hoch"))
        XCTAssertTrue(ClaudeModelParsing.claudeMenuLabels(forEffortSlug: "medium").contains("Mittel"))
        XCTAssertTrue(ClaudeModelParsing.claudeMenuLabels(forEffortSlug: "low").contains("Niedrig"))
    }
}
