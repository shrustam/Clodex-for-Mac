import AppKit
import Foundation

/// Notices ask first (owner 28.11.2026: «I may be away from the Mac and miss them»). What Clodex has to tell unasked —
/// a session's message, an agent's result, a failure of its own — is not spoken at once: the brain's answer to such a
/// turn waits in the database (table notices). When the owner is free (the screen is not locked, Clodex neither speaks
/// nor thinks, no dictation, nothing being said) Clodex asks in a short sentence whether to tell, naming what about,
/// and listens for the answer. Yes — the model calls the tool notices (tell) and tells them; later, or no answer in
/// ANSWER_S — they wait, and Clodex asks again in AGAIN_S or when the screen is unlocked. Several notices — one
/// question. The dialog shows only what Clodex said: the question and the notices told.
final class Notices {
    /// The UserDefaults keys this keeps.
    enum Key {
        static let nextAt = "notices_next_at"
        static let namedUntil = "notices_named_until"
        static let awayAt = "notices_away_at"
        static let heldUpTo = "notices_held_up_to"
        static let latestSession = "notices_latest_session"
        static let latestJob = "notices_latest_job"
        static let latestAt = "notices_latest_at"
    }

    static let shared = Notices()
    static let ANSWER_S = 15.0, AGAIN_S = 600.0, GAP_S = 4.0, START_S = 10.0, READ_GAP_S = 5.0, DRAFT_S = 20.0, LONG_DRAFT_S = 300.0, LONG_DRAFT_CHARS = 100
    /// The question's developer message begins so: its turn is spoken, not kept as a notice.
    static let ASK_HEAD = "Notices wait for the owner"

    static let TOOL: [String: Any] = [
        "type": "function", "name": "notices",
        "description": "The notices waiting for the owner (sessions' messages, agents' results, failures). tell — their texts, marked told: tell them briefly, in order, keeping where the work is (a page's address, a file) when one says it, and what exactly was done or fixed — which fault, what changes for the owner — never only «the errors were fixed» (also when the owner asks what is new, or to discuss or go through the notices — the menu's counter says «What notices and open questions are there for me? Read them out.»: he wants to hear them, not to change how they work). later — asked about again in 10 minutes, or in the minutes the owner names («in an hour» — 60). hold — the owner said no: not asked about again until a new one comes. away — the owner leaves or says not now to everything (good night, bye): nothing is asked or told, the latest task's news too, until the owner speaks to you again. A notice whose news you already said is passed over in silence. Which comes first is your choice (order); by default the most important, so the one told need not be the newest: never call it the newest unless you chose newest. count — how many notices wait and from whom, and how many open questions there are (nothing marked): the start of going through both. mute — the owner says not to bring up a project's notices and open questions until he asks (it lasts, in later conversations too; project as list names it); unmute — he asks for them again: call it first when he asks about a muted project's notices or questions. list — each waiting one with its id, when it came and its project (nothing marked), to pick the ones to close. drop — close the ones named in ids without telling them, when the owner says they no longer matter («close the old ones about X») or his words settle them — he says the work they report is finished or already in use («that update is finished, you already run on it» closes the waiting reports of its stages): list first, drop those that fit, then say how many you closed.",   // what was fixed: 03.12.2026, «the executor fixed both errors» was told without naming them, and the owner could not tell which; where the work is: 02.12.2026, a notice kept a published page's address and was told without it; drop: owner 01.12.2026, «the architecture update is finished, you already run on it» twice, and five waiting reports of its stages stayed
        "parameters": ["type": "object", "additionalProperties": false, "required": ["action"], "properties": [
            "action": ["type": "string", "enum": ["tell", "later", "hold", "away", "count", "list", "drop", "mute", "unmute"]],
            "project": ["type": "string", "description": "mute and unmute only: the project's name as list shows it."],
            "ids": ["type": "array", "items": ["type": "integer"], "description": "drop only: the ids (from list) to close."],
            "minutes": ["type": "integer", "description": "later only: the wait the owner named, in minutes (1 to 1440); without it 10."],
            // owner 03.12.2026: «make your answers as a voice secretary fast» — later, hold and away cost a second round
            // only to say «they wait»
            "say": ["type": "string", "description": "later, hold and away: what you say to the owner now, in a few words (they wait, when you ask again, good night). Said as written and your turn ends with it: call nothing else with it."],
            "within_minutes": WINDOW_PARAMS["within_minutes"]!, "older_than_minutes": WINDOW_PARAMS["older_than_minutes"]!,
            "order": ["type": "string", "enum": ["important", "newest", "oldest"], "description": "tell only: which comes first — important (the most important, then the newest; the default), newest, oldest. Choose it yourself from what the owner wants («the newest first», «in the order they came»); it stays for the following ones until he says no or later, or you pass another. The one your question named is told first anyway: the owner's yes was to it."]]]]

    /// A time filter the owner named for the notices and the open questions alike (owner 01.12.2026: «if I name a time
    /// filter or a time order, keep to it»): both tools take within_minutes / older_than_minutes, and it holds for the
    /// calls that follow for half an hour, so going through them one at a time keeps it; 0 for both ends it, and the
    /// menu's counter (a request for all) ends it too.
    struct Window {
        var since: Int64? = nil    // came at or after (ms)
        var before: Int64? = nil   // came before (ms)
        var at = Date.distantPast
        static let all = Window()
        var on: Bool { since != nil || before != nil }
        func holds(_ t: Int64) -> Bool { (since.map { t >= $0 } ?? true) && (before.map { t < $0 } ?? true) }
        var line: String {
            guard on else { return "" }
            let parts = [since.map { "came after \(Times.local($0, "dd.MM HH:mm"))" }, before.map { "came before \(Times.local($0, "dd.MM HH:mm"))" }].compactMap { $0 }
            return " (only those that \(parts.joined(separator: " and ")), the owner's filter)"
        }
    }
    static var window = Window.all
    static let HOLD_S: TimeInterval = 1800

    static let WINDOW_PARAMS: [String: Any] = [
        "within_minutes": ["type": "integer", "description": "Only those that came in the last N minutes, when the owner names a time («the last hour» — 60, «today» — the minutes since midnight, by the time of his line). It holds for the next calls of notices and open_questions for half an hour; 0 with older_than_minutes 0 — all again."],
        "older_than_minutes": ["type": "integer", "description": "Only those that came more than N minutes ago («older than a day» — 1440, «before today» — the minutes since midnight). Holds as within_minutes does."]]

    /// The window in force after this call's arguments: set by them, or the one named in the last half hour.
    static func window(_ args: [String: Any]) -> Window {
        let within = (args["within_minutes"] as? NSNumber)?.int64Value, older = (args["older_than_minutes"] as? NSNumber)?.int64Value
        if within != nil || older != nil {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            var w = Window(at: Date())
            if let within, within > 0 { w.since = now - within * 60_000 }
            if let older, older > 0 { w.before = now - older * 60_000 }
            window = w.on ? w : .all
            Log.info("notices", "time filter", ["within_min": within ?? 0, "older_min": older ?? 0])
        }
        if window.on && Date().timeIntervalSince(window.at) > HOLD_S { window = .all }
        return window
    }

    /// `--joint-list-test`: the time filter both tools share, and the menu's one request (nothing read or written).
    static func jointListTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append(what) } }
        let saved = window
        defer { window = saved }
        let now = Int64(Date().timeIntervalSince1970 * 1000), minute: Int64 = 60_000
        window = .all
        expect(!window(["action": "tell"]).on, "no filter by default")
        let hour = window(["within_minutes": 60])
        expect(hour.holds(now - 30 * minute) && !hour.holds(now - 90 * minute), "the last hour")
        expect(window(["action": "tell"]).on, "it holds for the next call")
        let old = window(["older_than_minutes": 1440])
        expect(!old.holds(now - 60 * minute) && old.holds(now - 2000 * minute) && old.since == nil, "older than a day replaces it")
        let both = window(["within_minutes": 120, "older_than_minutes": 60])
        expect(both.holds(now - 90 * minute) && !both.holds(now - 30 * minute) && !both.holds(now - 150 * minute), "between two times")
        expect(!window(["within_minutes": 0, "older_than_minutes": 0]).on, "0 and 0 end it")
        window = Window(since: now, at: Date().addingTimeInterval(-HOLD_S - 1))
        expect(!window([:]).on, "it ends after half an hour")
        expect(Window(since: now - minute).line.contains("came after"), "the filter is named in the answer")
        // the discussion's hold on set times (03.12.2026: the minute's quiet was told as checked live, the run never
        // reached its end): the judge's verdict, the timer and a live run are three checks
        let q = TOPIC_QUIET_S
        expect(topicWaits(open: true, pending: false, quiet: 0, urgent: false), "open, nothing pending: waits at once")
        expect(topicWaits(open: true, pending: false, quiet: q - 1, urgent: false), "open, nothing pending: waits before the minute")
        expect(!topicWaits(open: true, pending: false, quiet: q + 1, urgent: false), "open, nothing pending: goes on after the minute")
        expect(topicWaits(open: true, pending: true, quiet: q * 10, urgent: false), "an answer pending: waits past the minute")
        expect(!topicWaits(open: false, pending: false, quiet: 0, urgent: false), "a finished discussion holds nothing")
        expect(!topicWaits(open: true, pending: true, quiet: 0, urgent: true), "a priority notice never waits")
        // a decision with buttons (03.12.2026: a report's question took a shown draft's «Send it?» buttons)
        let d = DECISION_S
        expect(decisionWaits(age: 30, own: false, endedSince: false, urgent: false), "a decision's buttons hold the notices")
        expect(!decisionWaits(age: d + 1, own: false, endedSince: false, urgent: false), "not past ten minutes")
        expect(!decisionWaits(age: 30, own: true, endedSince: false, urgent: false), "the notices' own question holds nothing")
        expect(!decisionWaits(age: 30, own: false, endedSince: true, urgent: false), "nor after the owner ended the conversation")
        expect(!decisionWaits(age: 30, own: false, endedSince: false, urgent: true), "nor a priority notice")
        expect(Conversation.lastQuestion("The draft is ready. Send it?") == "Send it?", "the question sentence")
        expect(Conversation.lastQuestion("Done. Shall I push? Say so.") == "Shall I push?", "the last asking sentence")
        expect(Conversation.lastQuestion("All done.").isEmpty, "no question: none")
        let en = Greeting.COUNTER["en"] ?? ""
        expect(en.contains("notices") && en.contains("open questions"), "the menu's request asks for both")
        expect(Greeting.COUNTER.count >= 11, "the request in every language")
        return failed
    }

    /// link — the session the dialog's line of its telling opens (SessionLink): its session, or a Codex job's thread.
    struct Notice { let id: Int64; let at: Int64; let cause: String; let text: String; var session = ""; var link = ""; var priority = 1 }

    private var locked = false
    /// The earliest time of the next question, kept across restarts (owner 28.11.2026: a «later» was forgotten by a
    /// restart and the notice was asked again at once).
    private var nextAt = max(Date().addingTimeInterval(5), Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: Key.nextAt))) {
        didSet { UserDefaults.standard.set(nextAt.timeIntervalSince1970, forKey: Key.nextAt) }
    }
    private var timer: Timer?
    /// The owner listens to the notices one after another (owner 29.11.2026: «go on reading them instead of keeping
    /// silent; I'll stop you when I've had enough» — started by the menu's notices counter): ended by no, later, a
    /// click on the speaking button or the dialog's end; while it holds, the next is told after a pause, unasked.
    private(set) var reading = false
    /// The order the model chose (30.11.2026: the owner asked for the newest first, the most important came, a notice
    /// from the morning, called the newest; then: «let Clodex choose the order of the questions and notices itself»).
    private var order = "important"
    /// The wait a question's end set (AGAIN_S) does not hold the reading the owner asked for (29.11.2026: after the
    /// first notice the rest waited ten minutes, until the owner asked why).
    /// The wait the owner named himself (later with minutes): until then a new notice does not cut it short, nor
    /// coming back to the screen (owner 30.11.2026: «ask in an hour, not sooner»); his own request still can.
    private var namedUntil = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: Key.namedUntil)) {
        didSet { UserDefaults.standard.set(namedUntil.timeIntervalSince1970, forKey: Key.namedUntil) }
    }

    /// The owner's own request (the counter clicked) ends a hold too: else the reading found «none left» with all of
    /// them held (30.11.2026: 36 waiting, held by «put them off until I ask», then his click read nothing).
    /// The owner asked about the notices himself (the menu's counter): the holds end, so none stays hidden from him.
    func ownerAsked() { namedUntil = .distantPast; heldUpTo = 0; Log.info("notices", "holds ended: the owner asked") }
    func startReading() { reading = true; namedUntil = .distantPast; heldUpTo = 0; nextAt = Date(); Log.info("notices", "reading started") }
    func stopReading(_ why: String) {
        order = "important"
        nextReady = nil   // the owner stopped going through them: a «next» now is the model's to read
        guard reading else { return }
        reading = false
        Log.info("notices", "reading ended", ["why": why])
    }
    /// The notices up to this id are not asked about again (owner 29.11.2026: «no, and stop asking me» — it asked about
    /// the same ones every 10 minutes); a newer one is asked about with them, the owner may ask for them any time.
    /// When the owner said goodbye (notices away), 0 — not away; kept across restarts.
    private var awayAt = UserDefaults.standard.double(forKey: Key.awayAt) {
        didSet { UserDefaults.standard.set(awayAt, forKey: Key.awayAt) }
    }
    private var heldUpTo = Int64(UserDefaults.standard.integer(forKey: Key.heldUpTo)) {
        didSet { UserDefaults.standard.set(Int(heldUpTo), forKey: Key.heldUpTo) }
    }
    /// A question was asked: until the conversation is quiet for ANSWER_S.
    private var asking = false
    private var startedConversation = false
    private var quietSince: Date?
    private var lastDraft = ""

    /// At launch: the lock state, its changes, and a look every two seconds.
    func start() {
        locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked()
        }
        center.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.locked = false
            self.nextAt = max(self.namedUntil, Date().addingTimeInterval(3))   // the owner is back: asked soon
            Log.info("notices", "screen unlocked", ["waiting": self.waiting().count])
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        let count = waiting().count
        if count > 0 { Log.info("notices", "waiting at launch", ["count": count]) }
    }

    /// A turn without the owner's request ended with this to say.
    /// session — the agent session it came from (read_session may read it), from the cause's «(session id …)».
    /// priority (owner 28.11.2026: «as with the questions»): 2 — the owner has to act (a delivery failed), 1 — an
    /// agent's question or result, 0 — a summary; told the most important first, then the newest.
    /// link — the session its telling's line in the dialog opens (owner 29.11.2026), when not its session (a Codex
    /// job's thread: the turn's source session, Brain).
    func add(_ text: String, cause: String, session: String? = nil, link: String? = nil, priority: Int = 1) {
        let id = session ?? cause.range(of: #"\(session id ([^)\s]+)\)"#, options: .regularExpression)
            .map { String(cause[$0].dropFirst(12).dropLast()) } ?? ""
        let opens = link.flatMap { $0.isEmpty ? nil : $0 } ?? id
        Database.shared.run("INSERT INTO notices (at, cause, text, session, priority, link) VALUES (?, ?, ?, ?, ?, ?)",
                            [Int64(Date().timeIntervalSince1970 * 1000), cause, text, id, Int64(priority), opens])
        Log.info("notices", "kept", ["chars": text.count, "waiting": waiting().count, "locked": locked])
        // a new notice is asked about at the next quiet moment: «later» put off the ones the owner had heard of
        // (owner 28.11.2026: the answer to a request just given waited ten minutes)
        if nextAt > Date(), Date() >= namedUntil { nextAt = Date() }
    }

    /// Marks waiting notices told: said (no reason), or closed unsaid with why (closedUnsaid lists those). The one way a
    /// single notice is closed (review 02.12.2026: nine statements differed, and some closed unsaid ones had no reason).
    func markTold(_ ids: [Int64], unsaid reason: String? = nil) {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        for id in ids {
            if let reason { Database.shared.run("UPDATE notices SET told_at = ?, reason = ? WHERE id = ? AND told_at IS NULL", [now, reason, id]) }
            else { Database.shared.run("UPDATE notices SET told_at = ? WHERE id = ? AND told_at IS NULL", [now, id]) }
        }
    }

    /// Closes the waiting notices of a cause, untold, once what they ask for is done (a dispatcher set while «dispatcher
    /// missing» still waited, 01.12.2026: Clodex would have offered to make one again); how many.
    @discardableResult
    func close(cause: String, reason: String) -> Int {
        let n = Database.shared.query("SELECT COUNT(*) AS n FROM notices WHERE told_at IS NULL AND cause = ?", [cause]).first?["n"] as? Int64 ?? 0
        guard n > 0 else { return 0 }
        Database.shared.run("UPDATE notices SET told_at = ?, reason = ? WHERE told_at IS NULL AND cause = ?", [Int64(Date().timeIntervalSince1970 * 1000), reason, cause])
        Log.info("notices", "closed untold", ["cause": cause, "count": n])
        return Int(n)
    }

    /// Whether a notice of this cause still waits.
    func waits(cause: String) -> Bool {
        (Database.shared.query("SELECT COUNT(*) AS n FROM notices WHERE told_at IS NULL AND cause = ?", [cause]).first?["n"] as? Int64 ?? 0) > 0
    }

    /// Where the owner's latest task went: a session (Claude chat, Codex thread) or a Codex job (owner 29.11.2026: «the
    /// updates on my latest task come at once, without waiting» — he waited for a report that sat in the queue unsaid).
    /// Its notices are told without the question first, also while Clodex's last question waits for an answer.
    /// Kept across restarts: an agent's install restarts Clodex just before it reports.
    private var latest: (session: String, job: Int, at: Date)? = {
        let d = UserDefaults.standard
        guard let at = d.object(forKey: Key.latestAt) as? Date else { return nil }
        return (d.string(forKey: Key.latestSession) ?? "", d.integer(forKey: Key.latestJob), at)
    }()
    static let LATEST_S = 3600.0

    func handed(session: String = "", job: Int = 0) {
        latest = (session, job, Date())
        let d = UserDefaults.standard
        d.set(session, forKey: Key.latestSession)
        d.set(job, forKey: Key.latestJob)
        d.set(Date(), forKey: Key.latestAt)
        Log.info("notices", "latest task", ["session": session, "job": job])
    }

    /// A notice about the latest task: from its session, or the end of its Codex job (cause «Codex job N …»).
    func isLatest(_ n: Notice) -> Bool {
        // only what came after the task was given: older notices of the same session are not about it
        guard let l = latest, Date().timeIntervalSince(l.at) < Self.LATEST_S,
              n.at >= Int64(l.at.timeIntervalSince1970 * 1000) else { return false }
        if !l.session.isEmpty, n.session == l.session || n.cause.contains(l.session) { return true }
        return l.job > 0 && (n.cause.hasPrefix("Codex job \(l.job) ") || n.cause.contains("«Codex job \(l.job)»"))
    }

    /// Why a waiting notice is not said now, logged when it changes (29.11.2026: one waited unsaid and the log did not
    /// tell why).
    private var blocker = "", logged = "", loggedAt = Date.distantPast
    private func held(_ why: String) {
        blocker = why
        // at most one line in 30 s (during a talk the reason changes every few seconds), and a reason that lasts is
        // logged too, not only a change
        guard !why.isEmpty, why != logged || Date().timeIntervalSince(loggedAt) > 30,
              Date().timeIntervalSince(loggedAt) > 30 else { return }
        logged = why
        loggedAt = Date()
        Log.info("notices", "waits", ["why": why, "count": waiting().count, "reading": reading,
                                      "floor_db": Int(Conversation.shared.roomFloor)])
    }

    /// withMuted: a muted project's too (Muted), for list and drop.
    func waiting(withMuted: Bool = false) -> [Notice] {
        let list = Database.shared.query("SELECT id, at, cause, text, session, link, priority FROM notices WHERE told_at IS NULL ORDER BY priority DESC, id DESC").compactMap { row -> Notice? in
            guard let id = row["id"] as? Int64, let text = row["text"] as? String else { return nil }
            return Notice(id: id, at: row["at"] as? Int64 ?? 0, cause: row["cause"] as? String ?? "", text: text,
                          session: row["session"] as? String ?? "", link: row["link"] as? String ?? "",
                          priority: Int(row["priority"] as? Int64 ?? 1))
        }
        // a notice of questions no longer open (answered, dropped, or settled in their session) is not news
        let stale = list.filter { n in
            guard let r = n.text.range(of: #"question ids? [\d, ]+"#, options: .regularExpression) else { return false }
            let ids = n.text[r].components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int64($0) }
            return !ids.isEmpty && ids.allSatisfy { q in
                Database.shared.query("SELECT state FROM questions WHERE id = ?", [q]).first?["state"] as? String != "open"
            }
        }
        if !stale.isEmpty {
            markTold(stale.map(\.id), unsaid: "not asked: its questions are closed")
            Log.info("notices", "dropped: their questions are closed", ["count": stale.count])
        }
        return list.filter { n in
            !stale.contains { $0.id == n.id } && (withMuted || !Muted.of(session: n.session.isEmpty ? n.link : n.session))
        }
    }

    /// The telling made ready with the question (owner 28.11.2026: «prepare it first, then on my yes speak at once»).
    static let TELL_MARK = "---TELL---"
    static let YES = Words.YES
    private var prepared: (text: String, at: Date)?
    /// Kept across restarts (01.12.2026: installs restarted Clodex after it offered a notice; the owner's later yes
    /// told another one, and the offered one was retold from memory and stayed unmarked, to be offered again).
    private var askedIds: [Int64] = (UserDefaults.standard.array(forKey: "noticesAskedIds") as? [NSNumber])?.map(\.int64Value) ?? [] {
        didSet { UserDefaults.standard.set(askedIds.map { NSNumber(value: $0) }, forKey: "noticesAskedIds") }
    }
    private var askedAt = Date.distantPast

    /// The question was ready but the owner began speaking meanwhile: not said, asked again a little later.
    func dropQuestion() {
        asking = false
        prepared = nil
        nextAt = Date().addingTimeInterval(20)
        if startedConversation && Conversation.shared.active && Conversation.shared.pending.isEmpty { Conversation.shared.stop("notices: owner speaking") }
        startedConversation = false
        Log.info("notices", "question not said: the owner speaks")
    }

    /// The question's turn asked nothing or failed: nothing said, asked again in AGAIN_S.
    /// The update on the latest task was not told (its turn failed): tried again in a minute, not every few seconds.
    func latestFailed() {
        nextAt = max(nextAt, Date().addingTimeInterval(60))
        Log.info("notices", "latest task's update not told: the turn failed")
    }

    /// The asking turn asked nothing: the model found the notice settled — all of it, by its prompt (03.12.2026: one
    /// decided question closed a notice whose other finding was never told) (01.12.2026: an open question the owner had
    /// decided in reply to its session's report was offered again every 10 minutes, and the 18 notices behind it never
    /// came). That notice is closed untold, so the next one is asked after a short pause, not the same one again.
    /// settled: false — the turn failed (no network, a refused call): nothing was judged, the notice waits and is
    /// offered again in AGAIN_S.
    func notAsked(settled: Bool = true) {
        guard asking else { return }
        asking = false
        prepared = nil
        guard settled else {
            nextAt = Date().addingTimeInterval(Self.AGAIN_S)
            startedConversation = false
            askedIds = []
            Log.info("notices", "question not said: the turn failed")
            return
        }
        markTold(askedIds, unsaid: "not asked: settled")
        let left = waiting().count
        nextAt = Date().addingTimeInterval(left > 0 ? 30 : Self.AGAIN_S)
        startedConversation = false
        Log.info("notices", "question not said: the turn asked nothing", ["closed": askedIds.count, "left": left])
        askedIds = []
    }

    /// An asking turn with no telling kept apart (no TELL_MARK) that said more than a question does told the notice
    /// itself (03.12.2026: notice 73 was told within the question about the next one, stayed unread and was offered
    /// again): it is marked told; the question's answer then concerns the next one.
    static let TOLD_IN_ASK = 200
    /// The open questions a told report reminded of, and when: not again within MENTION_S.
    private var mentioned: [Int64: Date] = [:]
    static let MENTION_S = 600.0
    func toldInAsk(_ text: String) {
        guard asking, text.count >= Self.TOLD_IN_ASK, !askedIds.isEmpty else { return }
        markTold(askedIds)
        Log.info("notices", "told within the question", ["count": askedIds.count, "chars": text.count])
        // the question's conversation goes on as it was; a yes now tells the next one (no asked ids)
        askedIds = []
        prepared = nil
    }

    /// The question's turn ended: its telling kept for a yes.
    func prepare(_ text: String) {
        guard asking, !text.isEmpty else { return }
        prepared = (text, Date())
        Log.info("notices", "telling prepared", ["chars": text.count])
    }

    /// The owner's short yes to the question, the telling ready and its notices still the waiting ones: the telling to
    /// say at once (the notices marked told); else nil, and the request goes to the model as usual.
    func quickYes(_ request: String) -> String? {
        guard asking, let ready = prepared, Date().timeIntervalSince(ready.at) < 120 else { return nil }
        let words = request.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        // one misheard word among two yes words still counts (owner 28.11.2026: a yes with one misheard word went to the model)
        let yes = words.filter { Self.YES.contains($0) }.count
        guard !words.isEmpty, words.count <= 4, yes == words.count || (yes >= 2 && words.count - yes == 1) else { return nil }
        let told = Self.first(waiting())
        guard told.map(\.id) == askedIds else { return nil }   // another came first meanwhile: the model tells it
        markTold(askedIds)
        toldAts = told.map(\.at)
        toldLinks = told.map(\.link)
        prepared = nil
        Log.info("notices", "told at once", ["count": askedIds.count])
        return ready.text
    }

    /// The next notice's telling made ready in the background (owner 03.12.2026: «you think long over each next notice;
    /// if they are in your database already, don't think so long; I want your answers as a voice secretary to be
    /// fast»): once a notice is told and more wait, the quick model writes the next one's telling; the owner's short
    /// «next» (Words.NEXT) then has it said at once, as quickYes says the asked one. What the telling cannot know of —
    /// a decision waiting, more notices or an open question of the same session, a finding handed on, a conversation
    /// that moved on — leaves the turn to the model, as before.
    static let NEXT_SOURCE = "notice-telling"
    static let NEXT_S = 120.0
    static let SKIP = "SKIP"
    static let NEXT_PROMPT = """
        You are Clodex, the owner's voice secretary, going through the notices that wait for him (other sessions' \
        messages, agents' results, failures) one at a time. Write what you will say aloud when he asks for the next \
        one: tell this notice briefly, naming when it came and its project as its line says, keeping where the work is \
        (a page's address, a file) when it says it and what exactly was done or fixed (which fault, what changes for \
        him; never only «the errors were fixed»), and ending with what it needs from the owner: a decision, a check \
        (what to try) or nothing («nothing is needed from you»). When it needs nothing from him and more wait, end with \
        a short offer of the next as a statement, not a question (he says «next» for it); never say how many wait. \
        Plain spoken text: no lists, no markdown, nothing about yourself. Write in the language of the conversation's \
        lines (the owner's). When those lines show this notice's news was already said, answer only SKIP.
        """
    private var nextReady: (ids: [Int64], text: String, at: Date, line: Int64)?
    private var nextGeneration = 0

    /// A notice was just told (its line is the dialog's last): the next one's telling is made ready, when one waits and
    /// nothing already known would hold it back.
    func prepareNext() {
        nextReady = nil
        nextGeneration += 1
        guard !reading, !questionWaits else { return }   // the reading tells on by itself; a question's yes has its own telling
        let all = ordered(Self.window([:]))
        let one = Self.first(all)
        guard !one.isEmpty else { return }
        let state = holds(one)
        if let why = Self.nextHolds(NextCheck(ready: one.map(\.id), first: one.map(\.id), decision: state.decision,
                                              sameSession: state.sameSession, openQuestion: state.openQuestion, handed: state.handed)) {
            Log.info("notices", "next telling not prepared", ["why": why])
            return
        }
        let g = nextGeneration, line = Transcript.lastId(), ids = one.map(\.id), left = all.count - one.count
        let user = "The conversation's last lines:\n" + Corrector.recentDialog() + "\n\nThe notice to tell next:\n" + Self.lines(one)
            + "\n" + (left > 0 ? "\(left) more wait after it." : "None waits after it.")
        let started = Date()
        Task.detached(priority: .userInitiated) {
            let text: String?
            do { text = try await QuickModel.text(system: Self.NEXT_PROMPT, user: user, source: Self.NEXT_SOURCE, timeout: 30, effort: .corrector) }
            catch { text = nil; Log.warn("notices", "next telling failed", ["error": "\(error)".prefix(200).description]) }
            DispatchQueue.main.async {
                guard g == self.nextGeneration, let text, !text.isEmpty else { return }
                self.nextReady = (ids, text, Date(), line)
                Log.info("notices", "next telling prepared", ["ids": ids.map(String.init).joined(separator: ","), "chars": text.count,
                                                              "skip": Self.skips(text), "ms": Int(Date().timeIntervalSince(started) * 1000)])
            }
        }
    }

    /// The owner's short «next», the next telling ready and nothing holding it: the telling to say at once (its notices
    /// marked told); else nil, and the request goes to the model as usual.
    func quickNext(_ request: String) -> String? {
        guard Self.isNext(request), let ready = nextReady else { return nil }
        let first = Self.first(ordered(Self.window([:])))
        let state = holds(first)
        // only the owner's request since the telling was prepared: anything else said or done, and «next» may be about it
        let since = Database.shared.query("SELECT kind FROM dialog WHERE id > ? ORDER BY id", [ready.line]).map { $0["kind"] as? String ?? "" }
        let words = Self.words(request)
        let check = NextCheck(asking: questionWaits, ready: ready.ids, first: first.map(\.id), age: Date().timeIntervalSince(ready.at),
                              skip: Self.skips(ready.text), movedOn: since != ["user"],
                              yesToQuestion: words.contains(where: Words.YES.contains) && !Conversation.lastQuestion(Conversation.shared.lastSaid).isEmpty,
                              decision: state.decision, sameSession: state.sameSession, openQuestion: state.openQuestion, handed: state.handed)
        if let why = Self.nextHolds(check) {
            Log.info("notices", "next not told at once", ["why": why])
            nextReady = nil
            return nil
        }
        markTold(first.map(\.id))
        toldAts = first.map(\.at)
        toldLinks = first.map(\.link)
        nextReady = nil
        Log.info("notices", "told at once", ["count": first.count, "ids": first.map { String($0.id) }.joined(separator: ","), "by": "next"])
        return ready.text
    }

    /// The notices' question waits for its answer: the one it asked about is not told yet (a quick yes told it, and the
    /// question only waits for the conversation's quiet to end).
    private var questionWaits: Bool { asking && waiting().contains { askedIds.contains($0.id) } }

    /// What, of the state outside the telling, keeps these notices for the model.
    private func holds(_ list: [Notice]) -> (decision: Bool, sameSession: Bool, openQuestion: Bool, handed: Bool) {
        let ids = Set(list.map(\.id))
        func key(_ n: Notice) -> String { n.session.isEmpty ? n.link : n.session }
        let sessions = Set(list.map(key).filter { !$0.isEmpty })
        let same = waiting().contains { !ids.contains($0.id) && sessions.contains(key($0)) }
        let open = sessions.contains { s in
            (Database.shared.query("SELECT COUNT(*) AS n FROM questions WHERE session = ? AND state = 'open'", [s]).first?["n"] as? Int64 ?? 0) > 0
        }
        return (decisionWaiting() != nil, same, open, list.contains { Watch.handed(about: $0.text) != nil })
    }

    static func words(_ request: String) -> [String] {
        Words.fold(request.lowercased()).components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
    }

    /// A plain «next»: at most four words, one of them Words.NEXT, the rest yes words or fillers; «next about the
    /// project X» names more than the next one and goes to the model.
    static func isNext(_ request: String) -> Bool {
        let words = words(request)
        guard !words.isEmpty, words.count <= 4, words.contains(where: Words.NEXT.contains) else { return false }
        return words.allSatisfy { Words.NEXT.contains($0) || Words.YES.contains($0) || Words.FILLERS.contains($0) }
    }

    static func skips(_ text: String) -> Bool {
        text.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).uppercased() == SKIP
    }

    struct NextCheck {
        var asking = false
        var ready: [Int64] = []
        var first: [Int64] = []
        var age: TimeInterval = 0
        var skip = false
        /// a line other than the owner's «next» came after the telling the preparation saw
        var movedOn = false
        /// the request holds a yes and Clodex's last words asked something: the yes may answer that
        var yesToQuestion = false
        var decision = false
        var sameSession = false
        var openQuestion = false
        var handed = false
    }

    /// Why a prepared telling is not said at once; nil — it is. Pure: --quick-next-test runs it.
    static func nextHolds(_ c: NextCheck) -> String? {
        if c.asking { return "the notices' question waits for its answer" }
        if c.ready.isEmpty || c.ready != c.first { return "another notice comes first now" }
        if c.age > NEXT_S { return "prepared over two minutes ago" }
        if c.skip { return "its news was already said" }
        if c.movedOn { return "the conversation moved on" }
        if c.yesToQuestion { return "a yes may answer Clodex's question" }
        if c.decision { return "a decision's buttons wait" }
        if c.sameSession { return "more notices of its session wait" }
        if c.openQuestion { return "its session's open question waits" }
        if c.handed { return "the watching handed it on" }
        return nil
    }

    /// `--quick-next-test` (no database, no model): which phrases are a plain «next», when a prepared telling is said at
    /// once, and the brain's rounds that go light or end at once (Brain.light, Brain.ending).
    static func quickNextTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append(what) } }
        for (phrase, next) in Words.NEXT_SAMPLES { expect(isNext(phrase) == next, "«\(phrase)» is \(next ? "" : "not ")a plain next") }
        let fresh = NextCheck(ready: [5, 6], first: [5, 6], age: 30)
        expect(nextHolds(fresh) == nil, "a fresh telling of the first notice is said at once")
        func holdsIt(_ change: (inout NextCheck) -> Void, _ what: String) {
            var c = fresh
            change(&c)
            expect(nextHolds(c) != nil, what)
        }
        holdsIt({ $0.first = [7] }, "another notice first: the model")
        holdsIt({ $0.first = [5] }, "a repeat closed meanwhile: the model")
        holdsIt({ $0.age = NEXT_S + 1 }, "older than two minutes: the model")
        holdsIt({ $0.skip = true }, "SKIP is never said")
        holdsIt({ $0.asking = true }, "the notices' question waits: its own yes")
        holdsIt({ $0.movedOn = true }, "the conversation moved on: the model")
        holdsIt({ $0.yesToQuestion = true }, "a yes after Clodex's question: the model")
        holdsIt({ $0.decision = true }, "a decision waits: the model")
        holdsIt({ $0.sameSession = true }, "another notice of the same session: the model joins them")
        holdsIt({ $0.openQuestion = true }, "its session's open question: the model")
        holdsIt({ $0.handed = true }, "handed on by the watching: the model")
        expect(skips("SKIP") && skips(" skip. ") && !skips("Skip the build, it failed."), "SKIP alone")
        // the retelling round and the notices' own turns go light; other rounds keep the profile's effort
        let tell: [(name: String, args: [String: Any])] = [("notices", ["action": "tell"])]
        expect(Brain.retell(tell), "a round of notices tell alone is followed by the retelling")
        expect(!Brain.retell(tell + [("read_session", [:])]), "not with another call")
        expect(!Brain.retell([("notices", ["action": "count"])]) && !Brain.retell([]), "not after count, nor after no call")
        expect(Brain.light(afterTell: true, kinds: []) && Brain.light(afterTell: false, kinds: [.tellNext])
               && Brain.light(afterTell: false, kinds: [.latest]), "light: the retelling, the next told, the latest task's update")
        expect(!Brain.light(afterTell: false, kinds: []) && !Brain.light(afterTell: false, kinds: [.ask]), "not the owner's turns nor the question")
        // later, hold and away end the turn with what the round said
        for action in ["later", "hold", "away"] {
            expect(Brain.ending([("notices", ["action": action, "say": "They wait."])], text: "", answer: "") == "They wait.", "\(action) ends with its say")
            expect(Brain.ending([("notices", ["action": action])], text: "Fine, later.", answer: "") == "Fine, later.", "\(action) ends with the round's text")
            expect(Brain.ending([("notices", ["action": action])], text: " ", answer: "") == nil, "\(action) with nothing to say: a second round")
        }
        expect(Brain.ending([("notices", ["action": "tell"])], text: "x", answer: "") == nil, "tell never ends the round")
        expect(Brain.ending([("notices", ["action": "later"]), ("read_session", [:])], text: "x", answer: "") == nil, "nor with another call")
        expect(Brain.ending([("offer_choices", [:]), ("show_text", [:])], text: "", answer: "Send it?") == "Send it?", "offer_choices ends as before")
        expect(Brain.ending([("show_text", [:])], text: "x", answer: "") == nil, "show_text alone does not end")
        return failed
    }

    /// The session's waiting notices, its conversation read at the owner's request: told.
    /// since: the earliest line read — only notices that came after it were in what was read (owner 30.11.2026: reading
    /// the end of a session marked its notices from the morning told too, unheard).
    func readIn(_ session: String, since: Int64) {
        guard !session.isEmpty, since < .max else { return }
        let n = Database.shared.query("SELECT COUNT(*) AS n FROM notices WHERE told_at IS NULL AND session = ? AND at >= ?", [session, since]).first?["n"] as? Int64 ?? 0
        guard n > 0 else { return }
        Database.shared.run("UPDATE notices SET told_at = ? WHERE told_at IS NULL AND session = ? AND at >= ?", [Int64(Date().timeIntervalSince1970 * 1000), session, since])
        Log.info("notices", "told by reading their session", ["count": n])
    }

    /// Notices closed in the last hour without being said, and why (02.12.2026: the watching's end was closed unsaid by
    /// a watching started again; asked whether such a notice exists, Clodex saw only the waiting ones and said «no»).
    /// A check that kept the notice open leaves its «no:» or «unclear:» verdict in reason: such a notice was said later.
    static let UNSAID = "told_at IS NOT NULL AND reason IS NOT NULL AND reason != '' AND reason NOT LIKE 'no: %' AND reason NOT LIKE 'unclear: %'"
    func closedUnsaid() -> String {
        let since = Int64(Date().timeIntervalSince1970 * 1000) - 3_600_000
        let rows = Database.shared.query("SELECT id, at, cause, text, reason FROM notices WHERE told_at >= ? AND \(Self.UNSAID) " +
                                         "ORDER BY id DESC LIMIT 5", [since])
        guard !rows.isEmpty else { return "" }
        return "\nClosed unsaid in the last hour (never told to the owner):\n" + rows.compactMap { r -> String? in
            guard let id = r["id"] as? Int64, let at = r["at"] as? Int64, let text = r["text"] as? String else { return nil }
            return "id \(id) · came \(Self.came(at)) · \(r["cause"] as? String ?? ""): \(text.prefix(160)) — closed: \((r["reason"] as? String ?? "").prefix(120))"
        }.joined(separator: "\n")
    }

    /// An important notice (priority 2, the watching's end among them) that waited over URGENT_S while the owner kept
    /// talking is said at the end of Clodex's next answer to him (owner 02.12.2026: the watching's end waited three
    /// minutes through a live talk, held as «not quiet», then a watching started again closed it unsaid — «you did not
    /// tell me anyway»). Ordinary notices still wait for a pause. A hold the owner named (later, no) still holds them.
    static let URGENT_S = 60.0
    func urgent() -> [Notice] {
        guard Date() >= namedUntil else { return [] }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return Array(waiting().filter { $0.priority >= 2 && $0.id > heldUpTo && now - $0.at > Int64(Self.URGENT_S * 1000) }.prefix(2))
    }

    /// The line the owner's turn gets with them.
    static func urgentLine(_ list: [Notice]) -> String {
        "An important notice waited over a minute while you two talked. After your answer, add one short sentence " +
            "telling it (when it came, the project, what it needs from the owner); it is marked told once your answer " +
            "is said, so do not call notices for it:\n" + lines(list)
    }

    /// The answer that carried them was said: told. One closed untold meanwhile stays as it was closed (03.12.2026: «the
    /// watching ended» was closed when the owner started it again during the turn, and the log still named it told).
    func toldInReply(_ ids: [Int64]) {
        let open = ids.filter(isWaiting)
        guard !open.isEmpty else { return }
        markTold(open)
        Log.info("notices", "told at the end of a reply", ["ids": open.map(String.init).joined(separator: ","), "left": waiting().count])
    }

    private func isWaiting(_ id: Int64) -> Bool {
        Database.shared.query("SELECT 1 AS one FROM notices WHERE id = ? AND told_at IS NULL", [id]).first != nil
    }

    /// Of these notices, the ones closed untold (as closedUnsaid tells them): what they were and why.
    static func closedUntold(_ ids: [Int64], in db: Database = Database.shared) -> [(notice: Notice, reason: String)] {
        guard !ids.isEmpty else { return [] }
        let marks = ids.map { _ in "?" }.joined(separator: ",")
        return db.query("SELECT id, at, cause, text, reason FROM notices WHERE id IN (\(marks)) AND \(UNSAID)",
                                     ids).compactMap { row in
            guard let id = row["id"] as? Int64 else { return nil }
            return (Notice(id: id, at: row["at"] as? Int64 ?? 0, cause: row["cause"] as? String ?? "", text: row["text"] as? String ?? ""),
                    row["reason"] as? String ?? "")
        }
    }

    /// The model's tool.
    func tool(_ args: [String: Any]) -> String {
        let w = Self.window(args)
        if args["action"] as? String == "count" {
            let list = waiting().filter { w.holds($0.at) }
            var from = Dictionary(grouping: list, by: { $0.cause }).map { "\($0.value.count) — \($0.key)" }.joined(separator: "; ")
            // 02.12.2026: a notice that only announces an open question was counted apart, and Clodex said «one question
            // and one notice, maybe about one event»
            let asking = list.compactMap { n -> String? in
                n.text.range(of: #"asks \(question id \d+\)"#, options: .regularExpression).map { n.text[$0].filter(\.isNumber) }
            }
            if !asking.isEmpty { from += " (\(asking.count) of them announce open question \(asking.joined(separator: ", ")): one item with it)" }
            let muted = Muted.projects.isEmpty ? "" : Muted.line(notices: waiting(withMuted: true).count - waiting().count,
                                                                 questions: Questions.open(withMuted: true).count - Questions.open().count)
            // owner 01.12.2026: one list for him — the open questions are counted here too
            return (list.isEmpty ? "No notices wait" : "\(list.count) notices wait: \(from)") + w.line + ". " + Questions.countLine(w) + muted + closedUnsaid()
        }
        if let action = args["action"] as? String, action == "mute" || action == "unmute" {
            return Muted.tool(action, project: args["project"] as? String ?? "")
        }
        // owner 30.11.2026: «close the old notices about those two projects» — Clodex could only tell them or put them off
        if args["action"] as? String == "list" {
            let list = waiting(withMuted: true).filter { w.holds($0.at) }
            guard !list.isEmpty else { return "No notices wait" + w.line + "." + closedUnsaid() }
            return list.map { n in
                let project = Self.project(n.session.isEmpty ? n.link : n.session)
                let text = n.text.count > 160 ? String(n.text.prefix(160)) + "…" : n.text
                return "id \(n.id) · came \(Self.came(n.at)) · " + (project.isEmpty ? "" : "project «\(project)»" + (Muted.has(project) ? " (muted)" : "") + " · ") + "\(n.cause): \(text)"
            }.joined(separator: "\n") + closedUnsaid()
        }
        if args["action"] as? String == "drop" {
            let ids = (args["ids"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value }
            let open = Set(waiting(withMuted: true).map(\.id))
            let closing = ids.filter { open.contains($0) }
            guard !closing.isEmpty else { return "None of these ids waits: nothing closed. Call notices list for the ids." }
            // not «by the owner»: the model also closes repeats of news already told (03.12.2026: a dedup was
            // recorded as the owner's)
            markTold(closing, unsaid: "closed without telling")
            Log.info("notices", "dropped", ["count": closing.count, "left": waiting().count])
            return "Closed \(closing.count), not told; \(waiting().count) still wait. Say in a few words how many you closed."
        }
        if ["hold", "later", "away"].contains(args["action"] as? String ?? "") { stopReading(args["action"] as? String ?? "") }
        if args["action"] as? String == "away" {
            awayAt = Date().timeIntervalSince1970
            Log.info("notices", "away", ["waiting": waiting().count])
            return "They wait, nothing is asked or told until the owner speaks to you again. Say good night or goodbye in a few words."
        }
        if args["action"] as? String == "tell" {   // the owner asked: back
            awayAt = 0; namedUntil = .distantPast
            if let o = args["order"] as? String, ["important", "newest", "oldest"].contains(o) { order = o }
        }
        if args["action"] as? String == "hold" {
            heldUpTo = max(heldUpTo, waiting().map(\.id).max() ?? 0)
            Log.info("notices", "held", ["waiting": waiting().count])
            return "They wait, and you will not ask about them again: only a new notice or the owner's own request brings them up. Say so in a few words."
        }
        if args["action"] as? String == "later" {
            // owner 30.11.2026: «ask in an hour, not sooner» — Clodex could only put them off for ten minutes
            let named = (args["minutes"] as? NSNumber)?.intValue
            let minutes = min(1440, max(1, named ?? Int(Self.AGAIN_S / 60)))
            nextAt = Date().addingTimeInterval(Double(minutes) * 60)
            namedUntil = named != nil ? nextAt : .distantPast
            Log.info("notices", "later", ["waiting": waiting().count, "minutes": minutes, "named": named != nil])
            return "They wait; you will ask again in \(minutes) minutes, " + (named != nil ? "not sooner, a new notice too (his own request still can)."
                : "sooner only if a new notice comes.") + " Say so in a few words."
        }
        let all = ordered(w)
        guard !all.isEmpty else { stopReading("none left"); return "No notices wait" + w.line + "." + (w.on ? " \(waiting().count) wait outside the filter." : "") }
        // one at a time (owner 29.11.2026: «in a voice dialog it is unclear when you pour them all out at once»)
        // the one the owner was asked about, while it still waits (29.11.2026: a newer one came meanwhile and was told instead)
        // while its question waits no order passes over it (30.11.2026: on the owner's yes the model passed «newest»,
        // the newest got marked told while the model said the asked one, and the newest went unsaid — twice)
        let asked = asking || order == "important" ? all.filter { askedIds.contains($0.id) } : []
        let list = asked.isEmpty ? Self.first(all) : asked
        markTold(list.map(\.id))
        toldAts = list.map(\.at)
        toldLinks = list.map(\.link)
        Log.info("notices", "told", ["count": list.count, "left": all.count - list.count, "order": order])
        let left = all.count - list.count
        // owner 28.11.2026: the model took the telling it had made ready for already said and answered «the notices are told»
        let ready = prepared.map { "\nThe telling you made ready (use it if it still fits):\n\($0.text)" } ?? ""
        prepared = nil
        // owner 02.12.2026: «nothing is needed from you» was said of an executor's report while its question 144 waited
        let sessions = Set(list.map { $0.session.isEmpty ? $0.link : $0.session }.filter { !$0.isEmpty })
        // only those checked after their session last changed (03.12.2026: the owner had answered question 18 in its
        // session minutes before, and the report's telling offered it again): the others are checked now, not said
        var unchecked = Set<String>()
        let waits = sessions.flatMap { s in
            Database.shared.query("SELECT id, text, reviewed, session FROM questions WHERE session = ? AND state = 'open' ORDER BY at", [s])
        }.compactMap { q -> String? in
            guard let id = q["id"] as? Int64, let text = q["text"] as? String else { return nil }
            let reviewed = q["reviewed"] as? Int64 ?? 0, session = q["session"] as? String ?? ""
            guard let found = Executors.find(session), !QuestionReview.changed(found, since: reviewed) else {
                unchecked.insert(session); return nil
            }
            // once in MENTION_S (02.12.2026: the GitHub question was put twice in 38 seconds, with two reports)
            if let at = mentioned[id], Date().timeIntervalSince(at) < Self.MENTION_S { return nil }
            mentioned[id] = Date()
            return "- question \(id): \(text.prefix(200))"
        }
        if !unchecked.isEmpty {
            Log.info("notices", "open questions of the told session not said: changed since checked", ["sessions": unchecked.count])
            Task { await QuestionReview.soon(unchecked) }
        }
        // a finding the watching handed on itself: told with where it is, never offered for sending (03.12.2026)
        let handed = list.compactMap { Watch.handed(about: $0.text) }
        let sent = handed.isEmpty ? "" : "\nAlready handed on, so offer no sending of it: " + handed.joined(separator: "; ") + "."
        // a decision waiting keeps its buttons: nothing else is asked over it, its question is put again after this
        let decision = decisionWaiting().map { "\nThe owner's answer to «\($0.question)» is still awaited, with its buttons: ask nothing " +
            "now and call no offer_choices; that question is put to him again right after your answer." } ?? ""
        let pending = sent + decision + (waits.isEmpty ? "" : "\nThe same session still waits for the owner's answer to its open question(s) — " +
            "so never say nothing is needed from him; say this one waits and " + (decision.isEmpty ? "offer it next (open_questions)" : "that it comes later") +
            ":\n" + waits.joined(separator: "\n"))
        // what it needs from the owner, always: owner 30.11.2026, «it is unclear whether anything is needed from me»
        // a repeat is passed over unsaid: 02.12.2026, «the message on the voice's languages I have told already; no new notices» was
        // said unasked, and the owner: «that message was utterly pointless»
        return "Nothing of it has been said to the owner yet: your answer itself must tell it now, briefly (never only " +
            "that it is told), naming when it came and the project, as its line says, and ending with what it needs from the owner: " +
            "a decision, a check (what to try) or nothing («nothing is needed from you»), so it is never unclear whether " +
            "anything is needed from him:\n" + Self.lines(list) + pending + ready + (left > 0 ? "\n\(left) more wait: you will be asked about the next later; say how many only when the owner asks. " +
            "If this one's news was already said or is done, never say that it was: call notices tell again in this turn; " +
            "never promise to go on to the next without telling it." : "\nIf its news was already said or is done, never say that " +
            "it was: in a turn the owner did not start, answer nothing (an empty answer is silence); to his own request, say only " +
            "that there is no other news.")
    }

    /// The waiting notices in the time filter and the order in force, as tell takes them.
    private func ordered(_ w: Window) -> [Notice] {
        let shown = waiting().filter { w.holds($0.at) }
        return order == "newest" ? shown.sorted { $0.id > $1.id } : order == "oldest" ? shown.sorted { $0.id < $1.id } : shown
    }

    /// The notice told next: the most important, with its repeats (the same text).
    static func first(_ list: [Notice]) -> [Notice] {
        guard let top = list.first else { return [] }
        return list.filter { $0.text == top.text }
    }

    /// Each line names its project (owner 30.11.2026: «it is bad that you do not say which project this notice is
    /// about»): a session's title or a «finished» line did not say it, and the telling dropped it.
    static func lines(_ list: [Notice]) -> String {
        list.map { n in
            let project = Self.project(n.session.isEmpty ? n.link : n.session)
            return "- came \(Self.came(n.at)), " + (project.isEmpty ? "" : "project «\(project)», ") + "\(n.cause): \(n.text)"
        }.joined(separator: "\n")
    }

    /// The project a session works on: its folder's name (owner 01.12.2026: no executors' list any more); empty for
    /// none (no session, the home folder).
    /// None for a scheduled task's session either (03.12.2026: a daily check of all projects' logs runs in one
    /// project's folder, and its news of the other projects was told as that project's): its title names it.
    static func project(_ id: String) -> String {
        guard !id.isEmpty else { return "" }
        if let known = projects[id] { return known }
        var name = ""
        let scheduled = (ClaudeDesktop.record(id)?["scheduledTaskId"] as? String)?.isEmpty == false
        if !scheduled, let s = Executors.find(id), !s.cwd.isEmpty, ExecutorMap.expand(s.cwd) != NSHomeDirectory() {
            name = (ExecutorMap.root(s.cwd) as NSString).lastPathComponent
        }
        projects[id] = name
        return name
    }
    /// Projects found, by session id: a session's executor and folder do not change while Clodex runs.
    private static var projects: [String: String] = [:]

    /// When the notices being told came, shown in the bubble while their telling is spoken (owner 29.11.2026: «show the
    /// time the notice was received»): set by tell and the quick yes, taken by the next answer, dropped at a turn's start.
    private var toldAts: [Int64] = []
    /// What is told: a notice («bell») or an open question («questionmark»), its icon at the bubble's left (owner
    /// 29.11.2026).
    private var toldIcon = "bell.fill"
    /// The told notices' links (Notice.link), one for each of toldAts.
    private var toldLinks: [String] = []
    func dropTold() { toldAts = []; toldLinks = [] }
    /// The session the answer telling them is about (the dialog's button, owner 29.11.2026): nil — nothing told; empty
    /// — they came from no session or from several.
    var toldSession: String? { toldAts.isEmpty ? nil : Set(toldLinks).count == 1 ? toldLinks[0] : "" }
    /// A telling not said because the owner began speaking: kept again as a notice of the same task, so it is told at
    /// the next quiet moment (as the latest task's update when it was one).
    /// link — the session the telling was about (its line's button), empty for none.
    func keepUnsaid(_ text: String, why: String = "the owner began speaking", link: String = "") {
        dropTold()
        Database.shared.run("INSERT INTO notices (at, cause, text, session, priority, link) VALUES (?, ?, ?, ?, ?, ?)",
                            [Int64(Date().timeIntervalSince1970 * 1000), "Not said: " + why, text,
                             latest?.session ?? "", Int64(1), link])
        Log.info("notices", "telling kept: not said", ["chars": text.count, "why": why])
    }

    /// An open question being put (open_questions next): its time shows the same way.
    func showReceived(_ at: Int64, session: String = "") { toldAts = [at]; toldLinks = [session]; toldIcon = "questionmark.circle.fill" }
    /// The bubble's line for the told notices, nil when the answer tells none.
    func takeTold() -> (text: String, icon: String)? {
        defer { toldAts = []; toldLinks = []; toldIcon = "bell.fill" }
        return Self.received(toldAts).map { ($0, toldIcon) }
    }

    /// «04:51» today, «yesterday 22:15», «27 Nov 14:02» before (no year: little room; owner 29.11.2026: the time alone,
    /// no «Received»); several — a range within one day, else the earliest and «…».
    static func received(_ ats: [Int64], now: Date = Date()) -> String? {
        guard let first = ats.min(), let last = ats.max() else { return nil }
        let calendar = Calendar.current
        func day(_ d: Date) -> String {
            if calendar.isDate(d, inSameDayAs: now) { return "" }
            if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "yesterday " }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "d MMM "
            return f.string(from: d)
        }
        let a = Date(timeIntervalSince1970: Double(first) / 1000), b = Date(timeIntervalSince1970: Double(last) / 1000)
        let from = day(a) + Times.local(first, "HH:mm"), to = Times.local(last, "HH:mm")
        if Times.local(first, "yyyy-MM-dd HH:mm") == Times.local(last, "yyyy-MM-dd HH:mm") { return from }
        if calendar.isDate(a, inSameDayAs: b) { return "\(from)–\(to)" }
        return "\(from)…"
    }

    /// When a notice came, as it is said (owner 30.11.2026: «today — the exact time; older — how long ago, yesterday
    /// morning, a week ago»; up to five minutes old — «just now»; under an hour — «20 minutes ago», the bubble keeping the
    /// exact time, owner 30.11.2026): «just now», «20 minutes ago», «today at 14:20», «yesterday morning», «3 days ago, on
    /// Friday afternoon», «a week ago», «3 weeks ago», «2 months ago».
    static func came(_ at: Int64, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let d = Date(timeIntervalSince1970: Double(at) / 1000)
        let ago = now.timeIntervalSince(d)
        if ago <= 5 * 60 { return "just now" }
        if ago < 3600 { return "\(Int(ago / 60)) minutes ago" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "today at " + Times.local(at, "HH:mm") }
        let hour = calendar.component(.hour, from: d)
        let part = hour < 5 || hour >= 23 ? "at night" : hour < 12 ? "morning" : hour < 17 ? "afternoon" : "evening"
        if days == 1 { return "yesterday " + part }
        if days < 7 {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "EEEE"
            return "\(days) days ago, on \(f.string(from: d)) " + part
        }
        if days < 14 { return "a week ago" }
        if days < 30 { return "\(days / 7) weeks ago" }
        if days < 60 { return "a month ago" }
        return "\(days / 30) months ago"
    }

    /// Checks (--received-test) of the bubble's line, on fixed clocks around midnight, and of when a notice came.
    static func selfTest() -> [String] {
        var failed: [String] = []
        let urgentText = urgentLine([Notice(id: 1, at: 0, cause: "watching ended", text: "Another hour?", priority: 2)])
        if !urgentText.contains("After your answer") || !urgentText.contains("watching ended: Another hour?") {
            failed.append("urgent line: \(urgentText)")
        }
        // a session's message answered with nothing is kept as it came (Brain.messages)
        let kept = Brain.messages([["role": "developer", "content": Brain.MESSAGE_HEAD + "«Watch» (session id t1):\nA fault found.\nIts cause."],
                                   ["role": "developer", "content": "Watching Clodex started."], ["role": "user", "content": Brain.MESSAGE_HEAD + "«x»:\ny"]])
        if kept.count != 1 || kept.first?.cause != Brain.MESSAGE_HEAD + "«Watch» (session id t1)" || kept.first?.text != "A fault found.\nIts cause." {
            failed.append("a session's message kept as it came: \(kept)")
        }
        let calendar = Calendar.current
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        }
        func ms(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970 * 1000) }
        let cases: [([Date], Date, String?)] = [
            ([], at(2026, 11, 29, 12, 0), nil),
            ([at(2026, 11, 29, 4, 51)], at(2026, 11, 29, 12, 0), "04:51"),
            ([at(2026, 11, 28, 22, 15)], at(2026, 11, 29, 12, 0), "yesterday 22:15"),
            ([at(2026, 11, 27, 14, 2)], at(2026, 11, 29, 12, 0), "27 Nov 14:02"),
            // around midnight: a minute before it is yesterday a minute after, the same day a minute before
            ([at(2026, 11, 28, 23, 59)], at(2026, 11, 29, 0, 1), "yesterday 23:59"),
            ([at(2026, 11, 29, 0, 0)], at(2026, 11, 29, 0, 1), "00:00"),
            ([at(2026, 11, 28, 23, 59)], at(2026, 11, 28, 23, 59), "23:59"),
            ([at(2026, 11, 27, 23, 59)], at(2026, 11, 29, 0, 0), "27 Nov 23:59"),
            // across a year: still no year
            ([at(2025, 12, 31, 9, 5)], at(2026, 1, 2, 10, 0), "31 Dec 09:05"),
            ([at(2025, 12, 31, 23, 30)], at(2026, 1, 1, 0, 10), "yesterday 23:30"),
            // several: a range within one day, else the earliest and later
            ([at(2026, 11, 29, 5, 10), at(2026, 11, 29, 4, 51)], at(2026, 11, 29, 12, 0), "04:51–05:10"),
            ([at(2026, 11, 28, 21, 0), at(2026, 11, 28, 22, 15)], at(2026, 11, 29, 12, 0), "yesterday 21:00–22:15"),
            ([at(2026, 11, 28, 23, 50), at(2026, 11, 29, 0, 20)], at(2026, 11, 29, 12, 0), "yesterday 23:50…"),
            ([at(2026, 11, 29, 4, 51), at(2026, 11, 29, 4, 51)], at(2026, 11, 29, 12, 0), "04:51"),
        ]
        for (dates, now, want) in cases {
            let got = received(dates.map(ms), now: now)
            if got != want { failed.append("\(dates.map { Times.local(ms($0)) }) at \(Times.local(ms(now))): «\(got ?? "nil")», wanted «\(want ?? "nil")»") }
        }
        let now = at(2026, 11, 30, 17, 40)   // a Monday
        let said: [(Date, String)] = [
            (at(2026, 11, 30, 17, 38), "just now"), (at(2026, 11, 30, 17, 35), "just now"), (at(2026, 11, 30, 17, 34), "6 minutes ago"),
            (at(2026, 11, 30, 17, 20), "20 minutes ago"), (at(2026, 11, 30, 16, 41), "59 minutes ago"),
            (at(2026, 11, 30, 16, 40), "today at 16:40"), (at(2026, 11, 30, 14, 20), "today at 14:20"), (at(2026, 11, 30, 0, 5), "today at 00:05"),
            (at(2026, 11, 29, 9, 0), "yesterday morning"), (at(2026, 11, 29, 13, 0), "yesterday afternoon"),
            (at(2026, 11, 29, 20, 0), "yesterday evening"), (at(2026, 11, 29, 23, 30), "yesterday at night"),
            (at(2026, 11, 27, 15, 0), "3 days ago, on Friday afternoon"), (at(2026, 11, 23, 9, 0), "a week ago"),
            (at(2026, 11, 9, 9, 0), "3 weeks ago"), (at(2026, 10, 25, 9, 0), "a month ago"), (at(2026, 8, 30, 9, 0), "3 months ago"),
        ]
        for (d, want) in said where came(ms(d), now: now) != want {
            failed.append("came \(Times.local(ms(d))): «\(came(ms(d), now: now))», wanted «\(want)»")
        }
        return failed
    }

    private func screenLocked() {
        locked = true
        Log.info("notices", "screen locked", ["asking": asking])
        // the owner left: the question's conversation ends, the notices wait for the return
        if asking { endQuestion("screen locked") }
    }

    private func tick() {
        if asking { watchAnswer(); return }
        guard !locked, Date() >= nextAt else { return }
        // the owner said goodbye (30.11.2026: «bye, I'm going to sleep», and four notices came within ten minutes):
        // nothing until the owner's next request
        if awayAt > 0 {
            guard Conversation.shared.requestAt.timeIntervalSince1970 > awayAt else { return held("the owner said goodbye") }
            awayAt = 0
        }
        let list = waiting()
        guard list.contains(where: { $0.id > heldUpTo }) else { held(""); stopReading("none left"); return }
        if Brain.shared.isBusy { return held("thinking") }
        let talk = Conversation.shared
        let latest = Self.first(list).contains(where: isLatest)
        // only while the dialog is on (owner 28.11.2026): else they wait and are offered once it is turned on
        guard talk.active else { return held("dialog off") }
        guard talk.state == .listening, talk.partial.isEmpty, !Dictation.shared.recording else { return held("busy: \(talk.state)") }
        // notices come before the open questions being talked over (owner 28.11.2026), but between the turns: a few
        // seconds after Clodex spoke and after the owner's last request, not over the owner's answer being thought of
        // (owner 28.11.2026: one came 2 s after the owner began saying an answer)
        // and not right after the owner turned the dialog on: he did it to say something (29.11.2026: asked at the
        // very start, the model's question came over his first words)
        guard latest || Date().timeIntervalSince(talk.startedAt) > Self.START_S else { return held("dialog just on") }
        guard Date().timeIntervalSince(talk.spokeAt) > Self.GAP_S, Date().timeIntervalSince(talk.requestAt) > Self.GAP_S,
              Date().timeIntervalSince(talk.heardAt) > Self.GAP_S else { return held("not quiet") }
        // nor while the owner is saying a request (a draft not sent yet; owner 28.11.2026: it came between two parts),
        // nor while a sound says he began one, nor while Clodex's last words — a question, an offer to tell — wait for
        // his answer: nothing new until he answers (owner 28.11.2026); the notices wait in the database meanwhile —
        // except an update on his latest task, which he waits for (owner 29.11.2026)
        // a draft holds them while it is being said, not after: words left in it (said to someone else, 29.11.2026)
        // held the notices for minutes in a silent room
        // a long draft is a request being written: the owner reads and fixes it in silence (30.11.2026: a notice came
        // 20 s after a corrected 1 000-character task, while he was reading it), so it holds them for minutes
        let draft = talk.pending.trimmingCharacters(in: .whitespacesAndNewlines)
        if talk.active, !draft.isEmpty,
           Date().timeIntervalSince(talk.heardAt) < (draft.count >= Self.LONG_DRAFT_CHARS ? Self.LONG_DRAFT_S : Self.DRAFT_S) {
            return held("draft being said")
        }
        guard !talk.ownerSpeaking else { return held("owner speaking") }
        // (29.11.2026: a dialog started again cleared reply, and a notice came over Clodex's unanswered question)
        if !latest, talk.lastSaid.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?"), talk.requestAt < talk.spokeAt {
            return held("Clodex's question waits for an answer")
        }
        held("")
        if latest {
            askedIds = Self.first(list).map(\.id)
            prepared = nil   // the previous question's prepared telling belongs to another notice
            nextAt = Date().addingTimeInterval(Self.READ_GAP_S)
            Brain.shared.tellLatest()
            return
        }
        // nor over a discussion not finished: the model judges it, not a timer (owner 30.11.2026: a notice came 25 s
        // into a quiet pause of a serious talk, two more while a decision waited) — except one the owner has to act on
        let urgent = Self.first(list).contains(where: { $0.priority >= 2 })
        if !reading, decisionWaiting(urgent: urgent) != nil { return held("a decision's buttons wait for the owner's answer") }
        if !reading, let why = topicHolds(urgent: urgent) { return held(why) }
        if reading {
            // a pause after the last one for the owner to react, then the next — no question first
            guard Date().timeIntervalSince(talk.spokeAt) > Self.READ_GAP_S else { return }
            nextAt = Date().addingTimeInterval(Self.READ_GAP_S)
            Brain.shared.tellNext()
            return
        }
        asking = true
        quietSince = nil
        lastDraft = talk.pending
        prepared = nil
        let one = Self.first(list)
        askedIds = one.map(\.id)
        askedAt = Date()
        Log.info("notices", "asking", ["count": list.count, "conversation_on": talk.active])
        let handed = one.compactMap { Watch.handed(about: $0.text) }
        let sent = handed.isEmpty ? "" : "\nAlready handed on, so the telling offers no sending of it: " + handed.joined(separator: "; ") + "."
        // a cut-off no asked about: 03.12.2026, a cut-off «no» held all 23
        Brain.shared.ask(["role": "developer", "content": """
            \(Self.ASK_HEAD); the next one:
            \(Self.lines(one))\(sent)
            When the telling would say no more than that sentence would (an event alone, as «the watching ended»), do not \
            ask: tell it now (notices tell) — asked, a yes only hears the same again. \
            Else ask the owner in one short sentence whether to tell it now, naming when it came (as its line says: just now, minutes ago, or today with its time), its project (when its line has one), \
            from whom and about what; \
            not how many more wait (\(list.count - one.count)) unless the owner asks. Then a line \(Self.TELL_MARK) \
            and the telling you would give on a yes (not spoken now), ending with what it needs from the owner: a decision, \
            a check (what to try) or nothing. Then: yes — notices tell; later — notices later; \
            a clear no — notices hold; a no cut off or unclear («no, not…», a word broken off, words you cannot make \
            out) is no answer: ask in a few words what he meant and call nothing. A question in it is answered with open_questions (its id). If the owner has already \
            decided what it asks (an open question, or its session's report of the same thing) and it tells nothing \
            else, ask nothing: record his decision with open_questions answer (its id, his words) and say nothing more. \
            When it holds other news too (a finding, a report of something else), record the decision the same way and \
            ask about that other news alone: a decided part never closes the rest. If you were going through \
            open questions, go back to the one you were on.
            """], session: Set(one.map(\.link)).count == 1 ? one[0].link : "", kind: .ask)
        // the answer is heard: the conversation listens, and ends when quiet again if it was started for this

    }

    /// Whether the conversation's topic is still open, judged by the quick model on the dialog's last lines; judged
    /// again when a new line comes (the owner closed it, changed the subject, or Clodex answered). nil — it is
    /// finished, the notices may be offered; a failed model call counts as finished (as before this check).
    static let TOPIC_LINES = 12
    static let TOPIC_SOURCE = "notices-topic"
    static let TOPIC_SCHEMA: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["open", "pending", "reason"], "properties": [
        "open": ["type": "boolean"], "pending": ["type": "boolean"], "reason": ["type": "string"]]]
    /// An open topic with nothing pending from the owner (an explanation he may or may not comment on) holds the notices
    /// only this long after the conversation's last words (03.12.2026: an explanation that asked nothing was judged open
    /// and held 13 notices for five minutes, until the owner pressed the counter): a short quiet, then they go on. A
    /// pending answer or decision holds them until he speaks.
    static let TOPIC_QUIET_S = 60.0
    /// A question with answers to click waiting for the owner holds the notices this long at most: a notice told over
    /// it takes the last line, its own buttons took the decision's (03.12.2026: a report and its open question came
    /// over a shown draft's «Send it?», twice in 38 s, and its buttons were gone).
    static let DECISION_S = 600.0
    /// The dialog line of the notices' own last question: its answers are no decision of another task.
    var askLine: Int64 = 0

    /// The decision that holds the notices and keeps its buttons: one not of the notices' own question, offered less
    /// than DECISION_S ago, the conversation not ended by the owner since; nil — none (or an urgent notice).
    func decisionWaiting(urgent: Bool = false) -> (line: Int64, question: String, at: Date)? {
        let talk = Conversation.shared
        guard let d = talk.waitingDecision else { return nil }
        return Self.decisionWaits(age: Date().timeIntervalSince(d.at), own: d.line == askLine,
                                  endedSince: talk.endedByClick > d.at, urgent: urgent) ? d : nil
    }

    /// Pure: --joint-list-test runs it on set times.
    static func decisionWaits(age: TimeInterval, own: Bool, endedSince: Bool, urgent: Bool) -> Bool {
        !urgent && !own && !endedSince && age < DECISION_S
    }
    // The owner comments on each told notice or put question before the next: owner 30.11.2026, «don't go on to the
    // next notice by yourself while I have not commented on the previous one; the same for open questions». One that
    // needs nothing from him holds nothing: owner 02.12.2026, a told site's publication held the review's report six
    // minutes; «yes, offer the next». A gathering's count is such a one: 02.12.2026, «two new open questions wait for
    // your decision» was judged open and held the next question and a session's report unsaid; the owner: «it is
    // silent, though it could speak».
    static let TOPIC_PROMPT = """
        You see the end of a voice conversation between the owner and Clodex, his voice secretary (newest last, each \
        line with its time). Clodex holds notices that are not urgent (other sessions' messages, results) and wants to \
        ask whether to tell them; that would interrupt a discussion still going on. Say whether the current topic is \
        still open: the owner is discussing something and may go on after a pause; a decision, an answer or a \
        confirmation is pending from him; Clodex asked or proposed something he has not answered; his last request is \
        not done yet. It is finished when the topic was closed (thanks, fine, enough, done), the owner's request was \
        answered with nothing left pending, or he moved away from it. Clodex's own words that it goes on to the next \
        notice, or the owner's «next», keep nothing open: telling that notice is what this check lets through. A notice \
        Clodex told that asks him to decide or check something, or an open question it put, with no line of the \
        owner's after it keeps the topic open: he comments on each before the next («next», «go on», «what else» are \
        such a word). An event line (what Clodex did or what happened: a session started, watching started, a task \
        sent) showing that the step Clodex asked of him or proposed has happened closes it: nothing is pending any \
        more. A notice told that needs nothing from him (it ends so: nothing is \
        needed from him) keeps nothing open: the next is offered. A report that open questions were found or wait (a \
        gathering's count, «they wait for your decision») asks nothing itself and keeps nothing open: the questions \
        are put next, one by one, each held until he answers. When unsure, it is open. \
        Pending is narrower: true only when Clodex's last words asked the owner something or proposed something he \
        has not answered, or a decision of his is awaited; an explanation, an answer or a report that asks nothing is \
        not pending, even when he might comment on it. When unsure, it is not pending. \
        JSON: open — true or false; pending — true or false; reason — a few words why.
        """
    private var topic: (lastId: Int64, open: Bool, pending: Bool, reason: String)?
    private var topicChecking = false

    /// The dialog's last lines for the judge, newest last: the last line's id and the text. The tool lines (events:
    /// watching started, a task sent) too: 03.12.2026, «press Send in the new chat» stayed open after the watching had
    /// started, the judge never saw that line and its verdict held the notices until the owner spoke.
    static func topicLines(now: Date = Date()) -> (lastId: Int64, text: String)? {
        let rows = Database.shared.query("SELECT id, at, kind, text FROM dialog WHERE kind IN ('user', 'assistant', 'tool') ORDER BY id DESC LIMIT ?",
                                         [Int64(TOPIC_LINES)])
        guard let lastId = rows.first?["id"] as? Int64 else { return nil }
        let text = rows.reversed().map { r -> String in
            let at = r["at"] as? Int64 ?? 0
            let ago = Int(now.timeIntervalSince1970 - Double(at) / 1000)
            let who = ["user": "owner", "tool": "event"][r["kind"] as? String ?? ""] ?? "clodex"
            return "[\(Times.local(at, "HH:mm:ss")), \(ago / 60) min \(ago % 60) s ago] \(who): \(r["text"] as? String ?? "")"
        }.joined(separator: "\n") + "\nNow: \(Times.local(Int64(now.timeIntervalSince1970 * 1000), "HH:mm:ss"))"
        return (lastId, text)
    }

    /// The quick model's verdict on those lines: open and why; a failure — finished.
    static func judgeTopic(_ text: String) async -> (open: Bool, pending: Bool, reason: String) {
        do {
            let json = try await QuestionReview.ask(text, system: TOPIC_PROMPT, schema: TOPIC_SCHEMA, name: "topic", source: TOPIC_SOURCE)
            let open = json["open"] as? Bool ?? false
            return (open, open && json["pending"] as? Bool == true, json["reason"] as? String ?? "")
        } catch {
            Log.warn("notices", "topic check failed", ["error": "\(error)".prefix(200).description])
            return (false, false, "the check failed")
        }
    }

    private func topicHolds(urgent: Bool) -> String? {
        guard !urgent, let (lastId, text) = Self.topicLines() else { return nil }
        if let t = topic, t.lastId == lastId {
            let talk = Conversation.shared, last = max(talk.spokeAt, talk.requestAt, talk.heardAt)
            guard Self.topicWaits(open: t.open, pending: t.pending, quiet: Date().timeIntervalSince(last), urgent: urgent) else { return nil }
            return "the discussion goes on: " + t.reason + (t.pending ? "" : " (nothing pending: a short quiet)")
        }
        if topicChecking { return "judging whether the discussion is finished" }
        topicChecking = true
        Task.detached(priority: .userInitiated) {
            let verdict = await Self.judgeTopic(text)
            DispatchQueue.main.async {
                self.topic = (lastId, verdict.open, verdict.pending, verdict.reason)
                self.topicChecking = false
                Log.info("notices", "topic judged", ["open": verdict.open, "pending": verdict.pending, "reason": verdict.reason.prefix(120).description, "line": lastId])
            }
        }
        return "judging whether the discussion is finished"
    }

    /// Whether a judged discussion still holds the notices back: one the owner has to act on (priority 2) never waits,
    /// a finished discussion holds nothing, one waiting on the owner's answer (pending) holds until it changes, an open
    /// one with nothing pending holds for TOPIC_QUIET_S of quiet (owner 03.12.2026). quiet: seconds since the last
    /// speech, request or heard line. Pure: --joint-list-test runs it on set times.
    static func topicWaits(open: Bool, pending: Bool, quiet: TimeInterval, urgent: Bool) -> Bool {
        if urgent || !open { return false }
        return pending || quiet <= TOPIC_QUIET_S
    }

    /// The question's conversation: quiet for ANSWER_S (Clodex neither thinks nor speaks, nothing said or added to the
    /// draft) — the question ends.
    private func watchAnswer() {
        let talk = Conversation.shared
        if !talk.active { startedConversation = false }
        // in a conversation that was on already the question waits for the owner's next request, however long he
        // thinks (owner 28.11.2026: his yes came two minutes later, the telling made ready was gone)
        if talk.active && !startedConversation {
            if talk.requestAt > askedAt && !Brain.shared.isBusy { endQuestion("answered") }
            return
        }
        let busy = Brain.shared.isBusy || talk.state != .listening || !talk.partial.isEmpty || talk.pending != lastDraft
        lastDraft = talk.pending
        if busy { quietSince = nil; return }
        let since = quietSince ?? Date()
        quietSince = since
        if Date().timeIntervalSince(since) >= Self.ANSWER_S { endQuestion("quiet") }
    }

    private func endQuestion(_ reason: String) {
        asking = false
        quietSince = nil
        let left = waiting().count
        if left > 0 { nextAt = max(nextAt, Date().addingTimeInterval(Self.AGAIN_S)) }
        if startedConversation && Conversation.shared.active { Conversation.shared.stop("notices: " + reason) }
        startedConversation = false
        Log.info("notices", "question ended", ["reason": reason, "waiting": left])
    }
}
