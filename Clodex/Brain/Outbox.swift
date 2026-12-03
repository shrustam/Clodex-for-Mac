import Foundation

/// Tasks for a Claude chat that cannot take a message now (owner 28.11.2026: «the executor's chat is not open»):
/// kept in the database (table outbox) and sent once the chat is open, instead of being lost. Clodex opens the chat
/// itself with Claude Desktop's link claude://code/continue?session=<id> (owner 28.11.2026: «yes, I allow opening»;
/// Claude Desktop's window switches to that chat) only in the owner's own turn — the task or answer he just gave —
/// then sends a few seconds later; tried again every 2 minutes, never opening a chat from there. A
/// Codex thread always takes one (its task runs as «codex exec resume»).
enum Outbox {
    /// The UserDefaults keys this keeps.
    enum Key {
        static let failuresTold = "delivery_failures_told"
    }

    private static var opened: [String: Date] = [:]
    /// Each chat is opened once for each task or answer the owner gives it: a chat that does not take it then is left to
    /// the owner (owner 28.11.2026: with Claude Desktop signed out Clodex opened one chat every 2 minutes, 128 times a day;
    /// owner 29.11.2026: twice in 6 hours still kept switching his Claude Desktop to the daily checks' chats).
    static let OPENS = 1, OPENS_S = 7 * 86400.0
    /// A chat just opened is given this long to take its message (tries at 4 s and 10 s, the last at TRIES.last) before
    /// a failure is told (01.12.2026: «not delivered» came 2 s after the open, before its own tries).
    static let GRACE_S = 15.0, TRIES = [4.0, 10.0, 16.0]
    static let ATTEMPTS = "chat_open_attempts"
    /// Claude Desktop is not running: the owner's own request starts it (launch), the background waits.
    static let NOT_RUNNING = "Claude Desktop is not running: start it, and the task goes by itself"
    /// It runs, its chat was opened and no chat's agent started: signed out, most likely (28.11.2026: signed out, an
    /// open only brought its window up).
    static let NO_AGENTS = "Claude Desktop runs, but none of its sessions started when Clodex opened this one: it may not be signed in; sign in there, and the task goes by itself"
    static let NOT_STARTED = "Claude Desktop did not start within a minute: start it yourself, and the task goes by itself"
    /// Sessions whose Claude Desktop is being started for them: deliver tells nothing about them meanwhile.
    private static var launching: Set<String> = []
    static func isLaunching(_ id: String) -> Bool { launching.contains(id) }
    /// Why a kept message waits when its chat is closed and nothing else stops it.
    static let CLOSED = "its session is not open in Claude Desktop: open it there and it goes by itself"

    private static var timer: Timer?

    /// The answers and tasks kept for chats that could not take them, again every 2 minutes and soon after a launch
    /// (started by QuestionScan until 03.12.2026, when its gathering became the session watching's).
    static func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { _ in deliverKept() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { deliverKept() }
    }
    private static func deliverKept() { Questions.deliverKept(); releaseStale(); deliver() }

    /// The opens of a chat in the last OPENS_S.
    static func attempts(_ id: String) -> [Double] {
        let all = UserDefaults.standard.dictionary(forKey: ATTEMPTS) as? [String: [Double]] ?? [:]
        return (all[id] ?? []).filter { Date().timeIntervalSince1970 - $0 < OPENS_S }
    }
    /// A message reached the chat, or the owner gave it a new one: its opens count again from nothing.
    static func reached(_ id: String) {
        var all = UserDefaults.standard.dictionary(forKey: ATTEMPTS) as? [String: [Double]] ?? [:]
        if all.removeValue(forKey: id) != nil { UserDefaults.standard.set(all, forKey: ATTEMPTS) }
    }

    /// The chat was opened less than GRACE_S ago: still starting, its failure is not told yet.
    static func justOpened(_ id: String) -> Bool { Date().timeIntervalSince(opened[id] ?? .distantPast) < GRACE_S }

    /// A task for s waits here: a Claude chat not open in Claude Desktop. A Codex thread never waits: its job runs the
    /// task whether or not the Codex app shows the thread.
    static func waits(_ s: AgentSession) -> Bool { s.kind == .claude && !s.open }

    /// Why Clodex does not open the chat now, or nil when it may.
    static func cannotOpen(_ id: String) -> String? {
        // Claude Desktop not running or signed out: none of its chats has an agent running — opening would only
        // bring its window up (28.11.2026)
        if let why = SessionState.Blocked.of(claude: id)?.why { return why }
        let live = ClaudeDesktop.live()
        if live.isEmpty && !ClaudeDesktop.running { return NOT_RUNNING }
        // running with no chat's agent (just started, or signed out): the chat is opened once, which starts its agent
        // when signed in (03.12.2026: Clodex now starts Claude Desktop itself, and none runs then)
        if attempts(id).count >= OPENS {
            if live.isEmpty { return NO_AGENTS }
            return atCap(id) ?? "Clodex opened that session and it did not take the message; open it in Claude Desktop yourself"
        }
        return nil
    }

    /// Claude Desktop keeps only a few chats' agents running (6 on 02.12.2026); at that cap, opening a chat shows it but
    /// starts no agent until the owner writes in it (01.12.2026: «at cap=6; would evict … for warm spawn / at cap;
    /// yielding warm spawn», and two tasks for a chat Clodex had opened went nowhere).
    /// Why, when Claude Desktop's own log says it did not start this chat after its last open for being at its cap: in
    /// plain words and with numbers, idle chats named (01.12.2026: the owner heard «as many chats as it allows», said
    /// «only two are running» — he counts the working ones, the cap counts the loaded ones — and the model took the
    /// true cause back).
    /// then: what follows «Write anything in this chat, or archive an idle one,» — the task goes by itself, or what the
    /// owner does after (03.12.2026: the watching chat was not started at the cap, and Clodex said «may not be signed in»).
    static func atCap(_ id: String, then: String = "and the task goes by itself") -> String? {
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Claude/main.log")
        guard let h = try? FileHandle(forReadingFrom: log) else { return nil }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > 262_144 ? end - 262_144 : 0)
        guard let data = try? h.readToEnd(), let text = String(data: data, encoding: .utf8),
              let cap = capAfterOpen(text, id) else { return nil }
        return capWhy(cap: cap, loaded: ClaudeDesktop.live().map { ($0["name"] as? String ?? "untitled", $0["status"] as? String ?? "idle") }, then: then)
    }

    static func capWhy(cap: Int, loaded: [(name: String, status: String)], then: String = "and the task goes by itself") -> String {
        let busy = loaded.filter { $0.status != "idle" }.count
        let list = loaded.map { "«\($0.name)» \($0.status == "idle" ? "idle" : "working")" }.joined(separator: ", ")
        let limit = cap > 0 ? "at most \(cap) chats loaded" : "only a few chats loaded"
        return "Claude Desktop keeps \(limit), idle ones included, and opening this one did not start it (its log says so)."
            + (loaded.isEmpty ? "" : " Now \(loaded.count) are loaded, \(busy) of them working: \(list).")
            + " Write anything in this chat, or archive an idle one, " + then
    }

    /// In a stretch of Claude Desktop's log: the last «Warming session <id>» followed, before the next warming of any
    /// chat, by the governor's «at cap; yielding warm spawn» — the cap from its «at cap=N» (0 when not given); else nil.
    static func capAfterOpen(_ text: String, _ id: String) -> Int? {
        let lines = text.split(separator: "\n")
        guard let i = lines.lastIndex(where: { $0.contains("Warming session " + id) }) else { return nil }
        var cap = 0
        for line in lines[(i + 1)...].prefix(12) {
            if line.contains("Warming session ") { return nil }
            if let r = line.range(of: #"at cap=(\d+)"#, options: .regularExpression) {
                cap = Int(line[r].dropFirst("at cap=".count)) ?? 0
            }
            if line.contains("at cap; yielding warm spawn") { return cap }
        }
        return nil
    }

    /// Why a new task kept for this closed chat would only wait, or nil when keep opens it now: open's own checks, its
    /// earlier opens aside (keep counts them again from nothing). The routing sends the task to the general chat instead.
    static func wouldNotOpen(_ id: String) -> String? {
        guard ClaudeDesktop.isChat(id) else { return "not a Claude Desktop chat" }
        if let why = SessionState.Blocked.of(claude: id)?.why { return why }
        // Claude Desktop not running: keep starts it (launch)
        if Date().timeIntervalSince(opened[id] ?? .distantPast) <= 60 || Date().timeIntervalSince(opened.values.max() ?? .distantPast) <= 12 {
            return "another chat was opened a moment ago"
        }
        return nil
    }

    /// Opens the chat in Claude Desktop, OPENS times for each task or answer; true when opened.
    @discardableResult
    static func open(_ id: String) -> Bool {
        // one chat at a time: Claude Desktop's window shows one, a second link right after took the first one's place
        // (28.11.2026: of two opened together only the second took its message)
        guard ClaudeDesktop.isChat(id), cannotOpen(id) == nil,
              Date().timeIntervalSince(opened[id] ?? .distantPast) > 60,
              Date().timeIntervalSince(opened.values.max() ?? .distantPast) > 12 else { return false }
        opened[id] = Date()
        var all = UserDefaults.standard.dictionary(forKey: ATTEMPTS) as? [String: [Double]] ?? [:]
        all[id] = attempts(id) + [Date().timeIntervalSince1970]
        UserDefaults.standard.set(all, forKey: ATTEMPTS)
        ClaudeDesktop.open(id, show: false)
        Log.info("outbox", "chat opened", ["session": id, "attempt": attempts(id).count])
        // its agent starts in about two seconds
        for delay in TRIES {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { deliver(); Questions.deliverKept() }
        }
        return true
    }

    /// Claude Desktop is started for the owner's own request (ClaudeDesktop.startThen), then the chat is opened as keep
    /// does and the task goes on the open's tries. Told only when it does not start, or when no chat's agent starts
    /// after the open (deliver's last try: NO_AGENTS). key: the failure's, as deliver tells it.
    static func launch(for s: AgentSession, key: String, what: String = "A task") {
        launching.insert(s.id)
        Log.info("outbox", "Claude Desktop is started for a delivery", ["session": s.id])
        ClaudeDesktop.startThen { ok in
            launching.remove(s.id)
            guard ok else { failed(key, title: s.title, what: what, why: NOT_STARTED, session: s.id); return }
            // opened already (another delivery's start): the kept items go now, or on their own tries
            if !open(s.id) { deliver(); Questions.deliverKept() }
        }
    }

    /// A dispatcher's request for a pending task, while it waits here unsent, is taken back once the task is settled
    /// another way (the owner placed or cancelled it, or the dispatcher answered): 02.12.2026, a route request kept for
    /// the unloaded dispatcher was forwarded 4 minutes after the owner had sent the task himself, and only the chat that
    /// forwarded it saw the duplicate.
    static func withdraw(route id: String) {
        let mark = routeMark(id)
        guard !mark.isEmpty else { return }
        let rows = Database.shared.query("SELECT id FROM outbox WHERE sent_at IS NULL AND instr(message, ?) > 0", [mark])
        guard !rows.isEmpty else { return }
        Database.shared.run("DELETE FROM outbox WHERE sent_at IS NULL AND instr(message, ?) > 0", [mark])
        Log.info("outbox", "request withdrawn: its task is settled", ["pending": id, "rows": rows.count])
    }

    /// The text a dispatcher's request carries for pending task `id` («--route <id> »); "" for an id that is not plain.
    static func routeMark(_ id: String) -> String {
        id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) == nil ? "" : "--route \(id) "
    }

    /// Keeps the message for the session; what to tell the owner. via: said after the title in the dialog's line (the
    /// dispatcher's reason).
    static func keep(_ message: String, to s: AgentSession, detail: String? = nil, via: String = "") -> String {
        let row = Database.shared.insert("INSERT INTO outbox (at, session, title, message) VALUES (?, ?, ?, ?)",
                                         [Int64(Date().timeIntervalSince1970 * 1000), s.id, s.title, message])
        Log.info("outbox", "kept", ["session": s.id, "chars": message.count])
        reached(s.id)   // a new task: the chat may be opened once for it
        if cannotOpen(s.id) == NOT_RUNNING {
            Conversation.shared.note("→ \(s.title)\(via) · starting Claude Desktop", session: s.id, detail: detail)
            launch(for: s, key: row.map { "outbox \($0)" } ?? "launch \(s.id)")
            return "Not delivered yet: Claude Desktop was not running; you start it and open «\(s.title)»'s session, and the task goes once it starts, within a minute (a notice comes if it does not). Say so in a few words, of yourself (I), never that it was sent or passed on."
        }
        if let why = cannotOpen(s.id) {
            Conversation.shared.note("→ \(s.title)\(via) · waits for its session", session: s.id, detail: detail)
            return "«\(s.title)»'s session is closed and Clodex does not open it now: \(why). The task waits and goes once the session is open. Say so in a few words."
        }
        Conversation.shared.note("→ \(s.title)\(via) · opening its session", session: s.id, detail: detail)
        open(s.id)
        return "Not delivered yet: «\(s.title)»'s session was closed; you open it in Claude Desktop and send the task once it starts, in a few seconds (a notice comes if it does not start). Say so in a few words, of yourself (I), never that it was sent or passed on."
    }

    /// A delivery that cannot go for a reason the owner has to act on (owner 28.11.2026: «a notice with the reason»):
    /// told once per item and reason, never passed off as sent. A chat being opened is not such a reason.
    /// Several kept items for one chat and reason make one notice while it waits untold (01.12.2026: two tasks for one
    /// chat Clodex could not open gave two notices saying the same).
    static func failed(_ key: String, title: String, what: String, why: String, session: String? = nil) {
        guard !why.hasPrefix("its session was closed") else { return }
        var told = Set(UserDefaults.standard.stringArray(forKey: Key.failuresTold) ?? [])
        let mark = key + "|" + String(why.prefix(80))
        guard told.insert(mark).inserted else { return }
        UserDefaults.standard.set(Array(told.suffix(200)), forKey: Key.failuresTold)
        let text = "\(what) for «\(title)» was not delivered and waits: \(why)"
        let waiting = Database.shared.query("SELECT COUNT(*) AS n FROM notices WHERE told_at IS NULL AND text = ?", [text]).first?["n"] as? Int64 ?? 0
        guard waiting == 0 else {
            Log.info("outbox", "failure already waits", ["key": key])
            return
        }
        Log.info("outbox", "failure told", ["key": key, "why": why.prefix(120).description])
        Notices.shared.add(text, cause: "A delivery that failed", session: session, priority: 2)
    }

    /// Reading Claude Desktop's log for its cap (run by --dispatcher-test).
    static func selfTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append("outbox: " + what) } }
        let a = "local_aaaa", b = "local_bbbb"
        let capped = """
        x [CCD] Warming session \(a)
        x [CliGovernor] at cap=6; would evict local_cccc (idle 28213s) for warm spawn
        x [CliGovernor] at cap; yielding warm spawn
        """
        expect(capAfterOpen(capped, a) == 6, "the cap after the chat's open is seen, with its number")
        expect(capAfterOpen(capped, b) == nil, "another chat's open is not this one's")
        expect(capAfterOpen(capped + "\nx [CCD] Warming session \(a)\nx Mapping internal session", a) == nil, "a later open that started is not at the cap")
        expect(capAfterOpen("x [CCD] Warming session \(a)\nx [CCD] Warming session \(b)\nx [CliGovernor] at cap; yielding warm spawn", a) == nil,
               "the cap of a chat opened after it is not its own")
        let why = capWhy(cap: 6, loaded: [("Dispatcher", "idle"), ("Executor", "busy")])
        expect(why.contains("at most 6 chats loaded, idle ones included") && why.contains("Now 2 are loaded, 1 of them working")
               && why.contains("«Dispatcher» idle") && why.contains("«Executor» working"), "the cap's reason names the numbers and the chats")
        return failed
    }

    /// A task kept held while its session is compacted (owner 02.12.2026: «compact first, then send»): deliver skips it
    /// until release, so it never goes during the compaction and is never lost. The row's id; nil: not kept.
    static func hold(_ message: String, to s: AgentSession, mark: String) -> Int64? {
        guard let id = Database.shared.insert("INSERT INTO outbox (at, session, title, message, hold) VALUES (?, ?, ?, ?, ?)",
                                              [Int64(Date().timeIntervalSince1970 * 1000), s.id, s.title, message, mark]) else {
            Log.warn("outbox", "not held: the row was not saved", ["session": s.id]); return nil
        }
        Log.info("outbox", "held for a compaction", ["session": s.id, "row": id, "chars": message.count])
        return id
    }

    /// The compaction ended, well or not: the held task goes now — to a Codex thread at once, to a Claude chat by
    /// opening it (the owner's own request, as keep). What happened to it, in a few words.
    @discardableResult
    static func release(_ id: Int64, _ given: AgentSession) -> String {
        Database.shared.run("UPDATE outbox SET hold = '' WHERE id = ?", [id])
        Log.info("outbox", "hold released", ["row": id, "session": given.id])
        let s = Executors.find(given.id) ?? given
        if !waits(s) {
            deliver(only: id)
            let sent = Database.shared.query("SELECT sent_at FROM outbox WHERE id = ?", [id]).first?["sent_at"] is Int64
            return sent ? "it was sent" : "it was not sent yet: a notice tells why"
        }
        reached(s.id)
        if let why = cannotOpen(s.id) {
            if why == NOT_RUNNING {
                launch(for: s, key: "outbox \(id)")
                return "Claude Desktop was not running: Clodex starts it and opens the session, and the task goes within a minute (a notice comes if it does not)"
            }
            // told now (the watching session, 03.12.2026: the notice came only on the 2-minute recheck); that recheck
            // finds the same item and reason told and adds none
            failed("outbox \(id)", title: s.title, what: "A task", why: Forward.why(Forward.ref(outbox: id), why), session: s.id)
            return "it waits for its session: \(why); a notice tells the owner"
        }
        open(s.id)
        return "its session is being opened in Claude Desktop, and the task goes in a few seconds"
    }

    /// Held tasks whose compaction will never end here (Clodex restarted during it, or it ran past its time): they go
    /// now, the owner told that the compaction's result is unknown.
    static func releaseStale() {
        for row in Database.shared.query("SELECT id, session, title, hold FROM outbox WHERE sent_at IS NULL AND hold != ''") {
            guard let id = row["id"] as? Int64, let hold = row["hold"] as? String, SessionCompact.stale(hold),
                  let session = row["session"] as? String else { continue }
            Log.warn("outbox", "stale hold released", ["row": id, "hold": hold])
            guard let s = Executors.find(session) else {
                Database.shared.run("UPDATE outbox SET hold = '' WHERE id = ?", [id]); continue
            }
            let went = release(id, s)
            Brain.shared.ask(["role": "developer", "content": "The compaction of «\(row["title"] as? String ?? s.title)» before a task has no known result (Clodex restarted during it, or it ran past its time). The task that waited for it goes all the same: \(went)."],
                             session: s.id)
        }
    }

    /// The kept messages again: each that goes now is noted in the dialog. A task held for a compaction is not
    /// (SessionCompact.thenSend): neither sent nor forwarded to the dispatcher before its hold is released. only: that
    /// row alone (a hold just released).
    static func deliver(only: Int64? = nil) {
        let rows = Database.shared.query("SELECT id, session, title, message FROM outbox WHERE sent_at IS NULL AND hold = ''"
                                         + (only == nil ? "" : " AND id = ?") + " ORDER BY id", only.map { [$0] as [Any?] } ?? [])
        for row in rows {
            guard let id = row["id"] as? Int64, let session = row["session"] as? String, let message = row["message"] as? String,
                  let s = Executors.find(session) else { continue }
            let ref = Forward.ref(outbox: id)
            if Forward.waiting(ref) { continue }   // the dispatcher is forwarding it: never sent twice
            // a closed chat waits: the background never opens one (owner 29.11.2026: «do not open sessions without my
            // explicit command»), only the owner's own turn does (keep)
            guard s.open || s.kind == .codex else {
                // a chat opened a moment ago is still starting, or its Claude Desktop: their later tries tell, not this one
                if justOpened(s.id) || launching.contains(s.id) { continue }
                // opened and still not started: the dispatcher forwards it (owner 02.12.2026)
                if Forward.start(ref, message: message, to: s) { continue }
                failed("outbox \(id)", title: s.title, what: "A task", why: Forward.why(ref, cannotOpen(s.id) ?? Self.CLOSED), session: s.id)
                continue
            }
            do { _ = try Executors.send(message, to: s, strongOnly: false) } catch {
                failed("outbox \(id)", title: s.title, what: "A task", why: "\(error)", session: s.id)
                continue
            }
            Database.shared.run("UPDATE outbox SET sent_at = ? WHERE id = ?", [Int64(Date().timeIntervalSince1970 * 1000), id])
            reached(s.id)
            Log.info("outbox", "sent", ["session": session])
            Conversation.shared.note("→ \(row["title"] as? String ?? "") · sent", session: s.id, detail: Brain.detail(message))
        }
    }
}
