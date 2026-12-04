import XCTest
@testable import CodexModelBar
import CodexModelBarCore

final class AdvisorRunProgressTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "advisor-run-progress-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testARunPlansFromItsMeasuredHistoryAndThePromptSize() {
        let configuration = GeminiTaskConfiguration.defaultOptimization
        let key = AdvisorProgressHistory.key(for: .optimization, configuration: configuration)
        var history = AdvisorProgressHistory()
        history.record(AdvisorRunSample(
            setupSeconds: 0.5, launchedBackend: false, thinkSeconds: 12,
            answerSeconds: 2, answerCharacters: 1600, promptCharacters: 200
        ), for: key)

        let run = AdvisorRunProgress(task: .optimization, configuration: configuration, history: history)
        XCTAssertEqual(run.key, key)
        XCTAssertEqual(run.progress.plan.thinkSeconds, 12)

        run.setPromptCharacters(2000)
        XCTAssertEqual(run.progress.plan.answerCharacters, 3400)
    }

    func testAFinishedRunIsStoredAsTimingsAndCountsOnly() throws {
        let run = AdvisorRunProgress(
            task: .recommendation,
            configuration: .defaultEvaluation,
            history: AdvisorPreferences.progressHistory(in: defaults)
        )
        run.setPromptCharacters(42)
        run.apply(.sent)
        XCTAssertNil(run.sample, "an unfinished run teaches nothing")

        run.complete()
        let sample = try XCTUnwrap(run.sample)
        AdvisorPreferences.recordProgress(sample, for: run.key, in: defaults)

        XCTAssertEqual(sample.promptCharacters, 42)
        XCTAssertEqual(AdvisorPreferences.progressHistory(in: defaults).samples(for: run.key), [sample])
    }
}
