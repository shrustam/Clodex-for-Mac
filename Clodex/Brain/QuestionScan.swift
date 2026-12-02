import Foundation

/// The open questions gathered from the owner's agent sessions, on request: the tool open_questions, action gather
/// (owner 29.11.2026: «not automatically — a tool Clodex runs when needed, the days its parameter»; before, every 15
/// minutes). The Claude and Codex sessions active in the last days and changed since their last look are read: only the
/// agent's messages after the user's last one count. Exact questions — the agent's question form, its turn's closing
/// question — are taken as they are; the agent's other text after the user's last message goes to the quick model (the
/// corrector's), only when it may hold a question, and gives the questions the agent waits for. Then QuestionReview
/// reads the looked-at sessions after their open questions (owner 29.11.2026: a question found already settled is not
/// left open; before, any message of the user closed all the session's earlier questions, without evidence). The
/// table question_scan keeps, per session, the user's last message and the agent's last line looked at.
final class QuestionScan {
    static let shared = QuestionScan()
    /// The days looked back when the model gives none, and at most.
    static let DAYS = 3, DAYS_MAX = 30
    /// A gathering longer than this goes on in the background and is told as a notice.
    static let WAIT_S = 25.0
    /// The agent's text after the user's last message given to the model, at most.
    static let TEXT_MAX = 4000
    /// A text that may hold a question or a decision for the user.
    static let MARKERS = Words.QUESTION_MARKERS

    static let PROMPT = """
        Below are an AI agent's last messages to its user, after the user's last message. List the questions and \
        decisions the agent waits for from the user: only what the user must answer or decide for the work to go on, \
        not rhetorical questions, not optional offers, and only those still open at the end: a question a later \
        message settles (done, decided, no longer needed) is left out. Each question self-contained: what is asked and what the user \
        needs to decide it, in the agent's language, at most 300 characters; context: what it is about, in plain words for \
        someone who has not read the session — what the agent did or found and what it proposes, at most 500 characters. \
        priority: 2 — the work waits on it, 1 — normal, 0 — minor. Reply with JSON only: {"questions": [{"text": "...", \
        "context": "...", "options": ["..."], "priority": 1}]}; none — {"questions": []}.
        """

    private var running = false
    /// The last estimate (estimate): a gathering soon after it goes on in the background at once, the owner was told
    /// how long it takes.
    private var estimatedAt = Date.distantPast
    var estimatedRecently: Bool { Date().timeIntervalSince(estimatedAt) < 900 }

    /// The answers and tasks kept for chats that could not take them, again every 2 minutes and soon after a launch.
    func start() {
        Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { _ in Questions.deliverKept(); Outbox.releaseStale(); Outbox.deliver() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { Questions.deliverKept(); Outbox.releaseStale(); Outbox.deliver() }   // and soon after a launch
        // the questions asked while Clodex was not running, DAYS back, after each launch (owner 02.12.2026: «make it
        // gather after a launch, 3 days»); only changed sessions are read, and it is told only when it found new ones
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { Task { @MainActor in _ = await self.gather(days: Self.DAYS, background: true, quiet: true) } }
        // the open questions settled in their sessions since (owner 29.11.2026), only the changed sessions read
        Timer.scheduledTimer(withTimeInterval: QuestionReview.PERIOD_S, repeats: true) { _ in
            Task.detached(priority: .utility) { _ = await QuestionReview.run() }
        }
    }

    /// One look over the sessions active in the last `days` days: what it found, for the model; a look longer than
    /// WAIT_S finishes in the background and is told as a notice.
    /// background: it goes on in the background at once (after an estimate the owner said yes to).
    /// quiet: told as a notice only when it found new questions (the gathering after a launch).
    @MainActor
    func gather(days: Int, background: Bool = false, quiet: Bool = false) async -> String {
        guard !running else { return "A gathering is running already: its result comes as a notice." + lastGathering() }
        running = true
        let days = min(Self.DAYS_MAX, max(1, days))
        Self.keep(["started": Date().timeIntervalSince1970, "days": days])
        let look = Task.detached(priority: .utility) { await self.look(days: days) }
        let wait = background ? 0.05 : Self.WAIT_S
        let report: Report? = await withTaskGroup(of: Report?.self) { group in
            group.addTask { await look.value }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let report else {
            Task { @MainActor in
                let report = await look.value
                self.running = false
                Self.finished(report)
                if quiet && report.added == 0 { return }
                Notices.shared.add("Gathering the open questions finished: \(report.summary). " + Self.told(report),
                                   cause: "Open questions gathered from the sessions", priority: 0)
            }
            return background ? "The gathering runs in the background; its result comes as a notice. Go on with the conversation."
                : "The gathering takes longer: it goes on, and its result comes as a notice."
        }
        running = false
        Self.finished(report)
        return "Sessions active in the last \(days) days: \(report.summary). " + Self.told(report)
    }

    /// The last gathering, kept across restarts (30.11.2026: it had finished, Clodex restarted, and asked whether it was
    /// lost Clodex could only guess): started, days, and when it ended, what it found.
    static let LAST_KEY = "question_gather_last"
    private static func keep(_ d: [String: Any]) { UserDefaults.standard.set(d, forKey: LAST_KEY) }
    private static func finished(_ r: Report) {
        var d = UserDefaults.standard.dictionary(forKey: LAST_KEY) ?? [:]
        d["finished"] = Date().timeIntervalSince1970
        d["summary"] = r.summary + (r.added > 0 ? "; new from " + r.sessions.joined(separator: ", ") : "")
        keep(d)
    }

    /// For summary: " The last gathering (3 days) started 04:01, finished 04:01: …"; "" — none yet.
    func lastGathering() -> String {
        guard let d = UserDefaults.standard.dictionary(forKey: Self.LAST_KEY), let started = d["started"] as? Double else { return "" }
        func at(_ t: Double) -> String { Times.local(Int64(t * 1000), Calendar.current.isDateInToday(Date(timeIntervalSince1970: t)) ? "HH:mm" : "d MMM HH:mm") }
        let head = " The last gathering (\(d["days"] as? Int ?? Self.DAYS) days) started \(at(started))"
        if let end = d["finished"] as? Double { return head + ", finished \(at(end)): \(d["summary"] as? String ?? "")." }
        return running ? head + ", still running." : head + " and was cut by a restart of Clodex before it finished: gather again if the owner wants it."
    }

    private static func told(_ r: Report) -> String {
        let open = Questions.open().count
        return (r.added > 0 ? "New from \(r.sessions.joined(separator: ", ")). " : "") + "\(open) open questions now; next gives the most important."
    }

    struct Report { var looked = 0, added = 0, closed = 0, calls = 0; var sessions: [String] = []; var ids: [Int64] = []; var summary: String {
        "looked at \(looked) changed sessions, \(calls) model calls, \(added) new questions, \(closed) closed"
    } }

    private func look(days: Int) async -> Report {
        var report = Report()
        var looked = Set<String>()
        // sessions active in the last days the model asked for: older ones are not news
        let since = Date().addingTimeInterval(-Double(days) * 86400)
        let seen = Dictionary(Database.shared.query("SELECT session, updated FROM question_scan").compactMap { row -> (String, Int64)? in
            guard let s = row["session"] as? String else { return nil }
            return (s, row["updated"] as? Int64 ?? 0)
        }, uniquingKeysWith: { a, _ in a })
        for session in Executors.quickList() where session.updated > since {
            let updated = Int64(session.updated.timeIntervalSince1970 * 1000)
            if let last = seen[session.id], last >= updated { continue }
            report.looked += 1
            looked.insert(session.id)
            let first = Database.shared.query("SELECT COALESCE(MAX(id), 0) AS n FROM questions").first?["n"] as? Int64 ?? 0
            let (added, closed, called) = await scan(session, updated: updated, days: days)
            if added > 0 {
                report.ids += Database.shared.query("SELECT id FROM questions WHERE id > ? AND session = ?", [first, session.id]).compactMap { $0["id"] as? Int64 }
            }
            report.added += added; report.closed += closed; report.calls += called ? 1 : 0
            if added > 0 { report.sessions.append(session.title) }
        }
        // the looked-at sessions' open questions, the new ones too, settled when their later lines show it
        if !looked.isEmpty {
            let review = await QuestionReview.run(sessions: looked, minAge: 0)
            report.closed += review.settled.count
            report.calls += review.calls
        }
        Log.info("questions", "look", ["looked": report.looked, "calls": report.calls, "added": report.added, "closed": report.closed])
        fillContexts()
        return report
    }

    /// Open questions gathered before contexts were kept: the agent's text up to the question (no model).
    private func fillContexts() {
        let db = Database.shared
        let rows = db.query("SELECT id, session, at FROM questions WHERE state = 'open' AND context = '' AND session != ?", [Questions.TEST])
        guard !rows.isEmpty else { return }
        var filled = 0
        for (session, group) in Dictionary(grouping: rows, by: { $0["session"] as? String ?? "" }) {
            guard let s = Executors.find(session), let file = Executors.transcript(s) else { continue }
            let lines = SessionReader.parse(Executors.tail(file, bytes: 3_000_000), kind: s.kind)
            for row in group {
                guard let id = row["id"] as? Int64, let at = row["at"] as? Int64 else { continue }
                let text = lines.filter { !$0.user && !$0.ask && $0.at <= at }.suffix(2).map(\.text).joined(separator: "\n")
                guard !text.isEmpty else { continue }
                db.run("UPDATE questions SET context = ? WHERE id = ?", [String(text.suffix(800)), id])
                filled += 1
            }
        }
        if filled > 0 { Log.info("questions", "contexts filled", ["count": filled]) }
    }

    /// One session: its questions closed by the user's newer message, the agent's new lines after it read.
    private func scan(_ s: AgentSession, updated: Int64, days: Int) async -> (Int, Int, Bool) {
        let db = Database.shared
        let row = db.query("SELECT owner_at, until FROM question_scan WHERE session = ?", [s.id]).first
        var until = row?["until"] as? Int64 ?? 0
        var ownerAt = row?["owner_at"] as? Int64 ?? 0
        defer {
            db.run("""
                INSERT INTO question_scan (session, updated, owner_at, until) VALUES (?, ?, ?, ?)
                ON CONFLICT(session) DO UPDATE SET updated = excluded.updated, owner_at = excluded.owner_at, until = excluded.until
                """, [s.id, updated, ownerAt, until])
        }
        guard let file = Executors.transcript(s) else { return (0, 0, false) }
        let lines = SessionReader.parse(Executors.tail(file, bytes: 3_000_000), kind: s.kind)
        let lastOwner = lines.lastIndex { $0.user }
        let newOwnerAt = lastOwner.map { lines[$0].at } ?? 0
        // the user wrote: whether that settles the earlier questions is QuestionReview's to judge, by the lines
        let closed = 0
        if newOwnerAt > ownerAt { ownerAt = newOwnerAt }
        // the agent's lines after the user's last message, not looked at before, and not older than the days asked
        // for (owner 28.11.2026: questions of 22.11 came long settled)
        let oldest = Int64(Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970 * 1000)
        let after = lines[((lastOwner ?? -1) + 1)...].filter { !$0.user && $0.at > until && $0.at >= oldest }
        guard !after.isEmpty else { return (0, closed, false) }
        until = after.map(\.at).max() ?? until
        // the agent sent its questions to Clodex itself (Clodex --ask) after the user's last message: they are here
        // already, its question form or closing question would repeat them (28.11.2026: one came twice). Counted only
        // within the lines looked at now (30.11.2026: a session whose tasks come from other sessions has no user line,
        // so its --ask questions of days before hid its closing question «build WebRTC for the simulator?»)
        let since = max(ownerAt, (after.map(\.at).min() ?? 0) - 60_000)
        let asked = db.query("SELECT COUNT(*) AS n FROM questions WHERE session = ? AND at >= ?", [s.id, since]).first?["n"] as? Int64 ?? 0
        if asked > 0 { return (0, closed, false) }
        let project = (s.cwd as NSString).lastPathComponent
        var added = 0
        for (i, ask) in after.enumerated() where ask.ask {
            // its context: the agent's text just before it (owner 28.11.2026: a question came without what it was about)
            let before = after[..<i].last { !$0.ask }?.text ?? ""
            Questions.add(session: s.id, title: s.title, agent: s.kind.rawValue, project: project, priority: 1,
                          at: ask.at, text: ask.text, options: ask.options, context: String(before.suffix(800)))
            added += 1
        }
        if added > 0 { return (added, closed, false) }   // the agent's own question form says what it waits for
        guard var text = Self.forModel(after) else { return (0, closed, false) }
        // its questions already open: not listed again in other words (30.11.2026: «move the daily checks to Clodex's
        // questions?» came a second time, reworded, as the agent said it again)
        // those put off too: a question put off for a week is still asked (30.11.2026)
        let known = db.query("SELECT text FROM questions WHERE session = ? AND state = 'open'", [s.id]).compactMap { $0["text"] as? String }
        if !known.isEmpty {
            text += "\n\nAlready open, asked by this agent before — do not list them again, even reworded; list only a different question:\n"
                + known.map { "- " + $0.prefix(300) }.joined(separator: "\n")
        }
        do {
            let answer = try await Self.ask(text)
            let json = answer.firstIndex(of: "{").flatMap { i in answer.lastIndex(of: "}").map { String(answer[i...$0]) } } ?? ""
            let found = (JSON.object(Data(json.utf8))?["questions"] as? [[String: Any]]) ?? []
            for q in found {
                guard let t = (q["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { continue }
                let priority = (q["priority"] as? Int) ?? Int((q["priority"] as? Double) ?? 1)
                Questions.add(session: s.id, title: s.title, agent: s.kind.rawValue, project: project, priority: min(2, max(0, priority)),
                              at: after.last?.at, text: String(t.prefix(400)), options: (q["options"] as? [String]) ?? [],
                              context: String((q["context"] as? String ?? "").prefix(600)))
                added += 1
            }
        } catch {
            Log.warn("questions", "model failed", ["error": "\(error)".prefix(200).description])
            until = row?["until"] as? Int64 ?? 0   // looked at again next time
        }
        return (added, closed, true)
    }

    /// The agent's text after the user's last message that goes to the model: none when the agent's question form or
    /// closing question says what it waits for, or when nothing in it looks like a question or a decision.
    static func forModel(_ after: [SessionReader.Line]) -> String? {
        guard !after.contains(where: \.ask) else { return nil }
        var text = after.map(\.text).joined(separator: "\n\n")
        if text.count > TEXT_MAX { text = "…" + String(text.suffix(TEXT_MAX)) }
        let folded = text.lowercased()
        return MARKERS.contains(where: { folded.contains($0) }) ? text : nil
    }

    struct Estimate {
        var days = DAYS, changed = 0, model = 0, seconds = 0.0
        var text: String {
            "\(changed) sessions changed in the last \(days) days, about \(model) of them need the model, about \(QuestionScan.duration(seconds))."
        }
    }

    /// What a gathering of these days would do, without the model and without changing anything (owner 29.11.2026:
    /// «an estimate before gathering»): the sessions it would read (changed since their last look), how many of them go
    /// to the model (as scan decides), and about how long — the past gatherings' calls on average, 3 s each before any.
    func estimate(days: Int) -> Estimate {
        let started = Date()
        var e = Estimate(days: min(Self.DAYS_MAX, max(1, days)))
        let since = Date().addingTimeInterval(-Double(e.days) * 86400)
        let oldest = Int64(since.timeIntervalSince1970 * 1000)
        let db = Database.shared
        var rows: [String: [String: Any]] = [:]
        for r in db.query("SELECT session, updated, owner_at, until FROM question_scan") { if let s = r["session"] as? String { rows[s] = r } }
        for s in Executors.quickList() where s.updated > since {
            let row = rows[s.id]
            if let last = row?["updated"] as? Int64, last >= Int64(s.updated.timeIntervalSince1970 * 1000) { continue }
            e.changed += 1
            guard let file = Executors.transcript(s) else { continue }
            let lines = SessionReader.parse(Executors.tail(file, bytes: 3_000_000), kind: s.kind)
            let lastOwner = lines.lastIndex { $0.user }
            let ownerAt = max(row?["owner_at"] as? Int64 ?? 0, lastOwner.map { lines[$0].at } ?? 0)
            let until = row?["until"] as? Int64 ?? 0
            let after = lines[((lastOwner ?? -1) + 1)...].filter { !$0.user && $0.at > until && $0.at >= oldest }
            guard !after.isEmpty else { continue }
            let asked = db.query("SELECT COUNT(*) AS n FROM questions WHERE session = ? AND at >= ?", [s.id, ownerAt]).first?["n"] as? Int64 ?? 0
            if asked == 0, Self.forModel(after) != nil { e.model += 1 }
        }
        let average = db.query("SELECT AVG(end_at - at) AS ms FROM model_usage WHERE source = 'questions' AND error = ''").first?["ms"] as? Double
        e.seconds = Double(e.model) * (average ?? 3000) / 1000 + Date().timeIntervalSince(started)
        estimatedAt = Date()
        Log.info("questions", "estimate", ["days": e.days, "changed": e.changed, "model": e.model, "s": Int(e.seconds),
                                           "ms": Int(Date().timeIntervalSince(started) * 1000)])
        return e
    }

    /// A duration as said: «20 seconds», «a minute», «4 minutes».
    static func duration(_ s: Double) -> String {
        if s < 45 { return "\(max(5, Int((s / 5).rounded()) * 5)) seconds" }
        if s < 90 { return "a minute" }
        return "\(Int((s / 60).rounded())) minutes"
    }

    /// The quick model: Claude's or the subscription's corrector model, its kept reasoning effort.
    static func ask(_ text: String) async throws -> String {
        try await QuickModel.text(system: PROMPT, user: text, source: "questions", timeout: 60)
    }
}
