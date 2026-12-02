import Foundation

/// Clodex's own questions to the owner kept as open questions when he did not answer (owner 01.12.2026: «the questions
/// you ask me should go into the open questions, unless you are reading out one already open, so that if I did not
/// answer you can ask me again»). A turn answering the owner that ends with a question is remembered; his next request
/// counts as his reply and forgets it; the dialog's end, or WAIT_S without a reply, keeps it: the quick model rewrites
/// it as a question clear without the conversation, or drops it when it is only courtesy («anything else?»), and it is
/// added as one of Clodex's own (Questions.OWN) unless the same is open already. A turn that went through the open
/// questions or told notices is not remembered: those are on their own lists already. Main thread only.
enum OwnAsks {
    struct Asked { let said: String; let request: String; let about: String; let at: Date }
    private(set) static var waiting: Asked?
    private static var timer: DispatchWorkItem?
    static let WAIT_S = 180.0

    /// Whether a turn's answer is remembered: the owner's turn, ending with a question, not one about the lists.
    static func remembers(_ said: String, byOwner: Bool, throughLists: Bool) -> Bool {
        byOwner && !throughLists && said.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
    }

    static func asked(_ said: String, request: String, about: String) {
        waiting = Asked(said: said, request: request, about: about, at: Date())
        timer?.cancel()
        let item = DispatchWorkItem { keep("no reply in \(Int(WAIT_S / 60)) minutes") }
        timer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + WAIT_S, execute: item)
        Log.info("own asks", "remembered", ["chars": said.count])
    }

    /// The owner spoke (or clicked a request): his words are his reply.
    static func replied() {
        guard waiting != nil else { return }
        waiting = nil
        timer?.cancel(); timer = nil
        Log.info("own asks", "replied")
    }

    /// Not answered: judged and kept as an open question.
    static func keep(_ why: String) {
        guard let a = waiting else { return }
        waiting = nil
        timer?.cancel(); timer = nil
        Task.detached(priority: .utility) {
            let text: String
            do {
                text = try await QuickModel.text(system: JUDGE, user: String(a.said.suffix(1500)), source: "own asks", timeout: 30, effort: .low)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                Log.warn("own asks", "not judged", ["error": "\(error)".prefix(160).description]); return
            }
            await MainActor.run { add(text, a, why: why) }
        }
    }

    static let JUDGE = """
        The text is what a voice assistant said to its user; it ends with a question the user did not answer. If that \
        question asks the user for a decision or for information the assistant needs to go on (to send something, \
        choose, confirm, name or give something), write it as one question clear without the conversation, in the \
        text's language: what it is about and what the user decides, at most 300 characters, nothing else. If it only \
        offers more help or checks in («anything else?», «did that help?», «shall I go on?» about nothing in \
        particular), answer exactly: NONE
        """

    /// The judged question added, unless it is courtesy or open already.
    static func add(_ judged: String, _ a: Asked, why: String) {
        guard !judged.isEmpty, !judged.uppercased().hasPrefix("NONE"), judged.count >= 10 else {
            Log.info("own asks", "not kept: no decision asked"); return
        }
        let text = String(judged.prefix(400))
        if let same = Questions.duplicate(text, session: "") {
            Log.info("own asks", "not kept: open already", ["id": same.id]); return
        }
        let s = a.about.isEmpty ? nil : Executors.find(a.about)
        let project = ((s?.cwd ?? "") as NSString).lastPathComponent
        let request = a.request.count > 200 ? String(a.request.prefix(200)) + "…" : a.request
        let context = String(("Clodex asked this \(Notices.came(Int64(a.at.timeIntervalSince1970 * 1000)))"
            + (request.isEmpty ? "" : " when the owner said «\(request)»") + ". Its words: " + a.said).prefix(600))
        guard let id = Questions.add(session: Questions.OWN, title: "Clodex", agent: "clodex", project: project, priority: 1,
                                     text: text, context: context) else {
            Log.warn("own asks", "not kept: the question was not saved", ["why": why]); return
        }
        Log.info("own asks", "kept as an open question", ["id": id, "why": why])
    }

    /// `--own-asks-test`: what is remembered, a reply forgets it, a courtesy or an empty judgement is not kept (nothing
    /// is added: the test stops before the questions' table).
    static func selfTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append(what) } }
        expect(remembers("I'll pass it on: «Fix the menu». Send it?", byOwner: true, throughLists: false), "an owner's turn ending with a question")
        expect(!remembers("Sent.", byOwner: true, throughLists: false), "no question")
        expect(!remembers("Send it?", byOwner: false, throughLists: false), "not the owner's turn")
        expect(!remembers("Answer it now?", byOwner: true, throughLists: true), "a turn through the open questions or notices")
        let saved = waiting
        asked("Send it?", request: "pass it on", about: "")
        expect(waiting != nil, "remembered")
        replied()
        expect(waiting == nil, "a reply forgets it")
        waiting = saved
        return failed
    }
}
