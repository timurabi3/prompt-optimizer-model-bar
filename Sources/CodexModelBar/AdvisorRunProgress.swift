import Foundation
import CodexModelBarCore

/// One request's progress. Main thread only; the request token's events are forwarded here.
final class AdvisorRunProgress {
    let key: String
    private(set) var progress: AdvisorProgress
    private let planFor: (Int) -> AdvisorProgressPlan
    private var promptCharacters = 0

    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(key: String, planFor: @escaping (Int) -> AdvisorProgressPlan) {
        self.key = key
        self.planFor = planFor
        self.progress = AdvisorProgress(plan: planFor(0), startedAt: Self.now())
    }

    /// Paced on earlier runs with the same task, provider, transport and model.
    convenience init(task: AdvisorTask, configuration: GeminiTaskConfiguration, history: AdvisorProgressHistory) {
        let key = AdvisorProgressHistory.key(for: task, configuration: configuration)
        let priors = AdvisorProgressPriors.typical(for: task, configuration: configuration)
        self.init(key: key) { history.plan(for: key, promptCharacters: $0, priors: priors) }
    }

    /// Timings and character counts of the finished run; nil until it completes.
    var sample: AdvisorRunSample? {
        progress.sample(promptCharacters: promptCharacters)
    }

    /// The expected answer grows with the prompt for the optimizer, so plan again once it is read.
    func setPromptCharacters(_ count: Int) {
        promptCharacters = count
        progress.replan(planFor(count))
    }

    /// Only this run hears the token, so a later request's bar never moves with an older request.
    func follow(_ token: GeminiRequestToken) {
        token.setProgressHandler { [weak self] event in
            DispatchQueue.main.async { self?.apply(event) }
        }
    }

    func apply(_ event: AdvisorProgressEvent) {
        progress.apply(event, at: Self.now())
    }

    func advance() {
        progress.advance(to: Self.now())
    }

    func complete() {
        progress.complete(at: Self.now())
    }
}
