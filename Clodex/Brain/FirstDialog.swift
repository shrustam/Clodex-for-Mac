import Foundation

/// The first dialog (owner 29.11.2026): once, at the owner's first request Clodex answers through a subscription, a
/// short introduction, one spoken line per step, the owner answering after each: (1) what Clodex does for them; (2) an
/// offer to gather the open questions of their agent sessions, with an estimate made without the model
/// (QuestionScan.estimate: «90 sessions in three days, about 27 need the model, about a minute. Start?»). The gathering
/// runs only on the owner's yes, in the background, its result a notice; the questions are then talked over as usual.
/// Executors are not offered here: a folder's executor is offered at its first task (ExecutorProposal). Each step is a
/// one-time developer message that goes with the owner's request (no standing instructions); a step counts once its
/// turn was answered. The step reached is kept in the defaults (key); at the first launch with this code an install
/// whose model has answered before is marked done; a step not answered within ANSWER_S ends the introduction.
final class FirstDialog {
    static let shared = FirstDialog(key: "first_dialog_step")
    static let STEPS = 2
    static let ANSWER_S = 600.0

    static let FIRST = "This is your first conversation with the owner. After answering their request, say in a sentence or two what you can do for them (pass tasks to their Claude and Codex sessions, bring them those sessions' questions and results), then ask whether to go on."
    static let SECOND = "If the owner wants to go on (else just answer them): offer to gather the questions their agent sessions wait on, saying this estimate in a sentence and asking whether to start: "
    static let NOTHING = "If the owner wants to go on (else just answer them): say their agent sessions have nothing new to look at now, and that they can just talk to you."

    let key: String
    private var prepared: Task<QuestionScan.Estimate, Never>?

    init(key: String) { self.key = key }

    var step: Int { UserDefaults.standard.integer(forKey: key) }
    var done: Bool { step >= Self.STEPS }

    /// At the first launch with the first dialog: an install whose model has answered before does not get it.
    func launch(answeredBefore: () -> Bool = { FirstDialog.answeredBefore }) {
        let checked = key + ".checked"
        guard !UserDefaults.standard.bool(forKey: checked) else { return }
        UserDefaults.standard.set(true, forKey: checked)
        if step == 0 && answeredBefore() { finish("the model answered before") }
    }

    /// The conversation's model has answered at least once (its calls are rows of model_usage).
    static var answeredBefore: Bool {
        (Database.shared.query("SELECT COUNT(*) AS n FROM model_usage WHERE source = 'clodex' AND error = ''").first?["n"] as? Int64 ?? 0) > 0
    }

    /// The developer message to go with the owner's request now, or nil.
    func message(signedIn: Bool) async -> (step: Int, text: String)? {
        guard signedIn, !done else { return nil }
        let step = self.step
        if step > 0 && Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: key + ".at") > Self.ANSWER_S {
            finish("not answered")
            return nil
        }
        if step == 0 { return (0, Self.FIRST) }
        let estimate = await (prepared ?? Self.estimating()).value
        prepared = nil
        return (step, estimate.changed == 0 ? Self.NOTHING : Self.SECOND + estimate.text)
    }

    /// The step's turn was answered: the next one goes with the owner's next request.
    func said(_ step: Int) {
        guard step == self.step else { return }
        UserDefaults.standard.set(step + 1, forKey: key)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key + ".at")
        Log.info("first dialog", "step said", ["step": step + 1])
        // the estimate is made while the owner answers
        if step + 1 == 1 { prepared = Self.estimating() }
    }

    func finish(_ why: String) {
        UserDefaults.standard.set(Self.STEPS, forKey: key)
        Log.info("first dialog", "done", ["why": why])
    }

    /// The test's key out of the defaults.
    func forget() { for k in [key, key + ".at", key + ".checked"] { UserDefaults.standard.removeObject(forKey: k) } }

    private static func estimating() -> Task<QuestionScan.Estimate, Never> {
        Task.detached(priority: .utility) { QuestionScan.shared.estimate(days: QuestionScan.DAYS) }
    }
}
