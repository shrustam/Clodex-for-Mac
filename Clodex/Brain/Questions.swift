import Foundation

/// The open questions of the owner's agent sessions (owner 28.11.2026): what Claude and Codex sessions asked the owner
/// and wait for, kept in the database (table questions) and talked over one at a time, the most important first; the
/// owner's answer goes into the session that asked. They come from the agents themselves: a task Clodex hands over
/// tells the session to send its questions with `Clodex --ask <its id>` (Claude and Codex alike); the others are found
/// in the sessions by their watching (SessionWatch: each finished turn, and a gathering over the last days).
/// `Clodex --questions-test add` adds test questions, never sent anywhere.
enum Questions {
    /// The session id of the test questions: their answers are kept, not sent.
    static let TEST = "test"
    /// A question put off comes back after this.
    static let LATER_S: Int64 = 3600

    static let TOOL: [String: Any] = [
        "type": "function", "name": "open_questions",
        "description": "Questions the owner's agent sessions asked and wait for. summary — how many, in how many sessions, and the last gathering: running, finished (when, what it found) or cut by a restart. list — every open one in a line (id, who, when, the question's start): to check whether something is among them. next — the most important one: who asked, when, the question, its options and context (also when the owner asks what open questions there are, to hear or discuss them; the menu's counter asks to read the notices and open questions out). answer — send the owner's answer to the session that asked: their words, and the decision in a line. later — put it off for an hour, or until a day the owner names (until). drop — no longer needed and nobody waits for its answer: only when the owner says to drop it or its session shows it settled; a drop tells the session nothing. When the owner decided what it asks (yes, no, «don't change», a choice), that is answer with his words, never drop: the session waits for his decision (a question dropped by mistake can still be answered). add — put into the list a question or decision for the owner you found yourself (in a report, a session, a notice): self-contained text, its context, the session it comes from when there is one; the same question already open is not added twice. Looking for new ones, checking all in their sessions, asking a session about its question, passing one to the dispatcher: question_work (call_tool).",
        "parameters": ["type": "object", "additionalProperties": false, "required": ["action"], "properties": [
            "action": ["type": "string", "enum": ["summary", "list", "next", "answer", "later", "drop", "add"]],
            "id": ["type": "integer", "description": "The question's id from next or a notice; for answer, later, drop."],
            "until": ["type": "string", "description": "For later: the day the owner names, YYYY-MM-DD: put off until that day begins; empty — an hour."],
            "words": ["type": "string", "description": "For answer: exactly what the owner said in answer, their words, nothing added."],
            "decision": ["type": "string", "description": "For answer: the decision in one short line, for the agent. For the dispatcher's question about a pending task: exactly «session: <its name or id>», «compact: <its name or id>» (only when the question offers compacting first), «wait» or «cancel»."],
            "text": ["type": "string", "description": "For add: the question, clear without the session (what is asked, what the owner decides), at most 400 characters."],
            "context": ["type": "string", "description": "For add: what it is about in plain words — what was done or found, what is proposed; at most 600 characters."],
            "session": ["type": "string", "description": "For add: the id of the session the question comes from (local_… or a Codex thread's), empty when it is your own."],
            "project": ["type": "string", "description": "For add without a session: the project the question concerns (its folder's name), or «all projects» for a rule of every project."],
            "options": ["type": "array", "items": ["type": "string"], "description": "For add: the answers to choose from, if any."],
            "priority": ["type": "integer", "description": "For add: 2 — the work waits on it, 1 — normal, 0 — minor."],
            "within_minutes": Notices.WINDOW_PARAMS["within_minutes"]!, "older_than_minutes": Notices.WINDOW_PARAMS["older_than_minutes"]!,
            "order": ["type": "string", "enum": ["important", "newest", "oldest"], "description": Self.ORDER],
            "confirmed": ["type": "boolean", "description": Brain.CONFIRMED]]]]

    /// The open questions' rarer work, in call_tool (03.12.2026: open_questions' schema was 5 100 characters in every
    /// request): its actions run as open_questions' own.
    static let WORK_TOOL: [String: Any] = [
        "type": "function", "name": "question_work",
        "description": "Open questions' work in the sessions: estimate, gather (look for new ones), review (check all in their sessions), message (ask the session that asked), route (to the dispatcher). estimate — what a gather would read and how long it takes (no model). gather — look for new ones in the sessions changed in the last days, as the session watching reads them (on the owner's request; it also runs after each launch). review — check every open one in its session (done, answered there, superseded, moot) and close those settled, with evidence: say how many were checked and closed, and which stay open and why. message — ask the session that asked something about it; its reply comes as a notice. route — pass an answered question its session cannot take on to the dispatcher, which chooses the session that takes it (only after the owner's yes to that).",
        "parameters": ["type": "object", "additionalProperties": false, "required": ["action"], "properties": [
            "action": ["type": "string", "enum": ["estimate", "gather", "review", "message", "route"]],
            "days": ["type": "integer", "description": "For estimate and gather: sessions changed in this many last days, 1–30; 3 when the owner names none."],
            "id": ["type": "integer", "description": "For message and route: the question's id."],
            "text": ["type": "string", "description": "For message: what the owner asks that session, e.g. whether the question is still open or for more context."],
            "confirmed": ["type": "boolean", "description": Brain.CONFIRMED]]]]

    /// The model picks the order (owner 30.11.2026: «let Clodex choose the order of the questions and notices itself»).
    static let ORDER = "For next: which comes first — important (the most important, then the newest; the default), newest, oldest. " +
        "Choose it yourself from what the owner wants («the newest first», «in the order they came»); it stays for the following ones " +
        "for half an hour, until you pass another."
    private static var order = (name: "important", at: Date.distantPast)

    struct Question {
        let id: Int64, at: Int64, session: String, title: String, agent: String, project: String, text: String, options: String, priority: Int64
    }

    private static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// The open ones not put off (puts-off too with withLater), the most important first, then the newest (owner 28.11.2026).
    /// withMuted: a muted project's too (Muted), for list.
    static func open(withLater: Bool = false, withMuted: Bool = false) -> [Question] {
        Database.shared.query("""
            SELECT id, at, session, title, agent, project, text, options, priority FROM questions
            WHERE state = 'open' AND later_until <= ? ORDER BY priority DESC, at DESC
            """, [withLater ? Int64.max : now()]).compactMap { r in
            guard let id = r["id"] as? Int64, let text = r["text"] as? String else { return nil }
            return Question(id: id, at: r["at"] as? Int64 ?? 0, session: r["session"] as? String ?? "", title: r["title"] as? String ?? "",
                            agent: r["agent"] as? String ?? "", project: r["project"] as? String ?? "", text: text,
                            options: r["options"] as? String ?? "", priority: r["priority"] as? Int64 ?? 0)
        }.filter { withMuted || !Muted.of(session: $0.session) }
    }

    @discardableResult
    static func add(session: String, title: String, agent: String, project: String, priority: Int = 0, at: Int64? = nil,
                    text: String, options: [String] = [], context: String = "") -> Int64? {
        let json = String(decoding: JSON.data(options, options: []), as: UTF8.self)
        return Database.shared.insert("""
            INSERT INTO questions (at, session, title, agent, project, text, options, priority, context) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [at ?? now(), session, title, agent, project, text, json, Int64(priority), context])
    }

    /// An answer kept for its session goes there; nil — sent, else why not yet.
    /// open: a closed chat is opened — only in the owner's own turn (his answer), never from the 2-minute retry.
    @discardableResult
    static func deliver(_ id: Int64, open: Bool = true) -> String? {
        guard let q = Database.shared.query("SELECT session, title, message FROM questions WHERE id = ? AND state = 'sending'", [id]).first,
              let session = q["session"] as? String, let message = q["message"] as? String else { return nil }
        guard let s = Executors.find(session) else { return "the session is not among this Mac's sessions now" }
        if Forward.waiting(Forward.ref(answer: id)) { return "another Claude chat is forwarding it to the session now" }
        // a chat that never takes messages (a scheduled task's, a Bypass one): told once, not tried every 2 minutes
        // for ever (29.11.2026: two answers to the daily checks were retried all night)
        if s.kind == .claude, let why = SessionState.Blocked.of(claude: s.id)?.why {
            Database.shared.run("UPDATE questions SET state = 'undelivered' WHERE id = ?", [id])
            return why
        }
        // a closed chat is opened (owner 28.11.2026) and the answer goes a few seconds later; the background waits
        // for the owner to open it (owner 29.11.2026: «do not open sessions without my explicit command»)
        if Outbox.waits(s) {
            if let why = Outbox.cannotOpen(s.id) {
                guard open, why == Outbox.NOT_RUNNING else { return why }
                Outbox.launch(for: s, key: "answer \(id)", what: "Your answer")
                return "its session was closed and Claude Desktop was not running: you start it and open the session, and the answer goes within a minute"
            }
            guard open else { return Outbox.CLOSED }
            Outbox.open(s.id)
            return "its session was closed: you open it and send the answer in a few seconds"
        }
        do { _ = try Executors.send(message, to: s, strongOnly: false) } catch { return "\(error)" }
        Database.shared.run("UPDATE questions SET state = 'answered' WHERE id = ?", [id])
        Outbox.reached(s.id)
        Log.info("questions", "answered", ["id": id, "chars": message.count])
        return nil
    }

    /// The kept answers again (every 2 minutes): each that goes now is noted in the dialog.
    static func deliverKept() {
        for row in Database.shared.query("SELECT id, title, session, message FROM questions WHERE state = 'sending' ORDER BY id") {
            guard let id = row["id"] as? Int64 else { continue }
            let ref = Forward.ref(answer: id)
            if Forward.waiting(ref) { continue }   // the dispatcher is forwarding it: never sent twice
            if let why = deliver(id, open: false) {
                Log.info("questions", "answer still waits", ["id": id, "why": why.prefix(160).description])
                let session = row["session"] as? String ?? ""
                if Outbox.justOpened(session) || Outbox.isLaunching(session) { continue }   // still starting: its later tries tell
                // opened and still not started: the dispatcher forwards it (owner 02.12.2026)
                if let s = Executors.find(session), Outbox.waits(s), let message = row["message"] as? String,
                   Forward.start(ref, message: message, to: s) { continue }
                Outbox.failed("answer \(id)", title: row["title"] as? String ?? "", what: "Your answer", why: Forward.why(ref, why), session: session)
            }
            else { Conversation.shared.note("→ answer · \(row["title"] as? String ?? "") · sent", session: row["session"] as? String, detail: Brain.questionDetail(id)) }
        }
    }

    /// The context of a session waiting for the owner's own click — a permission in the Codex app or in Claude Desktop,
    /// or Claude Desktop's question form (owner 30.11.2026: «a permission request is told as an open question, and I am
    /// sent to its session»; «the same for Codex and Claude»): only the owner's click there answers it.
    static let APPROVAL = "Waits for the owner's own click in its session (a permission, Allow or Deny, or a question form): Clodex opens the session in front when it puts the question; an answer cannot be sent to the session. It closes by itself once the session goes on."

    /// An agent's question (`Clodex --ask`): kept, and told as a notice — asked about first, like any other.
    static func received(session: String, text: String, options: [String], priority: Int = 1, context: String = "") {
        // one click question per session: a Codex thread Clodex runs a task in is seen by its job and by CodexApprovals
        if context == APPROVAL, !Database.shared.query("SELECT id FROM questions WHERE session = ? AND state = 'open' AND context = ?", [session, APPROVAL]).isEmpty {
            Log.info("questions", "click question already open", ["session": session.prefix(12).description])
            return
        }
        let s = Executors.find(session)
        let title = s?.title ?? session
        let id = add(session: session, title: title, agent: s?.kind.rawValue ?? "", project: ((s?.cwd ?? "") as NSString).lastPathComponent,
                     priority: priority, text: text, options: options, context: context)
        Log.info("questions", id == nil ? "a session's question not saved" : "asked by a session",
                 ["id": id ?? 0, "known": s != nil, "chars": text.count, "options": options.count])
        Notices.shared.add("«\(title)» asks (\(Self.idText(id))): \(text)" + (options.isEmpty ? "" : " Options: " + options.joined(separator: "; ")),
                           cause: "A question from the session «\(title)» (session id \(session))", session: session, priority: priority)
    }

    /// The session went on (a Codex turn, a Claude chat no longer waiting): its open click questions are settled.
    static func approvalSettled(session: String) {
        let open = Database.shared.query("SELECT id FROM questions WHERE session = ? AND state = 'open' AND context = ?", [session, APPROVAL])
        for r in open {
            guard let id = r["id"] as? Int64 else { continue }
            Database.shared.run("UPDATE questions SET state = 'dropped', answered_at = ? WHERE id = ?", [now(), id])
            Log.info("questions", "approval settled", ["id": id])
        }
    }

    /// An open question the owner decided in words said to Clodex, found by the review: kept as his answer and sent
    /// by the kept answers' pass (never opening a chat from there); false when it no longer waits for one.
    static func answeredToClodex(_ id: Int64, words: String, reason: String) -> Bool {
        guard let q = Database.shared.query("SELECT session, text, context FROM questions WHERE id = ? AND state = 'open'", [id]).first,
              q["context"] as? String != APPROVAL else { return false }
        let session = q["session"] as? String ?? ""
        guard session != OWN, session != TEST, !session.hasPrefix(EXTENSION), !session.hasPrefix(PENDING) else { return false }
        let message = "The user's answer to your question, passed on by Clodex (their voice secretary). They decided it in words said to Clodex, not as a reply to it, so read them with that in mind.\n\nYour question: \(q["text"] as? String ?? "")\nThe user's words: «\(words)»"
        Database.shared.run("UPDATE questions SET state = 'sending', answer = ?, answered_at = ?, message = ?, reason = ? WHERE id = ? AND state = 'open'",
                            [words, now(), message, reason, id])
        return true
    }

    /// The model's tool; send — the answer into the session (gated by the brain before).
    static func tool(_ args: [String: Any]) -> String {
        let result = act(args)
        let action = args["action"] as? String ?? ""
        guard action == "answer" || action == "route", let id = (args["id"] as? Int64) ?? (args["id"] as? Int).map(Int64.init) ?? (args["id"] as? Double).map({ Int64($0) }),
              let state = Database.shared.query("SELECT state FROM questions WHERE id = ?", [id]).first?["state"] as? String, state != "open" else { return result }
        return result + others(id)
    }

    /// Other open questions of the session an answered one came from, for the model to close one the answer covers
    /// (01.12.2026: a daily check asked the same thing twice in other words, 122 and 123; the owner's answer went to 123,
    /// and 122 would have been asked again); "" — none, or a question of Clodex's own.
    static func others(_ id: Int64) -> String {
        guard let session = Database.shared.query("SELECT session FROM questions WHERE id = ?", [id]).first?["session"] as? String,
              session != OWN else { return "" }
        let rows = Database.shared.query("SELECT id, text FROM questions WHERE session = ? AND state = 'open' AND id != ? ORDER BY id", [session, id])
        guard !rows.isEmpty else { return "" }
        return " Still open from the same session: drop (drop, id) only one that asks what the owner's answer has just decided, and do not ask it again; keep the others, they are other decisions: "
            + rows.map { "id \($0["id"] as? Int64 ?? 0) · \(($0["text"] as? String ?? "").replacingOccurrences(of: "\n", with: " ").prefix(160))" }.joined(separator: "; ")
    }

    /// For notices count (owner 01.12.2026: one list for him): how many open questions there are in the window.
    static func countLine(_ w: Notices.Window) -> String {
        let n = open().filter { w.holds($0.at) }.count
        return n == 0 ? "No open questions" + w.line + "." : "\(n) open questions" + w.line + "."
    }

    private static func act(_ args: [String: Any]) -> String {
        let action = args["action"] as? String ?? ""
        let w = Notices.window(args)
        let id = (args["id"] as? Int64) ?? (args["id"] as? Int).map(Int64.init) ?? (args["id"] as? Double).map { Int64($0) }
        switch action {
        case "summary":
            let list = open().filter { w.holds($0.at) }
            let last = SessionWatch.shared.lastGathering()
            let muted = Muted.projects.isEmpty ? "" : Muted.line(notices: Notices.shared.waiting(withMuted: true).count - Notices.shared.waiting().count,
                                                                 questions: open(withMuted: true).count - list.count)
            let notices = Notices.shared.waiting().filter { w.holds($0.at) }.count
            let also = notices == 0 ? " No notices wait." : " \(notices) notices wait too (notices tell)."
            guard !list.isEmpty else { return "No open questions" + w.line + "." + also + muted + stuck() + postponed() + last }
            let sessions = Set(list.map(\.session)).count
            return "\(list.count) open questions in \(sessions) sessions" + w.line + "." + also + " Offer to go through them one at a time, the most important first." + muted + stuck() + postponed() + last
        case "list":
            // owner 29.11.2026: «are these problems among the open questions?» — Clodex had only the count
            let list = open(withMuted: true).filter { w.holds($0.at) }
            guard !list.isEmpty else { return "No open questions" + w.line + "." + stuck() + postponed() }
            return stuck().trimmingCharacters(in: .whitespaces) + (stuck().isEmpty ? "" : "\n") + list.map { q in
                let start = q.text.replacingOccurrences(of: "\n", with: " ")
                let muted = Muted.of(session: q.session) ? " (muted: \(Notices.project(q.session)))" : ""
                return "id \(q.id) · \(q.title)\(muted) · \(Times.local(q.at, "dd.MM HH:mm")) · " + (start.count > 160 ? String(start.prefix(160)) + "…" : start)
            }.joined(separator: "\n") + postponed()
        case "next":
            // an answer given before and never delivered comes first: the owner is not asked the same again
            if !stuck().isEmpty { return stuck().trimmingCharacters(in: .whitespaces) }
            if let o = args["order"] as? String { order = (o, Date()) }
            let by = Date().timeIntervalSince(order.at) < 1800 ? order.name : "important"
            let all = open().filter { w.holds($0.at) }
            guard let q = by == "newest" ? all.max(by: { $0.at < $1.at }) : by == "oldest" ? all.min(by: { $0.at < $1.at }) : all.first
            else { return "No open questions" + w.line + "." + (w.on ? " \(open().count) wait outside the filter." : "") + postponed() }
            Log.info("questions", "next", ["id": q.id, "left": all.count, "order": by])
            Notices.shared.showReceived(q.at, session: q.session)
            // owner 30.11.2026: a question says when it came, as a notice does («just now», «20 minutes ago», «today at 14:20», «yesterday morning»)
            var text = "id \(q.id). \(q.title) (\(q.agent), \(q.project.isEmpty ? "project not named: say which it concerns, from its text" : q.project)) asked \(Notices.came(q.at)):\n\(q.text)"
            if q.options != "[]", !q.options.isEmpty { text += "\nOptions: \(q.options)" }
            let context = Database.shared.query("SELECT context FROM questions WHERE id = ?", [q.id]).first?["context"] as? String ?? ""
            if !context.isEmpty { text += "\nContext: \(context)" }
            if context == APPROVAL {
                SessionLink.open(q.session)
                Log.info("questions", "approval session shown", ["id": q.id])
            }
            // owner 29.11.2026: a question whose session is gone stays open, but is told as such
            let program = q.session.hasPrefix(EXTENSION)
            if q.session != TEST, q.session != OWN, !program, Executors.find(q.session) == nil {
                text += "\nIts session is no longer on this Mac (gone or archived): it cannot be checked there, and an answer cannot go to it."
            }
            // checked in its session after its last activity: not read again (03.12.2026: a read_session after a fresh
            // review brought 5 925 characters and a model turn, and nothing new)
            let review = Database.shared.query("SELECT reviewed, reason FROM questions WHERE id = ?", [q.id]).first
            let reviewed = review?["reviewed"] as? Int64 ?? 0, why = review?["reason"] as? String ?? ""
            let fresh = reviewed > 0 && Executors.find(q.session).map { reviewed >= Int64($0.updated.timeIntervalSince1970 * 1000) } == true
            let check = q.session == OWN ? "It is one you added yourself"
                : program ? "It comes from a program on this Mac, not a session: nothing to check, the answer goes to it"
                : fresh ? "Checked in its session after its last activity and still open" + (why.isEmpty ? "" : " (\(why))") + ": do not read the session again"
                : "Check it is still open (read_session of \(q.session))"
            return text + "\n\(all.count - 1) more after this one\(w.line). \(check), then put it so it is clear without the session, saying when it was asked (as above): what it is about, what is proposed, what the owner decides. Too little to explain it — say what is unclear and offer to put it off."
        case "message":
            // owner 28.11.2026: a request about a question went to a project's executor, not to the session that asked
            guard let id, let text = (args["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  let q = Database.shared.query("SELECT session, title, text FROM questions WHERE id = ?", [id]).first,
                  let session = q["session"] as? String, session != TEST else { return "Give an open question's id and the text." }
            guard let s = Executors.find(session) else { return "That session is not among this Mac's sessions now." }
            let message = "Your user asks about your question, passed on by Clodex (their voice secretary).\n\nYour question: \(q["text"] as? String ?? "")\nThey ask: \(text)\n\n" + Executors.clodexLines(s.id)
            let context = SessionReader.Context.now(s)
            if Outbox.waits(s) { return Outbox.keep(message, to: s) + context.sent }
            do { _ = try Executors.send(message, to: s, strongOnly: false) } catch { return "Not sent: \(error)" }
            Log.info("questions", "message", ["id": id])
            return "Sent to «\(s.title)», the session that asked; its reply comes back as a notice." + context.sent
        case "later", "drop":
            guard let id else { return "Give the question's id." }
            // owner 30.11.2026: «put it off for a week at least» — an hour was all later could
            var until = now() + LATER_S * 1000, day = ""
            if action == "later", let given = (args["until"] as? String)?.trimmingCharacters(in: .whitespaces), !given.isEmpty {
                let f = DateFormatter()
                f.dateFormat = "yyyy-MM-dd"
                guard let d = f.date(from: given), d > Date() else { return "Not put off: until is a future day, YYYY-MM-DD." }
                until = Int64(Calendar.current.startOfDay(for: d).timeIntervalSince1970 * 1000)
                day = given
            }
            if action == "later" {
                Database.shared.run("UPDATE questions SET later_until = ? WHERE id = ?", [until, id])
            } else {
                Database.shared.run("UPDATE questions SET state = 'dropped', answered_at = ? WHERE id = ?", [now(), id])
            }
            Log.info("questions", action, ["id": id])
            return action == "later" ? (day.isEmpty ? "Put off for an hour." : "Put off until \(day): not offered before that day.") : "Dropped: the session that asked hears nothing. If the owner decided what it asks, answer it now instead (answer, id \(id), his words)."
        case "answer":
            // owner 28.11.2026: the owner's words as said, and the decision in a line — nothing of the model's own
            let words = (args["words"] as? String ?? args["answer"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let decision = (args["decision"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id, !words.isEmpty else { return "Give the question's id and the owner's words." }
            let answer = decision.isEmpty ? words : "\(words)\nIn short: \(decision)"
            guard let q = Database.shared.query("SELECT session, title, text, state, context FROM questions WHERE id = ?", [id]).first,
                  // a question dropped by mistake can still take the owner's decision (01.12.2026: Q132's «don't change»
                  // was dropped, and the session that asked never heard it)
                  ["open", "dropped"].contains(q["state"] as? String ?? "") else { return "No open question \(id)." }
            if q["context"] as? String == APPROVAL {
                // settled already (the session no longer waits): nothing to open (03.12.2026: a dropped one brought
                // its session up again); a dropped ordinary question still takes the answer, below
                guard q["state"] as? String == "open" else { return "Already settled: that session no longer waits for the permission, nothing to do. Say so in a sentence." }
                SessionLink.open(q["session"] as? String ?? "")
                return "Not sent: it is answered only by the owner's click in that session (open in front now). Say so in a sentence."
            }
            let session = q["session"] as? String ?? "", title = q["title"] as? String ?? ""
            if session.hasPrefix(PENDING) {   // a task the dispatcher has not placed: Clodex acts on the owner's choice
                let (state, text) = MainActor.assumeIsolated { Dispatcher.answered(pending: String(session.dropFirst(PENDING.count)), decision: decision) }
                if state == "answered" {
                    Database.shared.run("UPDATE questions SET state = 'answered', answer = ?, answered_at = ? WHERE id = ?", [answer, now(), id])
                }
                Log.info("questions", "pending task answered", ["id": id, "state": state])
                return text + " \(open().count) open questions left."
            }
            let message = "The user's answer to your question, passed on by Clodex (their voice secretary).\n\nYour question: \(q["text"] as? String ?? "")\nThe user's words: «\(words)»" + (decision.isEmpty ? "" : "\nIn short: \(decision)")
                + Corrector.heard(in: words)
            Database.shared.run("UPDATE questions SET state = 'sending', answer = ?, answered_at = ?, message = ? WHERE id = ?", [answer, now(), message, id])
            Outbox.reached(session)   // a new answer: its chat may be opened once for it
            if session == TEST {
                Database.shared.run("UPDATE questions SET state = 'answered' WHERE id = ?", [id])
                return "A test question: the answer is kept, not sent. \(open().count) open questions left."
            }
            if session.hasPrefix(EXTENSION) {   // a program on this Mac asked: it takes the answer itself
                guard Extensions.answered(session: session, words: words, decision: decision) else {
                    Database.shared.run("UPDATE questions SET state = 'open', answer = NULL, answered_at = NULL, message = NULL WHERE id = ?", [id])
                    return "Not sent: «\(title)» is not running now; the question stays open. Say so in a sentence."
                }
                Database.shared.run("UPDATE questions SET state = 'answered' WHERE id = ?", [id])
                Log.info("questions", "answered", ["id": id, "to": "extension"])
                return "Sent to «\(title)». \(open().count) open questions left."
            }
            if session == OWN {   // a question Clodex added itself: nothing to send, the answer is for Clodex to act on
                Database.shared.run("UPDATE questions SET state = 'answered' WHERE id = ?", [id])
                return "Your own question: the answer is kept, nothing to send — do what it asks (give_task, after the owner's yes). \(open().count) open questions left."
            }
            // owner 28.11.2026: an answer to a closed chat was lost; now it waits and goes when the chat can take it
            if let failure = deliver(id) {
                Log.info("questions", "answer waits", ["id": id, "why": failure])
                // a scheduled task's chat never takes it: another session may (owner 29.11.2026), the one the owner names
                if routable(id) {
                    return "Not sent: «\(title)» is a scheduled task's session, and it takes no messages. Ask the owner whether to pass the question, its context and their words to the dispatcher, which chooses the session that takes it (route, id \(id)) — no: it stays here, and they type it into that session themselves. \(open().count) open questions left."
                }
                return "Not sent yet to «\(title)» (\(failure)); Clodex sends it by itself as soon as it can. Say so in a few words. \(open().count) open questions left."
            }
            if SessionState.open(host: session)?.kind == .form {
                Outbox.open(session)   // the owner's own click is needed there: the chat is put in front, once
                return "Sent to «\(title)», but its session waits for the owner's click in its own question form in Claude Desktop (opened now): the answer is taken only after that. Say so in a sentence. \(open().count) open questions left."
            }
            let context = Executors.find(session).map { SessionReader.Context.now($0).sent } ?? ""
            return "Sent to «\(title)».\(context) \(open().count) open questions left."
        case "add":
            // owner 30.11.2026: «what needs my part, put into the open questions yourself»
            let text = (args["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 10 else { return "Give the question's text, clear without the session." }
            let session = (args["session"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            if let same = duplicate(text, session: session) {
                return "Already open as id \(same.id) (\(same.title)): not added again."
            }
            let s = session.isEmpty ? nil : Executors.find(session)
            // owner 30.11.2026: «which project is this about?» — a question Clodex added itself was kept with no project
            let folder = ((s?.cwd ?? "") as NSString).lastPathComponent
            let project = folder.isEmpty ? (args["project"] as? String ?? "").trimmingCharacters(in: .whitespaces) : folder
            guard !project.isEmpty else { return "Not added: say which project it concerns (project), or «all projects»." }
            let title = s?.title ?? (session.isEmpty ? "Clodex" : session)
            let priority = min(2, max(0, (args["priority"] as? Int) ?? Int(args["priority"] as? Double ?? 1)))
            let id = add(session: session.isEmpty ? OWN : session, title: title, agent: s?.kind.rawValue ?? "clodex",
                         project: project, priority: priority, text: String(text.prefix(400)),
                         options: args["options"] as? [String] ?? [], context: String((args["context"] as? String ?? "").prefix(600)))
            guard let id else { Log.warn("questions", "not added: the row was not saved"); return "Not added: Clodex could not save it." }
            Log.info("questions", "added by Clodex", ["id": id, "session": !session.isEmpty, "known": s != nil])
            return "Added as id \(id). \(open().count) open questions now."
        case "route":
            // owner 01.12.2026: no executors' list — Brain passes it to the dispatcher (routeTask), on the owner's yes
            return "Not routed: only through Brain."
        default:
            return "Unknown action."
        }
    }

    /// The owner's answers that never reached their session (a scheduled task's chat takes no messages), for the model
    /// to offer routing before anything else (30.11.2026: two answers of 28.11 waited a day, and the owner was asked the
    /// same questions again); "" — none.
    static func stuck() -> String {
        let rows = Database.shared.query("SELECT id, title, text, answer, answered_at FROM questions WHERE state = 'undelivered' ORDER BY id")
        guard !rows.isEmpty else { return "" }
        let lines = rows.compactMap { r -> String? in
            guard let id = r["id"] as? Int64 else { return nil }
            let to = routable(id) ? " It can go to the dispatcher, which chooses a session for it (route, id \(id)); else he types it into that session, or drops it (drop, id \(id))."
                : " The owner types it into that session, or drops it (drop, id \(id))."
            return "id \(id) · \(r["title"] as? String ?? "") · answered \(Times.local(r["answered_at"] as? Int64 ?? 0, "dd.MM HH:mm")): «\((r["answer"] as? String ?? "").prefix(200))» to «\((r["text"] as? String ?? "").prefix(160))»." + to
        }
        // his no to passing one on is a drop at once (02.12.2026: Clodex said «I won't pass it on» without a drop, offered
        // it again 20 minutes later, and the owner: «I already said not to pass it on»)
        return " Answers already given that never reached their session — offer to pass each on first; do not ask its question again."
            + " When he says not to pass one on, drop it (drop, its id) in that same turn, or it is offered again:\n" + lines.joined(separator: "\n")
    }

    /// Questions put off (later): how many and until when, so «no open questions» does not hide them (owner 30.11.2026:
    /// «let it mention there are postponed questions» — one put off until 07.12 went unsaid); "" — none.
    static func postponed() -> String {
        let rows = Database.shared.query("SELECT id, title, text, later_until FROM questions WHERE state = 'open' AND later_until > ? ORDER BY later_until", [now()])
        guard !rows.isEmpty else { return "" }
        return " Put off (say there are \(rows.count) and until when; read one out only if the owner asks): " + rows.map { r in
            "id \(r["id"] as? Int64 ?? 0) · \(r["title"] as? String ?? "") · until \(Times.local(r["later_until"] as? Int64 ?? 0, "dd.MM HH:mm")) · \((r["text"] as? String ?? "").replacingOccurrences(of: "\n", with: " ").prefix(100))"
        }.joined(separator: "; ")
    }

    /// «question id N» for a notice; a question the database did not take has no id to show.
    static func idText(_ id: Int64?) -> String { id.map { "question id \($0)" } ?? "the question could not be saved" }

    /// The session of a question Clodex adds of its own (not an agent's): nothing to answer into.
    static let OWN = "clodex"

    /// The session of a local extension's question (Extensions): «ext:<its key>»; the extension takes the answer.
    static let EXTENSION = "ext:"

    /// A question of a local extension (a program on this Mac, not an agent's session), kept and told as a notice like
    /// an agent's: `key` names it within the extension and keeps it from being added twice while open; the owner's
    /// answer goes to the extension (ClodexExtension.answered). Its id, the open one's when already there.
    @discardableResult
    static func askFromExtension(key: String, title: String, project: String, text: String, options: [String] = [],
                                 priority: Int = 1, context: String = "", notice: Bool = true) -> Int64? {
        let session = EXTENSION + key
        if let open = Database.shared.query("SELECT id FROM questions WHERE session = ? AND state = 'open'", [session]).first?["id"] as? Int64 {
            return open
        }
        let id = add(session: session, title: title, agent: "program", project: project, priority: priority, text: text,
                     options: options, context: context)
        Log.info("questions", id == nil ? "an extension's question not saved" : "asked by an extension",
                 ["id": id ?? 0, "chars": text.count, "options": options.count])
        if notice { Notices.shared.add("«\(title)» asks (\(Self.idText(id))): \(text)" + (options.isEmpty ? "" : " Options: " + options.joined(separator: "; ")),
                           cause: "A question from «\(title)», a program on this Mac", session: session, priority: priority) }
        return id
    }

    /// An own question (OWN) whose answer went out as a task to `to`: closed, the task named as its answer.
    @discardableResult
    static func settledByTask(_ id: Int64, to: String) -> Bool {
        guard Database.shared.query("SELECT id FROM questions WHERE id = ? AND session = ? AND state = 'open'", [id, OWN]).first != nil else { return false }
        Database.shared.run("UPDATE questions SET state = 'answered', answer = ?, answered_at = ? WHERE id = ?", ["Given as a task to \(to)", now(), id])
        Log.info("questions", "own question closed by a task", ["id": id, "to": to])
        return true
    }

    /// An open question with the same words from the same session (or of its own), one containing the other or nine
    /// tenths of their words shared: a question already in the list is not added again.
    static func duplicate(_ text: String, session: String) -> Question? {
        func words(_ s: String) -> Set<String> {
            Set(Words.fold(s.lowercased()).components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { $0.count > 2 })
        }
        let new = words(text)
        guard !new.isEmpty else { return nil }
        // one put off is still asked (30.11.2026: a question put off for a week)
        return open(withLater: true).first { q in
            guard q.session == (session.isEmpty ? OWN : session) || session.isEmpty else { return false }
            let old = words(q.text)
            let shared = Double(new.intersection(old).count)
            return old == new || new.isSubset(of: old) || old.isSubset(of: new) || shared >= 0.9 * Double(min(new.count, old.count))
        }
    }

    /// An answered question its scheduled task's chat cannot take (owner 29.11.2026: a daily check asked about another
    /// project's page), which another session may take instead.
    static func routable(_ id: Int64) -> Bool {
        guard let q = Database.shared.query("SELECT session, state FROM questions WHERE id = ?", [id]).first,
              q["state"] as? String == "undelivered", let session = q["session"] as? String,
              let task = ClaudeDesktop.record(session)?["scheduledTaskId"] as? String, !task.isEmpty else { return false }
        return true
    }

    /// route: the answered question as a task for the dispatcher (owner 01.12.2026: it chooses the session), or why
    /// not; marked routed once the dispatcher has it.
    static func routeTask(_ id: Int64?) -> (task: String, details: String, folder: String)? {
        guard let id, routable(id),
              let q = Database.shared.query("SELECT session, title, text, context, answer, answered_at FROM questions WHERE id = ?", [id]).first,
              (q["answered_at"] as? Int64 ?? .max) < DeleteGate.requestAt else { return nil }
        let folder = ExecutorMap.tilde(Executors.find(q["session"] as? String ?? "")?.cwd ?? "")
        var details = "A question of the scheduled task «\(q["title"] as? String ?? "")» (it works in \(folder); its session takes no messages), with your user's answer.\n\nThe question: \(q["text"] as? String ?? "")"
        if let context = q["context"] as? String, !context.isEmpty { details += "\nContext: \(context)" }
        details += "\nThe user's answer: «\(q["answer"] as? String ?? "")»"
        return ("Do what the user's answer to a scheduled task's question needs", details, folder)
    }

    /// The question routed: its task is with the dispatcher now.
    static func routed(_ id: Int64) {
        Database.shared.run("UPDATE questions SET state = 'routed' WHERE id = ?", [id])
        Log.info("questions", "routed to the dispatcher", ["id": id])
    }

    /// The session of the dispatcher's question about a pending task: «pending:<its id>» (owner 01.12.2026).
    static let PENDING = "pending:"

    /// The question about a pending task the dispatcher has not placed, kept and told as a notice; the open one's id
    /// when it is there already.
    @discardableResult
    static func askAboutPending(_ pending: String, project: String, text: String, context: String, options: [String]) -> Int64? {
        let session = PENDING + pending
        if let open = Database.shared.query("SELECT id FROM questions WHERE session = ? AND state = 'open'", [session]).first?["id"] as? Int64 {
            return open
        }
        let id = add(session: session, title: "Dispatcher", agent: "clodex", project: project, priority: 1, text: text,
                     options: options, context: context)
        Log.info("questions", id == nil ? "pending task's question not saved" : "pending task asked", ["id": id ?? 0, "pending": pending])
        Notices.shared.add("The dispatcher has not placed a task (\(Self.idText(id))): \(text)", cause: "A task the dispatcher has not placed",
                           session: session, priority: 1)
        return id
    }

    /// The pending task was delivered (the dispatcher's late answer, a session the owner named): its question closed.
    static func closePending(_ pending: String, to: String) {
        Database.shared.run("UPDATE questions SET state = 'answered', answer = ?, answered_at = ? WHERE session = ? AND state = 'open'",
                            ["Delivered to \(to)", now(), PENDING + pending])
    }

    /// `--questions-test add|check|own|clear|list`: test questions of a made-up session (their answers are never sent).
    static func test(_ what: String) -> String {
        switch what {
        case "add":
            let hour: Int64 = 3_600_000, t = now()
            add(session: TEST, title: "Test: the iPhone app", agent: "claude", project: "PhoneApp", priority: 2, at: t - 3 * hour,
                text: "The app's signing profile expires in 2 days. Renew it now with your Apple account, or wait for the next build?",
                options: ["Renew now", "Wait"])
            add(session: TEST, title: "Test: daily memory check", agent: "claude", project: "Clodex", priority: 1, at: t - 5 * hour,
                text: "Five daily prompts still point to the removed executors list. Replace the path with the current one?",
                options: ["Replace", "Leave"])
            add(session: TEST, title: "Test: the Android app", agent: "codex", project: "AndroidApp", priority: 0, at: t - 26 * hour,
                text: "Should the new voice be the default for everyone, or only for new installs?")
            return "added 3 test questions; open now: \(open().count)"
        case "own":   // open_questions add: added, the same not added twice, a different one added, an own one answered (removed after)
            var out: [String] = []
            let q = "Replace the removed executors list path in the five daily prompts with the current one?"
            out.append(tool(["action": "add", "text": q, "context": "A test.", "session": TEST, "priority": 1]))
            out.append(tool(["action": "add", "text": "Replace the removed executors list path in five daily prompts with the current one?", "session": TEST]))
            out.append(tool(["action": "add", "text": "Should the new voice be the default for everyone, or only for new installs?", "session": TEST]))
            let own = tool(["action": "add", "text": "A test question Clodex found itself: keep the old voice catalog as a fallback?"])
            out.append(own)
            if let id = Database.shared.query("SELECT id FROM questions WHERE session = ? ORDER BY id DESC LIMIT 1", [OWN]).first?["id"] as? Int64 {
                out.append(tool(["action": "answer", "id": id, "words": "Yes, keep it."]))
                Database.shared.run("DELETE FROM questions WHERE id = ?", [id])
            }
            Database.shared.run("DELETE FROM questions WHERE session = ?", [TEST])
            return out.joined(separator: "\n")
        case "program":   // a program's (an extension's) question: kept once, told as such, an answer no extension takes keeps it open
            var failed: [String] = []
            let a = askFromExtension(key: "check-program", title: "check program", project: "check", text: "Check program?",
                                     options: ["Yes", "No"], priority: 100, notice: false) ?? -1
            if askFromExtension(key: "check-program", title: "check program", project: "check", text: "Again?", notice: false) != a {
                failed.append("the same key was added twice")
            }
            if !tool(["action": "next"]).contains("a program on this Mac") { failed.append("next did not tell it as a program's") }
            if !tool(["action": "answer", "id": a, "words": "Yes."]).hasPrefix("Not sent") { failed.append("an answer nobody took was told as sent") }
            if Database.shared.query("SELECT state FROM questions WHERE id = ?", [a]).first?["state"] as? String != "open" {
                failed.append("an answer nobody took closed it")
            }
            Database.shared.run("DELETE FROM questions WHERE id = ?", [a])
            return failed.isEmpty ? "program: all checks passed" : "program: FAILED " + failed.joined(separator: "; ")
        case "check":   // the tool's steps on two rows of its own above any other (removed after)
            var failed: [String] = []
            // -1 for a row not saved: no row has it, so every check on it fails
            let a = add(session: TEST, title: "check A", agent: "claude", project: "check", priority: 100, text: "Check A?") ?? -1
            let b = add(session: TEST, title: "check B", agent: "claude", project: "check", priority: 99, text: "Check B?") ?? -1
            if !tool(["action": "next"]).hasPrefix("id \(a).") { failed.append("next did not give the most important") }
            _ = tool(["action": "later", "id": a])
            if !tool(["action": "next"]).hasPrefix("id \(b).") { failed.append("later did not put it off") }
            let week = Calendar.current.date(byAdding: .day, value: 7, to: Date())!
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
            _ = tool(["action": "later", "id": a, "until": f.string(from: week)])
            let until = Database.shared.query("SELECT later_until FROM questions WHERE id = ?", [a]).first?["later_until"] as? Int64 ?? 0
            if until != Int64(Calendar.current.startOfDay(for: week).timeIntervalSince1970 * 1000) { failed.append("later until did not put it off to that day") }
            if !tool(["action": "later", "id": a, "until": "2020-01-01"]).hasPrefix("Not put off") { failed.append("later until took a past day") }
            if duplicate("Check A?", session: TEST)?.id != a { failed.append("a put-off question is not seen as a duplicate") }
            // a put-off question named where the open ones are counted, listed or asked for (owner 30.11.2026)
            for action in ["summary", "list"] where !tool(["action": action]).contains("id \(a) · check A · until") {
                failed.append("\(action) does not name the put-off question")
            }
            if !tool(["action": "answer", "id": b, "words": "Yes", "decision": "Yes"]).hasPrefix("A test question") { failed.append("the test answer was not kept") }
            let state = Database.shared.query("SELECT state, answer FROM questions WHERE id = ?", [b]).first
            if state?["state"] as? String != "answered" || state?["answer"] as? String != "Yes\nIn short: Yes" { failed.append("the answer is not in the row") }
            if !tool(["action": "answer", "id": b, "words": "Again"]).hasPrefix("No open question") { failed.append("answered twice") }
            _ = tool(["action": "drop", "id": a])
            if open().contains(where: { $0.id == a }) { failed.append("drop left it open") }
            if !tool(["action": "answer", "id": a, "words": "No, keep it"]).hasPrefix("A test question") { failed.append("a dropped question took no answer") }
            // an own question given as a task is closed; another session's is not
            let own = add(session: OWN, title: "Clodex", agent: "clodex", project: "check", priority: 0, text: "Check own?") ?? -1
            if !settledByTask(own, to: "check executor") || open().contains(where: { $0.id == own }) { failed.append("an own question given as a task stayed open") }
            if settledByTask(own, to: "again") { failed.append("an own question closed twice") }
            let other = add(session: TEST, title: "check C", agent: "claude", project: "check", priority: 0, text: "Check C?") ?? -1
            if settledByTask(other, to: "check executor") { failed.append("a session's question closed by a task") }
            Database.shared.run("DELETE FROM questions WHERE id IN (?, ?, ?, ?)", [a, b, own, other])
            return failed.isEmpty ? "questions: all checks passed" : failed.map { "FAIL " + $0 }.joined(separator: "\n")
        case "ask":   // an agent's question as --ask brings it: kept and made a notice (both removed after)
            received(session: TEST, text: "Check: a question from a session?", options: ["Yes", "No"])
            let q = Database.shared.query("SELECT id, priority FROM questions WHERE session = ? ORDER BY id DESC LIMIT 1", [TEST]).first
            let n = Database.shared.query("SELECT id, session, text FROM notices WHERE session = ? ORDER BY id DESC LIMIT 1", [TEST]).first
            Database.shared.run("DELETE FROM questions WHERE id = ?", [q?["id"]])
            Database.shared.run("DELETE FROM notices WHERE id = ?", [n?["id"]])
            var failed: [String] = []
            if q?["priority"] as? Int64 != 1 { failed.append("the question was not kept") }
            if !((n?["text"] as? String)?.contains("question id \(q?["id"] ?? "")") ?? false) { failed.append("no notice names the question") }
            return failed.isEmpty ? "ask: all checks passed" : failed.map { "FAIL " + $0 }.joined(separator: "\n")
        case "clear":
            let n = Database.shared.query("SELECT COUNT(*) AS n FROM questions WHERE session = ?", [TEST]).first?["n"] as? Int64 ?? 0
            Database.shared.run("DELETE FROM questions WHERE session = ?", [TEST])
            return "removed \(n) test questions"
        default:
            let rows = Database.shared.query("SELECT id, state, priority, title, answer FROM questions ORDER BY priority DESC, at")
            return rows.isEmpty ? "no questions" : rows.map { r in
                "\(r["id"] ?? "") \(r["state"] ?? "") p\(r["priority"] ?? "") \(r["title"] ?? "")" + ((r["answer"] as? String).map { " → " + $0 } ?? "")
            }.joined(separator: "\n")
        }
    }
}
