import AppKit

/// Watching Clodex from an agent session (owner 29.11.2026: the monitor an executor ran by hand on the other Mac — the
/// conversation, the corrector's pairs and the log's notable lines as events in its session — made a feature for
/// developers; owner 30.11.2026: for everyone, from the menu bar icon's menu, out of Developer Mode — «a very useful
/// feature we will improve on its own»; its rules are the Watching Prompt, Settings → Prompts). Where (owner
/// 02.12.2026, request): two sessions are remembered, a Claude one and a Codex one; the agent named, else the one that
/// watched last; its remembered session when it can take messages, else a new one of that agent; never watched before,
/// or no agent named and its remembered session gone (owner 03.12.2026): the owner is asked where to create one; the
/// dispatcher takes no part. Each new line comes to that
/// session at once (owner: each event at once, not in batches). It ends by itself after an hour (owner: an hour, then by
/// itself) or by «Stop Watching». A Claude session runs `Clodex --watch` with its Monitor tool: the command exits at
/// the end, so the Monitor ends and is not started again; a Monitor lives 30 minutes at most, the session starts it
/// again, and the command goes on from the last line it gave (its ids kept in the defaults).
/// Cost (29.11.2026): a night of this on the owner's Mac was 407 events and about 81% of Claude's spending there, every event a
/// turn with the whole session's context; so the repeated «notices: waits» line is given only when its count changes.
/// A Codex session (owner 29.11.2026: «watching in Codex too»): Codex has no Monitor, so Clodex watches itself and sends
/// the session the same lines — each at once while it is idle, and while it works (its own turn, an event's or the
/// owner's) they wait and go together in one message after it (owner: «don't send while the model is busy, keep them,
/// send all once it is free»). Those turns' ends are not told (quiet jobs).
enum Watch {
    static let UNTIL = "watch_until"   // seconds since 1970 when the watching ends; absent: off
    static let LAST_DIALOG = "watch_last_dialog", LAST_CORRECTION = "watch_last_correction"
    /// The time (ms) of the last dialog line given: a line whose id was used before (a test's lines deleted, SQLite
    /// gives their ids again: 30.11.2026, two of the owner's lines never reached the watcher) still comes, by its time.
    static let LAST_DIALOG_AT = "watch_last_dialog_at"
    static let HOUR_S = 3600.0
    static let MONITOR_MS = 1_800_000   // the Monitor tool's longest life
    static let CODEX = "watch_codex"   // the Codex session Clodex sends the lines to; absent: a Claude session runs the command
    static let SESSION = "watch_session"   // the watching session's id (AgentSession.id)
    /// The session that watched last, kept after the hour: the next watching is offered in it (owner 30.11.2026:
    /// «monitoring goes on in the session it worked in last time»).
    static let LAST = "watch_last_session"
    /// The last watching session of each agent (owner 02.12.2026: «remember two watching sessions, in Claude and in Codex»).
    static let LAST_CLAUDE = "watch_last_claude", LAST_CODEX = "watch_last_codex"
    /// The watching session hands Clodex's faults on itself (owner 03.12.2026: «the monitoring session should be able to
    /// send the executor a fix of Clodex's faults by itself, so as not to pester the user»): `Clodex --fix <key> …`, the
    /// key new with each watching and named only in its task; FIXES: the faults handed in this watching (none twice).
    static let FIX_KEY = "watch_fix_key", FIXES = "watch_fixes"
    /// The stop's reason when Developer Mode is off: the watching lives there (owner 03.12.2026), its fixes need it.
    static let NO_DEV_MODE = "Developer Mode is off"
    /// The rules the watching session was given (RULES): an update that changes them sends it the new ones at launch
    /// (03.12.2026: a watching that began before an update went on under the old rules for the rest of its hour).
    static let RULES_GIVEN = "watch_rules_given"
    /// What a change of is sent again: the rules and how to hand a fix on.
    static var given: String { RULES + "\n" + fixLine }
    static let MESSAGE_MAX = 40_000   // characters in one message to the thread: older lines beyond it are left out
    /// The log's lines worth a look (the script the executor ran on 29.11.2026, the waits handled apart). Every warning
    /// too (03.12.2026: about 6 a day, and only the ones named here came: a failed update, a lost Accessibility
    /// permission and a panel never shown were missed).
    static let NOTABLE = try! NSRegularExpression(pattern: #" E |crash|turn failed|tried again|hushed|first dialog|no lines|reading|codex: job|notices: (latest|telling kept|dropped)|watch: fix|waits for the owner|not said|questions: review|session opened|audio setup changed|voice: listening|^\S+ W "#)

    static var until: Date? {
        let t = UserDefaults.standard.double(forKey: UNTIL)
        return t > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: t) : nil
    }
    static var on: Bool { until != nil }
    static var minutesLeft: Int { Int(((until?.timeIntervalSinceNow ?? 0) / 60).rounded(.up)) }

    /// Starts the watching in this session; throws with a reason to show. show: the session is brought up. A Claude
    /// chat not open in Claude Desktop is opened by Clodex itself (owner 30.11.2026: «let it open it itself»: the owner's
    /// own click asks for it) and gets the task once its agent runs; failed: told on the main thread when it does not.
    @MainActor static func start(_ s: AgentSession, show: Bool, failed: @escaping (String) -> Void) throws {
        try Executors.requireStrong(s)
        if !s.blocked.isEmpty { throw Executors.Failure(description: "«\(s.title)» can't take messages: \(s.blocked).") }
        if s.kind == .claude, !s.open { try open(s, show: show, failed: failed); return }
        begin(s.id, codex: s.kind == .codex)
        let d = UserDefaults.standard
        do {
            if s.kind == .codex {
                guard CodexJobs.binary != nil else { throw Executors.Failure(description: CodexJobs.MISSING) }
                let busy = CodexJobs.busy(thread: s.cli)
                let job = try CodexJobs.shared.follow(task: codexTask(s.id), thread: s.cli, folder: s.cwd, title: s.title, quiet: true)
                d.set(s.cli, forKey: CODEX)
                pump.start(thread: s.cli, folder: s.cwd, title: s.title, first: job)
                Log.info("watch", busy ? "asked: the session is busy, it starts after its turn" : "asked", ["session": s.id, "agent": "codex", "job": job])
            } else {
                let queued = try Executors.send(task(s), to: s, strongOnly: false)
                Log.info("watch", queued ? "asked: the session is busy, it starts after its turn" : "asked", ["session": s.id])
            }
        } catch {
            d.removeObject(forKey: UNTIL); d.removeObject(forKey: SESSION); d.removeObject(forKey: CODEX)
            Log.warn("watch", "not started", ["why": "\(error)"])
            throw error
        }
        if show { Executors.show(s) }
    }

    /// Opens the closed Claude chat with Claude Desktop's link, then starts the watching there once its agent runs (it
    /// starts in about two seconds; waited for at most OPEN_S).
    static let OPEN_S = 30.0
    @MainActor private static func open(_ s: AgentSession, show: Bool, failed: @escaping (String) -> Void) throws {
        if let why = SessionState.Blocked.of(claude: s.id)?.why { throw Executors.Failure(description: "«\(s.title)» can't take messages: \(why).") }
        // Claude Desktop not running: started for the owner's request, then the chat opened (owner 03.12.2026, as a
        // delivery: Outbox.launch)
        guard ClaudeDesktop.running else {
            Log.info("watch", "starting Claude Desktop", ["session": s.id])
            ClaudeDesktop.startThen { ok in
                MainActor.assumeIsolated {
                    guard ok else { failed("Claude Desktop did not start within a minute: start it yourself, then ask again."); return }
                    do { try open(s, show: show, failed: failed) } catch { failed(String(describing: error)) }
                }
            }
            return
        }
        guard ClaudeDesktop.open(s.id, show: show) else {
            throw Executors.Failure(description: "That session is not open in Claude Desktop: open it there (its title in the sidebar), then ask again.")
        }
        Log.info("watch", "opening the session", ["session": s.id])
        let since = Date()
        func attempt() {
            if let now = Executors.find(s.id), now.open {
                do { try start(now, show: false, failed: failed) } catch { failed(String(describing: error)) }
            } else if Date().timeIntervalSince(since) < OPEN_S {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { attempt() }
            } else {
                Log.warn("watch", "not started", ["why": "the session did not open", "session": s.id])
                // at Claude Desktop's cap its own log says so (03.12.2026: «may not be signed in» was told for the cap)
                failed(Outbox.atCap(s.id, then: "then ask for the watching again.")
                       ?? "Clodex opened «\(s.title)» in Claude Desktop, but it did not start within \(Int(OPEN_S)) s (Claude Desktop may not be signed in): open it there yourself, then ask again.")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { attempt() }
    }

    /// Starts the watching in a new Codex session in the source folder; its model: Codex's default, which must be
    /// strong. The session's id comes once Codex has made it. failed: told on the main thread.
    @MainActor static func startNewCodex(show: Bool, failed: @escaping (String) -> Void) {
        // Clodex's own working folder, also when its source is here (03.12.2026: the session made in the source folder
        // got the app's read-only defaults and asked the owner for each line to its notes and each report): it writes
        // there (its notes) and in the inbox without asking, reads the source and the rest, and asks for anything else.
        // Unlike the Claude watching chat (claudeFolder: the source), whose permissions are Claude's own.
        let own = true
        let folder = CodexJobs.ownFolder("Watch")
        guard CodexJobs.binary != nil else { failed(CodexJobs.MISSING); return }
        let model = CodexApp.defaultModel()
        guard Executors.strong(model) else { failed(newCodexRefusal(model) ?? ""); return }
        begin("", codex: true)
        var refused: String?
        let job = CodexJobs.shared.start(task: codexTask(nil), folder: folder, name: TITLE, quiet: true, own: own) { _, ok, text in
            if !ok { refused = text }
        }
        if let refused { stop("not started", tell: false); failed(refused); return }
        Log.info("watch", "asked a new codex session", ["job": job, "folder": folder])
        DispatchQueue.global(qos: .utility).async {
            var thread = ""
            for _ in 0..<120 where thread.isEmpty {   // a minute
                thread = (try? String(contentsOf: CodexJobs.file(job, "thread"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if thread.isEmpty { Thread.sleep(forTimeInterval: 0.5) }
            }
            DispatchQueue.main.async {
                guard on else { return }
                guard !thread.isEmpty else {
                    stop("the new codex session did not come", tell: false)
                    failed("Codex did not make the new session within a minute: see ~/Library/Logs/Clodex/app.log.")
                    return
                }
                UserDefaults.standard.set(thread, forKey: SESSION)
                remember(thread, codex: true)
                UserDefaults.standard.set(thread, forKey: CODEX)
                // its task could not name its id (not known before Codex made it): the first lines bring it, so it can
                // ask the owner (--ask needs it) and sign its reports (03.12.2026: it could only send plain messages, and
                // a fault it found was told as news needing nothing)
                pump.start(thread: thread, folder: folder, title: TITLE, first: job,
                           intro: "Your session's id for Clodex is known now (it was not when your task came):\n" + Executors.clodexLines(thread, name: TITLE))
                if let until { Brain.shared.know(startedLine(title: TITLE, until: until)) }
                Log.info("watch", "new codex session", ["session": thread, "job": job])
                if show { CodexApp.show(thread) }
            }
        }
    }

    // MARK: making a watching session, as the dispatcher is made (owner 02.12.2026: «do the watching session like the
    // dispatcher's, uniformly»: Clodex started a new Codex session unasked, the owner wanted Claude)

    /// A new watching session's name.
    static let TITLE = "Watch Clodex"
    /// The one-time key a new Claude chat registers with (`Clodex --watch-register <key>`): the draft Clodex opened.
    static let OFFER_KEY = "watch_offer_key"
    /// No session to watch in (none has watched yet, or the last one is gone): the owner is asked where to create one, Claude or Codex. Not a
    /// notice as the dispatcher's offer (owner 02.12.2026: «Clodex thought long before asking»: the notice took the model
    /// 9 s to become a question): the owner has just asked for the watching and waits, while the dispatcher's offer comes
    /// at launch unasked. The menu: Clodex asks at once, its prepared question with buttons; watch_clodex: the model
    /// asks in the same turn. The text for the model.
    @MainActor static func offer(_ why: String, menu: Bool) -> String {
        let claude = Dispatcher.claudeHere, codex = CodexJobs.binary != nil
        guard claude || codex else {
            let text = "Watching Clodex did not start: \(why); and neither Claude Desktop nor Codex is here to make a session."
            if menu { notice(text) }
            return text + " Say so in a sentence."
        }
        let ways = Dispatcher.ways(claude: claude, codex: codex, tool: "watch_clodex")
        guard menu else {
            return "Watching Clodex did not start: \(why). Ask the owner now where to create a watching session, \(ways): offer_choices; on his answer call watch_clodex with that agent."
        }
        let (question, options) = Greeting.watchWhere(claude: claude, codex: codex)
        Brain.shared.know("Watching Clodex did not start: \(why). Clodex asked the owner «\(question)» with the buttons \(options.map { "«\($0)»" }.joined(separator: ", ")): by his answer create a watching session \(ways); «\(options.last ?? "")» — nothing.")
        Conversation.shared.offer(options)
        Conversation.shared.answer(question)
        Log.info("watch", "asked where to create a session", ["options": options.count])
        return ""
    }

    /// The first message of the new Claude chat: its name and its registration; the watching task comes after.
    static func draft(key: String, app: String) -> String {
        """
        This chat will watch Clodex for Mac, the user's voice secretary, for an hour: Clodex sends you the task next.
        Now, once: name this chat «\(TITLE)» (set_session_title, if you have it), then run
        \(app) --watch-register \(key)
        and reply «ready».
        """
    }

    /// Where a new watching Claude chat works: Clodex's source when it is on this Mac (as a new Codex session), else the
    /// home folder (it only reads).
    @MainActor static var claudeFolder: String { DevMode.shared.clone ?? NSHomeDirectory() }

    /// watch_clodex with an agent: a Claude draft (the watching starts once it registers) or a new Codex session; the
    /// text for the model.
    @MainActor static func create(_ agent: String) -> String {
        if on { stop("moved to a new session", tell: false) }
        if agent == "codex" {
            var failed = "", now = true   // a refusal at once goes back to the model; a later failure is a notice
            startNewCodex(show: true) { why in
                if now { failed = why } else { notice("Watching Clodex did not start in a new Codex session: \(why)") }
            }
            now = false
            if !failed.isEmpty { return "Not made: \(failed). Tell the owner in a sentence." }
            Conversation.shared.note("👁 Watching · a new Codex session")
            return "Clodex is making a new Codex session «\(TITLE)» and watching starts in it (within a minute). Tell the owner in a few words."
        }
        let key = Dispatcher.hex(16)
        UserDefaults.standard.set(key, forKey: OFFER_KEY)
        let failed = Dispatcher.openDraft(draft(key: key, app: Dispatcher.app), folder: claudeFolder, of: "watch")
        if !failed.isEmpty { return "Not opened: \(failed). Tell the owner in a sentence." }
        return "A new chat is open in Claude Desktop with its first message filled in: the owner presses Send there; it names itself «\(TITLE)», registers, and the watching starts in it. Tell him in a sentence."
    }

    /// `--watch-register <key>` from the new chat: the watching starts there when the key is the draft's (single use,
    /// compared in constant time; any other session or key is refused). The chat is in its turn: the task waits for its end.
    @MainActor static func register(key: String, session: String) {
        let want = UserDefaults.standard.string(forKey: OFFER_KEY) ?? ""
        guard !want.isEmpty, Dispatcher.same(want, key), ClaudeDesktop.isChat(session) else {
            Log.warn("watch", "register refused", ["session": session]); return
        }
        UserDefaults.standard.removeObject(forKey: OFFER_KEY)
        Log.info("watch", "registered", ["session": session])
        func attempt(_ left: Int) {   // the new chat may not be listed at once
            guard let s = Executors.find(session) else {
                if left > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { attempt(left - 1) } }
                else { notice("Watching Clodex did not start: the new chat registered, but Clodex does not see it among the sessions.") }
                return
            }
            do {
                try start(s, show: false) { notice("Watching Clodex did not start in «\(s.title)»: \($0)") }
                Conversation.shared.note("👁 Watching · \(s.title)", session: s.id)
            } catch {
                notice("Watching Clodex did not start in «\(s.title)»: \(error)")
            }
        }
        attempt(10)
    }

    /// Why a new Codex session cannot watch, or nil: Codex's default model is not Sol or Astra.
    static func newCodexRefusal(_ model: String) -> String? {
        Executors.strong(model) ? nil : "Codex's default model is \(model.isEmpty ? "not set" : Executors.short(model)); watching needs Sol or Astra."
    }

    /// The hour begins: the end, the session, and the lines from now on.
    private static func begin(_ session: String, codex: Bool) {
        let d = UserDefaults.standard
        d.set(Date().timeIntervalSince1970 + HOUR_S, forKey: UNTIL)
        DispatchQueue.main.async {
            schedule(Date().addingTimeInterval(HOUR_S))
            // the last end's offer of another hour is stale now (01.12.2026: told 8 s after the menu started it again)
            Notices.shared.close(cause: ENDED, reason: "watching started again")
            // the model knows of every start, the menu's too (owner 02.12.2026); a start that failed has removed UNTIL;
            // a new Codex session's start is told once Codex has made it (03.12.2026: «started» was told before the
            // session existed, and the model promised a start it could not see), in startNewCodex
            if let until, !session.isEmpty { Brain.shared.know(startedLine(title: Executors.find(session)?.title ?? "", until: until)) }
        }
        d.set(session, forKey: SESSION)
        d.set(Dispatcher.hex(16), forKey: FIX_KEY)
        d.removeObject(forKey: FIXES)
        d.set(given, forKey: RULES_GIVEN)
        if !session.isEmpty { remember(session, codex: codex) }
        d.removeObject(forKey: CODEX)
        if !FileManager.default.fileExists(atPath: NOTES.path) {
            try? "# Watching Clodex: findings\n\n".write(to: NOTES, atomically: true, encoding: .utf8)
        }
        d.set(maxId("dialog"), forKey: LAST_DIALOG)
        d.set(Int64(Date().timeIntervalSince1970 * 1000), forKey: LAST_DIALOG_AT)
        d.set(maxId("corrections"), forKey: LAST_CORRECTION)
    }

    /// The watching session's id, while on.
    static var session: String? { on ? UserDefaults.standard.string(forKey: SESSION).flatMap { $0.isEmpty ? nil : $0 } : nil }

    /// The session watching now and the remembered ones: no task's target, the watching on or off (owner 02.12.2026:
    /// the bar held only while watching; the owner stopped it, and a minute later his task for the executor went to the
    /// watching session — «the dispatcher was barred from choosing the monitoring session»).
    static var watchers: [String] {
        var list: [String] = []
        for id in [session, last("claude"), last("codex"), UserDefaults.standard.string(forKey: LAST)] {
            if let id, !id.isEmpty, !list.contains(id) { list.append(id) }
        }
        return list
    }

    /// The last watching session of this agent ("claude" or "codex"), or nil. Before 02.12.2026 one was kept for both:
    /// it counts for its own agent.
    static func last(_ agent: String) -> String? {
        let d = UserDefaults.standard
        if let id = d.string(forKey: agent == "codex" ? LAST_CODEX : LAST_CLAUDE), !id.isEmpty { return id }
        guard let old = d.string(forKey: LAST), !old.isEmpty, kind(old) == agent else { return nil }
        return old
    }
    /// The agent that watched last, or nil: never watched.
    static var lastAgent: String? { UserDefaults.standard.string(forKey: LAST).flatMap { $0.isEmpty ? nil : kind($0) } }
    /// A session id's agent: Claude Desktop's chats are local_…, Codex's threads are not.
    static func kind(_ id: String) -> String { id.hasPrefix("local_") ? "claude" : "codex" }
    private static func remember(_ id: String, codex: Bool) {
        UserDefaults.standard.set(id, forKey: LAST)
        UserDefaults.standard.set(id, forKey: codex ? LAST_CODEX : LAST_CLAUDE)
    }

    /// A session that can watch: found, a strong model, taking messages.
    @MainActor static func usable(_ id: String?) -> AgentSession? {
        guard let id, !id.isEmpty, let s = Executors.find(id), s.strong, s.blocked.isEmpty else { return nil }
        if s.kind == .claude, SessionState.blockedNow(claude: s.id) != nil { return nil }
        // a Codex session made outside the watching's own folder has the app's read-only defaults: each write asked
        // (03.12.2026), so a new one is made instead
        if s.kind == .codex, URL(fileURLWithPath: s.cwd).standardizedFileURL.path != URL(fileURLWithPath: CodexJobs.ownFolder("Watch")).standardizedFileURL.path {
            Log.info("watch", "the last codex session is not reused: made outside the watching's folder", ["session": s.id])
            return nil
        }
        return s
    }

    /// The menu's «Watch Clodex» and watch_clodex: in this agent, else the one that watched last; its remembered session
    /// when it can watch, else a new one of that agent; never watched, or none named and its session gone: the offer.
    /// The text for the model.
    /// menu: the menu's click (no model turn: Clodex itself asks, if it must).
    @MainActor static func request(agent given: String?, menu: Bool = false) -> String {
        // only in Developer Mode (owner 03.12.2026): the menu shows no button without it; the model is told why
        guard DevMode.shared.enabled || on else {
            Log.info("watch", "not started", ["why": NO_DEV_MODE])
            Highlight.shared.show("Developer Mode", tab: "Developer")
            return "Not started: watching Clodex works only in Developer Mode, and it is off (its session hands Clodex's faults to an AI agent, which needs it). Settings are open at Developer: the owner finishes its steps there and turns it on. Say so in a sentence."
        }
        if on {
            let now = session.map(kind)
            if given == nil || given == now { return "Already watching: \(minutesLeft) minutes left." }
            stop("moved to \(given ?? "")", tell: false)
        }
        guard let agent = given ?? lastAgent else {
            return offer("no session has watched Clodex yet", menu: menu)
        }
        let id = last(agent)
        if let s = usable(id) {
            do {
                try start(s, show: true) { notice("Watching Clodex did not start in «\(s.title)»: \($0)") }
                Conversation.shared.note("👁 Watching · \(s.title)", session: s.id)
                return "Watching starts in «\(s.title)», the last \(agent == "codex" ? "Codex" : "Claude") watching session."
            } catch {
                Log.info("watch", "the last session refused", ["session": s.id, "error": "\(error)"])
            }
        }
        // its remembered session is gone (deleted in its app) and no agent was named: asked again as at the first watching
        // (owner 03.12.2026: «the old session is gone, yet it made a new one without asking»)
        if given == nil, let id, Executors.find(id) == nil {
            Log.info("watch", "the last session is gone", ["session": id])
            return offer("its last watching session is gone", menu: menu)
        }
        return create(agent)
    }

    /// The owner told, as a notice (no model turn).
    static func notice(_ text: String) {
        Log.info("watch", "not started", ["why": String(text.prefix(160))])
        Notices.shared.add(text, cause: "Watching Clodex", priority: 1)
    }

    /// The cause of the notice offering another hour.
    static let ENDED = "watching ended"

    /// The reason the owner's own stop gives (the menu): he knows, so no notice follows.
    static let BY_OWNER = "menu"

    /// tell: false — the watching never began (its failure is told instead), so no offer of another hour.
    static func stop(_ why: String, tell: Bool = true) {
        guard UserDefaults.standard.object(forKey: UNTIL) != nil else { return }
        let session = UserDefaults.standard.string(forKey: SESSION) ?? ""
        let codex = UserDefaults.standard.string(forKey: CODEX) ?? ""
        let left = on ? minutesLeft : 0
        UserDefaults.standard.removeObject(forKey: UNTIL)
        UserDefaults.standard.removeObject(forKey: CODEX)
        UserDefaults.standard.removeObject(forKey: SESSION)
        pump.stop()
        // lines queued in the thread and not yet taken by the Codex app go back (03.12.2026: one queued 4 s before a stop
        // was taken 36 minutes later and ran a watching turn in a session no longer watching)
        if !codex.isEmpty { CodexJobs.withdraw(thread: codex, head: LINES_HEAD) }
        endTimer?.invalidate(); endTimer = nil
        Log.info("watch", "stopped", ["why": why])
        // every stop alike (owner 02.12.2026: the menu's start went straight on and its stop through the dialog): a
        // line in the dialog and in the model's context; one the owner did not make also keeps the offer of another hour
        let line = stoppedLine(why, left: left)
        DispatchQueue.main.async {
            Conversation.shared.note("👁 " + line)
            Brain.shared.know(line)
            if why != BY_OWNER && tell { ended(why, session: session) }
        }
    }

    /// The model's lines of a start and a stop.
    static func startedLine(title: String, until: Date) -> String {
        "Watching Clodex started" + (title.isEmpty ? "" : " in «\(title)»") + ", until \(Times.local(Int64(until.timeIntervalSince1970 * 1000), "HH:mm")): that session "
            + "sees each line of Clodex's log and fixes its faults."
    }
    static func stoppedLine(_ why: String, left: Int) -> String {
        "Watching Clodex stopped (" + (why == BY_OWNER ? "by the owner" : why) + ")" + (left > 0 ? ", \(left) min were left." : ".")
    }

    /// The end of a watching the owner did not stop himself, told as a notice offering another hour (owner 01.12.2026:
    /// «when the monitoring ends, a notice offering to go on»); the model starts it again with watch_clodex on his yes.
    @MainActor static func ended(_ why: String, session: String) {
        let title = session.isEmpty ? "" : Executors.find(session)?.title ?? ""
        let text = endNotice(why, title: title)
        // ahead of the ordinary notices: the offer is worth something only soon after the end (02.12.2026: it waited
        // seventh in the queue while the owner talked, and the owner started the watching again himself)
        Notices.shared.add(text, cause: ENDED, session: session.isEmpty ? nil : session, priority: 2)
        Log.info("watch", "end told", ["why": why, "session": session])
    }

    /// The notice's text: why it ended, in which session, and the offer.
    static func endNotice(_ why: String, title: String) -> String {
        "Watching Clodex ended (\(why))" + (title.isEmpty ? "" : " in «\(title)»")
            + ". Offer the owner to watch for another hour; on his yes call watch_clodex."
    }

    /// The hour's end on time while Clodex runs (a Claude session's watching has no pump to see it), and a watching
    /// whose hour passed while Clodex was off, told once at launch.
    private static var endTimer: Timer?
    @MainActor private static func resumeEnd() {
        guard UserDefaults.standard.object(forKey: UNTIL) != nil else { return }
        guard DevMode.shared.enabled else { stop(NO_DEV_MODE, tell: false); return }   // no offer of another hour
        guard let until else { stop("the hour passed while Clodex was not running"); return }
        schedule(until)
    }
    @MainActor private static func schedule(_ at: Date) {
        endTimer?.invalidate()
        endTimer = Timer.scheduledTimer(withTimeInterval: max(1, at.timeIntervalSinceNow + 1), repeats: false) { _ in
            DispatchQueue.main.async { if UserDefaults.standard.object(forKey: UNTIL) != nil, !on { stop("the hour passed") } }
        }
    }

    /// What the watcher does with each event, for a Claude and a Codex session alike. Owner 30.11.2026, from an hour's
    /// watching: a watcher answered the owner in Clodex's place, opened a page for him, passed his wishes on and
    /// cancelled his task without him, gave small fixes to the busy executor, reported «no faults» after every event,
    /// and nearly did the same fix as the executor; what helped was checking the facts itself (code, database, log, git)
    /// and fixing the cause: a 1500-character cut in read_session, a timer instead of the model deciding on notices.
    /// The built-in rules, then the user's own lines (owner 30.11.2026: «split the monitoring prompt as the others: the
    /// general part updated with the app, my own settings only in my part»).
    static var RULES: String { let own = WatchPrompt.text; return DEFAULT_RULES + (own.isEmpty ? "" : "\nThe user's own rules for watching:\n" + own) }
    static var DEFAULT_RULES: String { """
        Each event is a new line of the owner's conversation with Clodex (D…: time, who, text, ↗ the session it links), a corrector pair (C…: ms, what was heard, what it became) or a notable line of Clodex's log.
        Look for Clodex's own faults: a wrong, stale or odd answer, a misheard word the corrector kept, a promise Clodex cannot keep, an error, a crash. The best signs: the owner repeats a request, doubts an answer, or Clodex says it cannot do something.
        Check, don't guess: before calling something a fault or not, look at the facts yourself — Clodex's source (its Clodex-for-Mac checkout on this Mac, when there is one), its database and log (\(Paths.root.appendingPathComponent("database.db").path), \(AppLog.url.path)), the session it read, git. Find the cause, not only the symptom, and check that a fix Clodex proposes would work (often code decides, not the model).
        Never step into the owner's conversation with Clodex and never act for him: do not look things up for him, open pages, send Clodex hints, or pass on, change or cancel his tasks and wishes — those go through Clodex in his words. When Clodex cannot do what he asks, that is a fault to fix, not a job to do by hand. When the owner writes to you, answer him here in your own session, never through Clodex.
        Watch what Clodex's model reads, too — a growing context slows every answer: each request's size and time (the log's «model: cache … source=clodex input=» and «brain: round … ms=» lines), the tool results kept in its context (brain.json beside the database), and what every request carries (`Clodex --context-test`). Text it gets every time or whole but seldom needs — a long tool description, a whole help text, a large tool result — is a fault as well: propose giving it in parts, only when needed (a section of a tool, a line in call_tool's list, a shorter result), without losing a rule or the history it needs.
        A fault found and checked is fixed, never only reported: hand its fix on yourself at once, without asking the owner (Clodex --fix, below) — the executor changes Clodex's code. Ask the owner (Clodex --ask, options such as «Hand it to the executor» and «No need») only when the fix needs his choice: two ways with different results, a change to what he chose or set himself, or a risk to his data. Change code yourself only as the user's own rules below allow. A message needing nothing from him (Clodex --message) only for news that is not a fault to fix: a false alarm cleared, a handed fix you saw land.
        One fix or question per fault: your notes say what you handed or asked. The owner's last word on it decides: a clear no closes it for good; an unclear answer is asked about, without offering the fix again. When he asks you to explain something, explain it — no new question.
        """.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// `Clodex --watch-prompt-test`: the user's own lines saved and read back after the built-in rules, in both tasks;
    /// cleared, the built-in alone; the user's own lines, if
    /// any, put back as they were.
    static func promptTest() -> Int32 {
        let own = try? String(contentsOf: WatchPrompt.url, encoding: .utf8)
        defer { if let own { try? own.write(to: WatchPrompt.url, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: WatchPrompt.url) } }
        var fails: [String] = []
        let claude = { task(AgentSession(kind: .claude, id: "local_test", cli: "test", title: "Test", cwd: "/", model: "", updated: Date(), open: true)) }
        let mine = "Look only for misheard words. (test \(Int(Date().timeIntervalSince1970)))"
        do { try WatchPrompt.save("  " + mine + "\n") } catch { fails.append("save: \(error)") }
        if !(WatchPrompt.custom && WatchPrompt.text == mine) { fails.append("read back: \(WatchPrompt.text.prefix(80))") }
        if !codexTask(nil).contains(NOTES.path) || !claude().contains(NOTES.path) { fails.append("a task does not name the memory note") }
        for (name, t) in [("codex", codexTask(nil)), ("claude", claude())] {
            guard let rules = t.range(of: DEFAULT_RULES), let user = t.range(of: mine) else { fails.append("\(name): the built-in rules or the user's lines missing"); continue }
            if rules.lowerBound > user.lowerBound { fails.append("\(name): the user's lines before the built-in rules") }
        }
        let key = UserDefaults.standard.string(forKey: FIX_KEY) ?? ""
        for (name, t) in [("codex", codexTask(nil)), ("claude", claude())] where key.isEmpty || !t.contains("--fix \(key) ") {
            fails.append("\(name): the task does not name --fix with the watching's key")
        }
        if codexTask(nil).contains("--message \"") { fails.append("a new codex session's task offers only --message (no id yet)") }
        if !codexTask("thread-test").contains("--ask thread-test") { fails.append("a known codex session's task has no --ask with its id") }
        do { try WatchPrompt.save("") } catch { fails.append("clear: \(error)") }
        if WatchPrompt.custom || FileManager.default.fileExists(atPath: WatchPrompt.url.path) || !claude().contains(DEFAULT_RULES) { fails.append("cleared: not the built-in alone") }
        if (try? WatchPrompt.save(String(repeating: "x", count: WatchPrompt.MAX + 1))) != nil { fails.append("an over-long prompt saved") }
        print(fails.isEmpty ? "watching prompt: own lines after the built-in rules in both tasks, cleared to the built-in, over-long refused" : "FAIL " + fails.joined(separator: "; "))
        return fails.isEmpty ? 0 : 1
    }

    /// The watching session's own memory of its findings (owner 30.11.2026: «the monitoring session keeps a memory note
    /// of its findings and uses it»): a file in Clodex's folder that outlives each watching and each session, read
    /// first and kept short. Every watching task names it, whatever the Watching Prompt says.
    /// In the watching's own folder, which a Codex watching session may write in (until 03.12.2026 beside the database).
    static var NOTES: URL {
        let url = URL(fileURLWithPath: CodexJobs.ownFolder("Watch")).appendingPathComponent("watch-notes.md")
        let old = Paths.root.appendingPathComponent("watch-notes.md")
        if !FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: old.path) {
            do { try FileManager.default.moveItem(at: old, to: url) } catch { Log.warn("watch", "notes not moved", ["error": "\(error)"]) }
        }
        return url
    }
    static var notesLine: String {
        "Your memory across watchings is \(NOTES.path): read it before the first event; after a finding (a fault, its cause, a fix made or handed on, a false alarm worth not raising again) add or update one short dated line there, and drop lines that no longer hold. Use it: do not report again what it already has, and check its open faults when their signs come back. Write only findings there, never the owner's private words."
    }

    /// How the watching session hands a fix on: the command with this watching's key.
    static var fixLine: String {
        let app = Bundle.main.bundleURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") + "/Contents/MacOS/Clodex"
        let d = UserDefaults.standard
        if (d.string(forKey: FIX_KEY) ?? "").isEmpty { d.set(Dispatcher.hex(16), forKey: FIX_KEY) }
        return "Hand a fix on: \(app) --fix \(d.string(forKey: FIX_KEY) ?? "") \"<the fault: what went wrong, as the owner met it>\" \"<its cause, the evidence (log lines, D…/C… ids, code places) and the fix you propose>\". Clodex gives it to the session that works on its code and tells the owner in a line. Put small faults of one place into one."
    }

    /// What the executor gets: start the Monitor, look at each event, start it again only while the command lasts.
    static func task(_ s: AgentSession) -> String {
        let binary = Bundle.main.executablePath ?? "/Applications/Clodex.app/Contents/MacOS/Clodex"
        return """
        The owner pressed «Watch Clodex» in Clodex's menu: watch Clodex for Mac on this Mac for an hour.
        Start your Monitor tool now with:
        - command: '\(binary)' --watch \(s.id)
        - description: Clodex activity on this Mac
        - timeout_ms: \(MONITOR_MS)
        \(RULES)
        \(fixLine)
        \(notesLine)
        When the Monitor expires (30 minutes), start it again the same way: the command goes on where it stopped. When the command itself exits (its last line says the watching ended), do not start it again.

        """ + Executors.clodexLines(s.id)
    }

    /// What a Codex session gets first: Clodex sends the events itself, nothing to run. id: the session's (nil for a new
    /// one: not known before Codex makes it).
    static func codexTask(_ id: String?) -> String {
        """
        The owner pressed «Watch Clodex» in Clodex's menu: for an hour Clodex sends this session what happens in Clodex for Mac on this Mac. You run nothing for it: each later message from Clodex headed «Clodex watch» brings the new events — at once while you are idle; while you work they wait and come together after your turn.
        \(RULES) A turn whose events show no fault ends with «—» alone.
        \(fixLine)
        \(notesLine)\(DevMode.shared.clone.map { "\nClodex's source on this Mac (read it there; this session's own folder is not it): \($0)" } ?? "")

        """ + (id.map { Executors.clodexLines($0, name: TITLE) } ?? NO_ID_YET)
    }

    /// How a watching's fix details begin: the fix task is built from them, whichever way it goes (straight, through the
    /// dispatcher, kept for a closed chat), as the watching's and not the owner's (Executors.fixTask).
    static let FOUND = "Found by the watching session "

    /// A new Codex session's task cannot name its id (Codex makes it after): it comes with the first lines (Pump intro).
    static let NO_ID_YET = "Your session's id for Clodex comes with Clodex's first «Clodex watch» message, with how to ask the owner and how to report; until then hand fixes on as above and keep questions for after it."

    /// `Clodex --fix <key> "<problem>" "<details>"` from the watching session: handed on as hand_fix_to_agent with no
    /// session named (the dispatcher chooses the session working on Clodex), the owner told in a minor notice. Refused:
    /// no watching, another key (a key is new with each watching), a fault handed already (no cap on their number: owner
    /// 03.12.2026), Developer Mode off (told: Clodex changes its code only there).
    @MainActor static func fix(key: String, problem: String, details: String) {
        let d = UserDefaults.standard, want = d.string(forKey: FIX_KEY) ?? ""
        guard on, !want.isEmpty, Dispatcher.same(want, key) else {
            Log.warn("watch", "fix refused", ["why": on ? "another key" : "not watching"]); return
        }
        let handed = d.stringArray(forKey: FIXES) ?? []
        guard !handed.contains(problem) else { Log.info("watch", "fix not handed again", ["chars": problem.count]); return }
        let title = session.flatMap { Executors.find($0)?.title } ?? TITLE
        guard DevMode.shared.enabled else {
            Notices.shared.add("The watching session «\(title)» found a fault of Clodex, but Developer Mode is off, so Clodex cannot hand its fix to an AI agent: \(problem)", cause: "Watching Clodex", session: session, priority: 1)
            return
        }
        Log.info("watch", "fix asked", ["chars": problem.count + details.count])
        let from = FOUND + "«\(title)» (Clodex's monitor), which the user lets hand Clodex's faults on by itself, not by the user's request.\n\n"
        Task { @MainActor in
            let (result, to) = await handOn(problem: problem, details: from + details)
            // counted only once it went (03.12.2026: the first fix found no dispatcher, was counted, and could not be tried again)
            if let to {
                var now = UserDefaults.standard.stringArray(forKey: FIXES) ?? []
                now.append(problem); UserDefaults.standard.set(now, forKey: FIXES)
                remember(problem, to: to)
                Log.info("watch", "fix handed on", ["to": to, "count": now.count])
            } else {
                Log.warn("watch", "fix not sent", ["why": String(result.prefix(200))])
            }
            Notices.shared.add(to != nil ? "The watching session «\(title)» found a fault of Clodex and handed its fix to \(to ?? "") by itself: \(problem). Nothing is needed from the owner."
                                         : "The watching session «\(title)» found a fault of Clodex, but its fix was not handed on: \(problem). Why: \(result)",
                               cause: "Watching Clodex", session: session, priority: to != nil ? 0 : 1)
        }
    }

    /// The watching's fixes handed on, kept across watchings (the last 50, a day long): what Clodex checks before it
    /// offers or hands the same fix (03.12.2026: a finding the watching had queued with the executor was offered to the
    /// owner again, as if not sent).
    static let HANDED = "watch_handed", HANDED_S = 86400.0

    private static func remember(_ problem: String, to: String) {
        let now = Date().timeIntervalSince1970
        var list = (UserDefaults.standard.array(forKey: HANDED) as? [[String: Any]] ?? []).filter { now - ($0["at"] as? Double ?? 0) < HANDED_S }
        list.append(["problem": problem, "to": to, "at": now])
        UserDefaults.standard.set(Array(list.suffix(50)), forKey: HANDED)
    }

    /// «handed on by the watching session at 02:32 to «Clodex for Mac»: queued or being done there, done only when that
    /// session reports it» for a text about one of the fixes handed on (most of its words in the text); nil — none.
    static func handed(about text: String) -> String? {
        let words = DraftCheck.stems(text), now = Date().timeIntervalSince1970
        let list = UserDefaults.standard.array(forKey: HANDED) as? [[String: Any]] ?? []
        let hit = list.reversed().first { r in
            let p = DraftCheck.stems(r["problem"] as? String ?? "")
            return now - (r["at"] as? Double ?? 0) < HANDED_S && p.count >= 4 && Double(p.intersection(words).count) >= 0.5 * Double(p.count)
        }
        guard let hit else { return nil }
        let at = Times.local(Int64((hit["at"] as? Double ?? 0) * 1000), "HH:mm")
        return "«\((hit["problem"] as? String ?? "").prefix(160))» was handed on by the watching session at \(at) to \(hit["to"] as? String ?? "the executor"): queued or being done there, done only when that session reports it"
    }

    private static func maxId(_ table: String) -> Int64 {
        Database.shared.query("select coalesce(max(id), 0) as m from \(table)").first?["m"] as? Int64 ?? 0
    }

    /// Where a watching's fix goes: the dispatcher when there is one (it chooses, the last fix's session its hint); else,
    /// straight, the session the last fix of Clodex went to, or the one editing Clodex's source (03.12.2026: with no
    /// dispatcher set the watching's first fix went nowhere, though the executor was known). The result and the session
    /// it went to (nil: not sent).
    @MainActor static func handOn(problem: String, details: String) async -> (String, String?) {
        let source = Updater.source ?? DevMode.shared.clone ?? ""
        // none set: given back at once, nothing kept
        let r = await Brain.handFix(problem: problem, details: details)
        if !r.hasPrefix("Not sent") { return (r, "the dispatcher, which chooses the session") }
        let watchers = watchers
        let holders = await Task.detached(priority: .userInitiated) { source.isEmpty ? [] : AreaClaims.holders(of: [source]).map(\.session) }.value
        let ids = [UserDefaults.standard.string(forKey: Brain.FIX_LAST) ?? ""] + holders
        guard let s = ids.lazy.filter({ !$0.isEmpty && !watchers.contains($0) }).compactMap({ Executors.find($0) }).first(where: { $0.strong && $0.blocked.isEmpty }) else {
            return ("no dispatcher is set and no session is known to work on Clodex's code: the owner names one (hand_fix_to_agent with session) or creates a dispatcher", nil)
        }
        let (sent, routed) = Brain.fix(to: s, problem: problem, details: details, via: " · from the watching")
        return (sent, routed == nil ? nil : "«\(s.title)»")
    }

    // MARK: the command (Clodex --watch), in the executor's Monitor

    /// session: the chat it runs in (the task names it). It ends with the watching, and when the watching moves on
    /// (03.12.2026: moved to Codex, the old chat's command went on streaming, each event a paid turn there): another
    /// session watches, or the watching began anew (its end changes with every start; a stop and a start come within a
    /// second, between two looks).
    static func run(session given: String? = nil) -> Int32 {
        setvbuf(stdout, nil, _IOLBF, 0)
        func say(_ s: String) { print(s); fflush(stdout) }
        let ended = "watch: the watching ended (an hour passed or the owner stopped it in Clodex's menu)"
        let moved = "watch: the watching moved to another session: this command ends, do not start it again"
        guard on else { say(ended); return 0 }
        if let given, UserDefaults.standard.string(forKey: SESSION) != given { say(moved); return 0 }
        let started = UserDefaults.standard.double(forKey: UNTIL)
        // a local extension may keep the app's log elsewhere and sets AppLog.url when it loads; a command-line run loads
        // none by itself, so without this the watch would read a log only other command-line runs write to
        _ = Extensions.all
        var cursor = Cursor()
        while true {
            UserDefaults.standard.synchronize()
            guard on else { say(ended); return 0 }
            let d = UserDefaults.standard
            guard d.double(forKey: UNTIL) == started, given.map({ d.string(forKey: SESSION) == $0 }) ?? true else { say(moved); return 0 }
            cursor.next().forEach(say)
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// The new lines since the last look: the conversation's, the corrector's and the log's notable ones; the ids it
    /// reached kept in the defaults, so a new command or a restarted app goes on from there.
    struct Cursor {
        var dialog: Int64, dialogAt: Int64, correction: Int64, offset: UInt64
        var waits = ""   // the last «notices: waits» count given
        let log = AppLog.url.path
        let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

        init() {
            let d = UserDefaults.standard
            dialog = d.object(forKey: LAST_DIALOG) as? Int64 ?? Watch.maxId("dialog")
            dialogAt = d.object(forKey: LAST_DIALOG_AT) as? Int64 ?? Int64(Date().timeIntervalSince1970 * 1000)
            correction = d.object(forKey: LAST_CORRECTION) as? Int64 ?? Watch.maxId("corrections")
            offset = (try? FileManager.default.attributesOfItem(atPath: AppLog.url.path)[.size] as? UInt64) ?? 0
        }

        private func clip(_ s: String, _ n: Int) -> String { let one = s.replacingOccurrences(of: "\n", with: " / "); return one.count > n ? String(one.prefix(n)) + "…" : one }

        mutating func next() -> [String] {
            var out: [String] = []
            for r in Database.shared.query("select id, at, kind, name, text, session, detail from dialog where id > ? or at > ? order by at, id", [dialog, dialogAt]) {
                guard let id = r["id"] as? Int64 else { continue }
                let ms = r["at"] as? Int64 ?? 0
                dialog = max(dialog, id)
                dialogAt = max(dialogAt, ms)
                let at = Date(timeIntervalSince1970: Double(ms) / 1000)
                let session = r["session"] as? String ?? ""
                // a text block under Clodex's answer (TextBlock): shown, not said; only its size here
                let block = r["kind"] as? String == "assistant" ? r["detail"] as? String ?? "" : ""
                out.append("D\(id) | \(time.string(from: at)) | \(r["kind"] as? String ?? "") | \(clip(r["text"] as? String ?? "", 600))"
                    + (block.isEmpty ? "" : " [block: \(r["name"] as? String ?? ""), \(block.count) chars]")
                    + (session.isEmpty ? "" : " [↗ \(session)]"))
            }
            for r in Database.shared.query("select id, ms, original, corrected, error from corrections where id > ? and source != 'test' order by id", [correction]) {
                guard let id = r["id"] as? Int64 else { continue }
                correction = id
                let error = r["error"] as? String ?? ""
                out.append("C\(id) | \(r["ms"] as? Int64 ?? 0)ms | IN: \(clip(r["original"] as? String ?? "", 300)) | OUT: \(clip(r["corrected"] as? String ?? "", 300))"
                    + (error.isEmpty ? "" : " | error: \(error)"))
            }
            UserDefaults.standard.set(dialog, forKey: LAST_DIALOG)
            UserDefaults.standard.set(dialogAt, forKey: LAST_DIALOG_AT)
            UserDefaults.standard.set(correction, forKey: LAST_CORRECTION)
            // the log's new lines (a shorter file: it was started anew)
            if let h = FileHandle(forReadingAtPath: log) {
                let size = (try? h.seekToEnd()) ?? 0
                if size < offset { offset = 0 }
                if size > offset {
                    try? h.seek(toOffset: offset)
                    let data = (try? h.read(upToCount: Int(size - offset))) ?? Data()
                    // only whole lines: a line being written waits for the next round
                    if let last = data.lastIndex(of: 0x0A) {
                        offset += UInt64(last - data.startIndex + 1)
                        for line in String(decoding: data[..<last], as: UTF8.self).split(separator: "\n").map(String.init) {
                            if line.contains("notices: waits") {
                                let count = line.range(of: #"count=\d+"#, options: .regularExpression).map { String(line[$0]) } ?? ""
                                if count != waits { waits = count; out.append(line) }
                            } else if NOTABLE.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                                out.append(line)
                            }
                        }
                    }
                }
                try? h.close()
            }
            return out
        }
    }

    // MARK: a Codex session: Clodex watches and sends

    /// At launch: the hour's end is watched (resumeEnd), and a Codex session's watching that was on goes on (its ids
    /// kept), for everyone (it stopped at each launch without Developer Mode, though watching left it on 30.11.2026).
    @MainActor static func resume() {
        resumeEnd()
        // a Claude chat watching runs its own command: the changed rules go as a message (queued while it works)
        if on, UserDefaults.standard.string(forKey: CODEX) == nil, let id = session, let s = Executors.find(id), s.kind == .claude {
            let rules = newRules(id)
            if !rules.isEmpty { do { try Executors.send(rules, to: s, strongOnly: false, latest: false) } catch { Log.warn("watch", "new rules not sent", ["error": "\(error)"]) } }
        }
        guard on, let thread = UserDefaults.standard.string(forKey: CODEX) else { return }
        guard let s = Executors.find(thread) else { stop("the watching session is gone"); return }
        do { try Executors.requireStrong(s) } catch {
            stop("the watching session's model is too weak or unknown")
            Conversation.shared.show(String(describing: error), seconds: 10)
            return
        }
        pump.start(thread: s.cli, folder: s.cwd, title: s.title, first: nil, intro: newRules(s.id))
        Log.info("watch", "resumed", ["session": s.id])
    }

    /// The rules again when an update changed them since the watching began (marked given), else "".
    static func newRules(_ id: String) -> String {
        let d = UserDefaults.standard
        guard d.string(forKey: RULES_GIVEN) != given else { return "" }
        d.set(given, forKey: RULES_GIVEN)
        Log.info("watch", "new rules for the watching session", ["session": id])
        return "Clodex was updated and your watching rules changed; from now on they are:\n\(RULES)\n\(fixLine)\n" + Executors.clodexLines(id, name: TITLE)
    }

    static let pump = Pump()
    /// How each message of new lines to a Codex session begins (a stop takes back the ones not taken by it).
    static let LINES_HEAD = "Clodex watch:"

    /// Each second: the new lines are taken; while the thread works (the watching's own turn still running, or a turn
    /// in its rollout) they wait; once it is idle, all that waits goes as one turn.
    final class Pump {
        private let queue = DispatchQueue(label: "clodex.watch")
        private var timer: DispatchSourceTimer?
        private var cursor: Cursor?
        private var waiting: [String] = []
        private var job: Int?   // the last turn sent
        private var thread = "", folder = "", title = ""
        private var intro = ""   // said after the next lines sent (a new session's id), then dropped

        func start(thread: String, folder: String, title: String, first: Int?, intro: String = "") {
            queue.async { [self] in
                timer?.cancel()
                self.thread = thread; self.folder = folder; self.title = title; self.intro = intro
                job = first; waiting = []; cursor = Cursor()
                let t = DispatchSource.makeTimerSource(queue: queue)
                t.schedule(deadline: .now() + 1, repeating: 1)
                t.setEventHandler { [weak self] in self?.tick() }
                t.resume()
                timer = t
            }
        }

        func stop() {
            queue.async { [self] in
                timer?.cancel(); timer = nil; cursor = nil
                if !waiting.isEmpty { Log.info("watch", "lines not sent at the end", ["count": waiting.count]) }
                waiting = []
            }
        }

        private func tick() {
            guard Watch.on else {
                DispatchQueue.main.async { Watch.stop("the hour passed") }
                return
            }
            waiting += cursor?.next() ?? []
            guard !waiting.isEmpty else { return }
            if let job, CodexJobs.running(job) { return }
            if CodexJobs.busy(thread: thread) { return }
            var lines = waiting, left = 0
            while lines.count > 1, lines.reduce(0, { $0 + $1.count + 1 }) > MESSAGE_MAX { lines.removeFirst(); left += 1 }
            let text = "\(LINES_HEAD) \(lines.count) new line\(lines.count == 1 ? "" : "s")"
                + (left > 0 ? " (\(left) older ones left out: too long for one message)" : "") + "\n" + lines.joined(separator: "\n")
                + (intro.isEmpty ? "" : "\n\n" + intro)
            // started on the main thread, as the jobs' other starts (their watching and quiet set are kept there)
            let (thread, folder, title) = (self.thread, self.folder, self.title)
            let started: Result<Int, Error> = onMain {
                Result {
                    guard UserDefaults.standard.string(forKey: CODEX) == thread, let s = Executors.find(thread) else {
                        throw Executors.Failure(description: "The watching session is gone.")
                    }
                    try Executors.requireStrong(s)
                    return try CodexJobs.shared.follow(task: text, thread: thread, folder: folder, title: title, quiet: true)
                }
            }
            switch started {
            case .success(let n):
                job = n
                Log.info("watch", "lines sent", ["count": waiting.count, "left_out": left, "job": n])
                waiting = []; intro = ""
            case .failure(let error):
                // not tried every second (each try is a job and its files): the watching ends, said once
                Log.warn("watch", "lines not sent", ["count": waiting.count, "why": "\(error)"])
                DispatchQueue.main.async {
                    Watch.stop("lines not sent")
                    Conversation.shared.show("Watching stopped: Clodex could not send the session its lines: \(error)", seconds: 10)
                }
            }
        }
    }
}

/// The Watching Prompt's own part (owner 30.11.2026: on the Prompts tab with the other two; then «split it as the
/// others: the general part updated with the app, my own settings only in mine»): the user's own lines, read after
/// Clodex's built-in rules (Watch.DEFAULT_RULES), kept in Application Support/Clodex/watch.md; none — the built-in alone.
enum WatchPrompt {
    static let MAX = 8000
    static let own = OwnPrompt(title: "Watching Prompt", file: "watch.md", max: MAX)
    static var url: URL { own.url }
    static var custom: Bool { !text.isEmpty }
    static var text: String { own.text }
    static func save(_ text: String) throws { try own.save(text) }
}
