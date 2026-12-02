import Foundation

/// Clodex watches the agent sessions and tells the owner what matters (owner 30.11.2026: «get a live stream from the
/// active sessions — what they write, what goes on — and tell me if something important happens»; chosen: every
/// finished turn judged). A session's turn that ended (no new lines for QUIET_S, its chat not working) is read from
/// the line after the last one judged; the quick model says whether it matters to the owner. A question or decision
/// for him goes to the open questions (not twice) and a notice names it; an error, a finished task or something
/// unexpected becomes a notice with its priority; the rest is passed by silently. A turn whose session sent Clodex a
/// message itself (Clodex --message, --ask) is not judged: that message is the report. Read only: nothing is sent to
/// a session.
final class SessionWatch {
    static let shared = SessionWatch()
    static let QUIET_S = 60.0, LOOK_S = 20.0, RECENT_S = 1800.0, TEXT_MAX = 4000, PER_SESSION_S = 120.0
    static let SOURCE = "session-watch"
    static let MARKS_KEY = "session_watch_marks"
    /// Off with `defaults write <bundle id> session_watch_off -bool true`.
    static var on: Bool { !UserDefaults.standard.bool(forKey: "session_watch_off") }

    static let PROMPT = """
        You watch an AI agent's session for its owner, who is busy elsewhere and hears only what matters. Below is the \
        end of one turn of the agent (the owner's last message first when there is one). Decide whether the owner \
        should hear of it now:
        question — the agent asks the owner something or waits for his decision (also a question at the end of a report);
        error — the agent stopped on a failure, is blocked, or cannot go on without the owner;
        done — a task the owner gave is finished: its final report;
        unexpected — something the owner should know at once: data lost or at risk, a security problem, a service \
        down, money or resources being spent, the agent doing what was not asked;
        none — progress notes, routine steps, a small change with nothing for the owner, acknowledgements, a turn \
        that only reports to another session. When unsure, none.
        text: for question — the question itself, clear without the session (what is asked, what the owner decides \
        it by), at most 300 characters; otherwise what happened and what, if anything, the owner has to do, in one or \
        two sentences. In the agent's language. priority: 2 — the owner must act soon, 1 — normal, 0 — minor.
        """
    static let SCHEMA: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["kind", "priority", "text", "options"], "properties": [
        "kind": ["type": "string", "enum": ["question", "error", "done", "unexpected", "none"]],
        "priority": ["type": "integer"],
        "text": ["type": "string"],
        "options": ["type": "array", "items": ["type": "string"]]]]

    private var timer: Timer?
    private var running = false
    private var judgedAt: [String: Date] = [:]
    /// session → the time (ms) of its last line judged, kept across restarts.
    private var marks: [String: Int64] {
        get { (UserDefaults.standard.dictionary(forKey: Self.MARKS_KEY) as? [String: Int64]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.MARKS_KEY) }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.LOOK_S, repeats: true) { [weak self] _ in self?.look() }
    }

    private func look() {
        guard Self.on, !running else { return }
        running = true
        Task.detached(priority: .utility) {
            await self.pass()
            DispatchQueue.main.async { self.running = false }
        }
    }

    /// One pass: each session whose turn ended since its mark, judged one after another.
    /// dry (`--session-watch [minutes]`): each session's lines of the last minutes judged, nothing kept or told.
    func pass(dry: Bool = false, minutes: Int = 30) async -> [String] {
        var out: [String] = []
        let now = Date()
        let live = ClaudeDesktop.live()
        // the watching session speaks to the owner in its own chat, not through Clodex (owner 30.11.2026)
        let watcher = Watch.session
        let recent = dry ? max(Self.RECENT_S, Double(minutes) * 60) : Self.RECENT_S   // a dry look back reaches its minutes
        for s in Executors.quickList() where now.timeIntervalSince(s.updated) < recent && s.id != watcher {
            let updated = Int64(s.updated.timeIntervalSince1970 * 1000)
            // first seen: from now on, what it did before is not news
            let mark: Int64
            if dry { mark = Int64(now.addingTimeInterval(-Double(minutes) * 60).timeIntervalSince1970 * 1000) }
            else if let kept = marks[s.id] { mark = kept } else { marks[s.id] = updated; continue }
            guard updated > mark, now.timeIntervalSince(s.updated) > Self.QUIET_S,
                  now.timeIntervalSince(judgedAt[s.id] ?? .distantPast) > Self.PER_SESSION_S else { continue }
            if s.kind == .claude, let row = live.first(where: { $0["sessionId"] as? String == s.cli }) {
                if row["status"] as? String == "busy" { continue }   // its turn goes on
                // held by its question form or a permission: ClaudeForms puts that question and closes it on the
                // owner's click (02.12.2026: judged here too, it was open twice; the click closed only the forms' copy and
                // the other was read out after he had answered). Its lines are passed: answered, they are not news.
                if Self.byForms(row) {
                    if !dry { marks[s.id] = updated }
                    Log.info("sessions", "turn passed: its form is the forms' question", ["session": s.id])
                    continue
                }
            }
            if s.kind == .codex, SessionState.codexRunning(s.id) { continue }
            judgedAt[s.id] = now
            let result = await judge(s, after: mark, dry: dry)
            out.append("\(s.title): \(result)")
            if !dry { marks[s.id] = updated }
        }
        return out
    }

    /// A Claude Desktop chat's live row: held by its question form or a permission (ClaudeForms' question, not this).
    static func byForms(_ row: [String: Any]) -> Bool { SessionState.chat(row).kind == .form }

    /// The turn's lines after the mark: what the model says of them, and what was done with it.
    private func judge(_ s: AgentSession, after mark: Int64, dry: Bool) async -> String {
        guard let file = Executors.transcript(s) else { return "no transcript" }
        let lines = SessionReader.parse(Executors.tail(file, bytes: 2_000_000), kind: s.kind).filter { $0.at > mark }
        guard lines.contains(where: { !$0.user }) else { return "no agent lines" }
        // the session reported to Clodex itself in this turn: its message is the report
        let first = lines.first?.at ?? mark
        let reported = Database.shared.query("SELECT COUNT(*) AS n FROM notices WHERE session = ? AND at >= ?", [s.id, first - 5000]).first?["n"] as? Int64 ?? 0
        let asked = Database.shared.query("SELECT COUNT(*) AS n FROM questions WHERE session = ? AND at >= ?", [s.id, first - 5000]).first?["n"] as? Int64 ?? 0
        if reported + asked > 0 { Log.info("sessions", "turn reported by the session itself", ["session": s.id]); return "reported itself" }
        let owner = lines.last(where: \.user).map { "The owner: " + String($0.text.prefix(600)) + "\n\n" } ?? ""
        var text = lines.filter { !$0.user }.map { ($0.ask ? "Agent asks: " : "Agent: ") + $0.text + ($0.options.isEmpty ? "" : " [" + $0.options.joined(separator: " | ") + "]") }
            .joined(separator: "\n\n")
        if text.count > Self.TEXT_MAX { text = "…" + String(text.suffix(Self.TEXT_MAX)) }
        let json: [String: Any]
        do {
            json = try await QuestionReview.ask("Session «\(s.title)» (\(s.agent), folder \((s.cwd as NSString).lastPathComponent)).\n\n" + owner + text,
                                                system: Self.PROMPT, schema: Self.SCHEMA, name: "turn", source: Self.SOURCE)
        } catch {
            Log.warn("sessions", "turn not judged", ["session": s.id, "error": "\(error)".prefix(200).description])
            return "the model failed"
        }
        let kind = json["kind"] as? String ?? "none"
        let said = (json["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let priority = min(2, max(0, (json["priority"] as? Int) ?? 1))
        Log.info("sessions", "turn judged", ["session": s.id, "kind": kind, "priority": priority, "chars": text.count])
        guard kind != "none", !said.isEmpty else { return "none" }
        if dry { return "\(kind) p\(priority): \(said)" }
        if kind == "question" {
            if let q = Questions.duplicate(said, session: s.id) { return "question already open (id \(q.id))" }
            let options = (json["options"] as? [String] ?? []).prefix(6).map { String($0.prefix(120)) }
            let id = Questions.add(session: s.id, title: s.title, agent: s.kind.rawValue, project: (s.cwd as NSString).lastPathComponent,
                                   priority: priority, at: lines.last?.at, text: String(said.prefix(400)), options: Array(options),
                                   context: String(text.suffix(600)))
            if id == nil { Log.warn("sessions", "question not saved", ["session": s.id]) }
            await MainActor.run {
                Notices.shared.add("«\(s.title)» asks (\(Questions.idText(id))): \(said)", cause: "A session's turn: a question (session id \(s.id))",
                                   session: s.id, priority: priority)
            }
            return "question \(id.map(String.init) ?? "not saved") p\(priority): \(said)"
        }
        let head = ["error": "stopped on a problem", "done": "finished", "unexpected": "something to know"][kind] ?? kind
        await MainActor.run {
            Notices.shared.add("«\(s.title)», \(head): \(said)", cause: "A session's turn: \(kind) (session id \(s.id))", session: s.id, priority: priority)
        }
        return "\(kind) p\(priority): \(said)"
    }
}
