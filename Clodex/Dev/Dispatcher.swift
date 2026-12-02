import AppKit
import Foundation

/// The dispatcher (owner 01.12.2026, variant 2' of the dispatcher proposal: «the dispatcher chooses, Clodex
/// delivers»; switched on at once, then «only the dispatcher chooses and distributes»; 02.12.2026: «where you can
/// choose the session yourself, choose it, without the dispatcher» — the brain names the session when it is
/// unambiguous, the dispatcher chooses the rest; no executors' list, no
/// fallback route): one Claude Desktop chat the user picks (Settings → AI → Dispatcher) chooses where a task goes, and
/// Clodex itself delivers the original text by its direct path — Outbox, receipts, the right session id in the task's
/// trailer, notices and an own question closed. The dispatcher never forwards the text on its own: the executor would
/// then report to it instead of Clodex. Only when Clodex asks it to (owner 02.12.2026: a chat that did not start when
/// Clodex opened it) does it send a kept text on unchanged with Claude Desktop's send_message (Forward).
///
/// give_task with no session named: Clodex keeps the task pending (an id and a one-time 128-bit key), sends the
/// dispatcher a short request headed by the Dispatcher Prompt, and the dispatcher answers with
/// `Clodex --route <id> <key> <target> "<why>"` (through the inbox, as --message). A wrong or used key, or an id no
/// longer pending, is refused: nothing is sent twice. No answer within TASK_S: the task stays pending and the model is
/// told once, to ask the owner whether to wait or to name a session (give_task with session and pending takes it
/// over). The pending tasks are kept in the defaults across a restart.
/// hand_fix_to_agent the same way (owner 01.12.2026: no developer session in Settings), a request of kind fix: the
/// dispatcher chooses a strong-model session for Clodex's source folder, the last fix's session given as a hint.
/// Named sessions and answers to a session's question, and ask_codex, never go through it.
/// Watching (the menu's «Watch Clodex», owner 01.12.2026: «it is one and the same task»): the last watching session
/// when it can take messages, with no request at all; else the dispatcher chooses (an existing session, or codex:<folder>
/// for a new Codex session); no answer within WATCH_S or no dispatcher: a new Codex session when Codex's model is
/// strong, else a notice saying why it did not start.
enum Dispatcher {
    static let TASK_S = 180.0, WATCH_S = 120.0
    /// The pending tasks kept across a restart (a watch request is not: its click is gone with the run).
    static let KEPT = "dispatcher_pending"

    /// One request waiting for the dispatcher's answer.
    struct Pending: Codable, Equatable {
        enum Kind: String, Codable { case task, fix, watch }
        let kind: Kind
        let id: String          // 8 hex characters
        var nonce: String       // 128 random bits, hex: the one-time key the answer must carry
        var task = ""
        var details = ""
        var folder = ""
        var question: Int64? = nil
        let created: Double     // seconds since 1970
        var told = false        // the model was told it has not been chosen in time
        var how = ""            // how the request went: "" sent, "queued" (the chat was busy), "outbox" (it was closed)

        static func make(_ kind: Kind, task: String = "", details: String = "", folder: String = "", question: Int64? = nil,
                         now: Date = Date()) -> Pending {
            Pending(kind: kind, id: hex(4), nonce: hex(16), task: task, details: details, folder: folder, question: question,
                    created: now.timeIntervalSince1970)
        }

        var limit: Double { kind == .watch ? WATCH_S : TASK_S }
        func due(_ now: Date) -> Bool { now.timeIntervalSince1970 >= created + limit }
    }

    /// Random bytes as hex (SystemRandomNumberGenerator: the system's secure source).
    static func hex(_ bytes: Int) -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    /// Two keys compared in constant time (their length is no secret).
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count, !x.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    /// The pending requests: each answered once, with its own key.
    struct Book {
        private(set) var pending: [String: Pending] = [:]

        /// Kept until delivered or cancelled (owner 01.12.2026: pending tasks never expire).
        mutating func add(_ p: Pending) { pending[p.id] = p }

        /// The request the answer is for, taken out: its id pending and its key right. A wrong key leaves it pending
        /// (a forged answer must not cancel the real one); nil: refused.
        mutating func take(id: String, nonce: String) -> Pending? {
            guard let p = pending[id], same(p.nonce, nonce) else { return nil }
            pending[id] = nil
            return p
        }

        /// The requests whose time is up and not yet told: a task or a fix stays pending, marked told (a later answer is
        /// still taken); a watch request is taken out (its fallback runs).
        mutating func expired(_ now: Date) -> [Pending] {
            let due = pending.values.filter { $0.due(now) && !$0.told }.sorted { $0.created < $1.created }
            for p in due {
                if p.kind == .watch { pending[p.id] = nil } else { pending[p.id]?.told = true }
            }
            return due
        }

        /// How its request went, once sent.
        mutating func set(_ id: String, how: String) { pending[id]?.how = how }

        /// One request taken out by its id alone: a pending task the owner sends to a named session himself.
        mutating func drop(_ id: String) -> Pending? { pending.removeValue(forKey: id) }
    }

    /// What a request whose time is up does: a task is told to the model (it stays pending); a watch falls back.
    enum Late: Equatable { case tell, watchFallback }
    static func late(_ p: Pending) -> Late { p.kind == .watch ? .watchFallback : .tell }

    /// Where the dispatcher sends it.
    enum Target: Equatable { case session(String), codex(String), ask }

    /// The answer's target: a Claude chat id (local_…), a Codex thread id, codex:<folder> (or new-codex: a new Codex
    /// session, its folder the task's), or ask; nil: not one.
    static func parse(_ target: String) -> Target? {
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased() == "ask" { return .ask }
        if t.lowercased() == "new-codex" { return .codex("") }
        if t.lowercased().hasPrefix("codex:") {
            let folder = String(t.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            return folder.isEmpty || folder.contains("\n") ? nil : .codex(folder)
        }
        if ClaudeDesktop.isChat(t) { return .session(t) }
        if t.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: .regularExpression) != nil { return .session(t) }
        return nil
    }

    /// Whether a tool's task goes to the dispatcher: give_task with no session named (nor opened). hand_fix_to_agent
    /// and ask_codex name their target and never do.
    static func applies(tool: String, named: String, openChat: Bool) -> Bool {
        tool == "give_task" && named.isEmpty && !openChat
    }

    /// The watching's next step: the last watching session when it can take messages (no request at all), else the
    /// dispatcher when it can take one, else the fallback.
    enum WatchStep: Equatable { case last, dispatcher, newCodex, notice }
    static func watchStep(lastUsable: Bool, dispatcherReachable: Bool) -> WatchStep {
        lastUsable ? .last : dispatcherReachable ? .dispatcher : .newCodex
    }
    /// No dispatcher's choice: a new Codex session when Codex can make one with a strong model, else a notice.
    static func watchFallback(codexInstalled: Bool, refusal: String?) -> WatchStep {
        codexInstalled && refusal == nil ? .newCodex : .notice
    }

    /// The request to the dispatcher: its prompt first (an edit counts from the next request), then the task to choose
    /// for (never Executors.userTask: its trailer would hand the executor the dispatcher's id) and the one command to
    /// answer with.
    static func request(_ p: Pending, prompt: String, app: String, holder: String = "", lastWatch: String = "",
                        lastFix: String = "", watching: String = "", codex: Bool = false) -> String {
        let answer = codex ? "route \(p.id) <target> <a short reason>" : "\(app) --route \(p.id) \(p.nonce) <target> \"<a short reason>\""
        let how = codex ? "end your reply with exactly this one line" : "run exactly one command, then end your turn"
        var text = prompt + "\n\n---\n\n"
        if p.kind == .watch {
            text += """
                Clodex asks you to choose the session that watches Clodex for an hour (the user asked from Clodex's \
                menu). It needs a strong model (Opus, Fable, Mythos; Sol, Astra) and must take messages. The last \
                watching session: \(lastWatch.isEmpty ? "none that can take messages" : lastWatch). The last fix of \
                Clodex went to: \(lastFix.isEmpty ? "none known" : lastFix).
                Clodex starts the watching itself. Within \(Int(WATCH_S / 60)) minutes \(how):
                \(answer)
                <target>: a Claude chat id (local_…) or a Codex thread id; codex:<folder> for a new Codex session in that \
                folder when no session fits (never try to start a Claude chat); ask when the user must decide.
                """
            return text
        }
        let details = p.details.count > 4000 ? String(p.details.prefix(4000)) + "…" : p.details
        if p.kind == .fix {
            text += "Clodex asks you to choose the session that changes Clodex's own code: a fix or a change the user asked for. Clodex delivers it itself; you only choose.\n\nProblem: \(p.task)"
        } else {
            text += "Clodex asks you to choose where a task of the user's goes. Clodex delivers the task itself; you only choose.\n\nTask: \(p.task)"
        }
        if !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text += "\nDetails: \(details)" }
        if p.kind == .fix {
            text += "\nClodex's source folder: " + (p.folder.isEmpty ? "none on this Mac" : p.folder)
            text += "\nThe last fix went to: " + (lastFix.isEmpty ? "none known" : lastFix)
            text += "\nIt needs a strong model (Opus, Fable, Mythos; Sol, Astra); prefer the session that already works in that folder; codex:<that folder> for a new Codex session when none fits."
        } else {
            text += "\nFolder: " + (p.folder.isEmpty ? "not given" : p.folder)
        }
        if !holder.isEmpty { text += "\nEditing that folder now: \(holder) (one writer per folder)" }
        if !watching.isEmpty { text += "\nThe session watching Clodex (now or last): \(watching) — never a target, the watching on or off" }
        text += """


            Within \(Int(TASK_S / 60) - 1) minutes \(how):
            \(answer)
            <target>: a Claude chat id (local_…), a Codex thread id, codex:<folder> for a new Codex session in that \
            folder, or ask when the user must decide.
            """
        return text
    }

    // MARK: the running app

    private static var book = Book()

    /// Clodex's binary as an agent runs it.
    static var app: String { Bundle.main.bundleURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") + "/Contents/MacOS/Clodex" }

    // MARK: which session is the dispatcher

    static let TITLE = "Clodex Dispatcher"
    /// A Codex dispatcher made by Clodex itself, once (owner 01.12.2026).
    static let MADE = "dispatcher_codex_made"

    /// A title made for the dispatcher: «Clodex Dispatcher» as a phrase of it.
    static func titled(_ title: String) -> Bool { Executors.fit(TITLE, title) >= 2 }

    /// Why a session cannot be the dispatcher now, or nil (a closed chat can: the outbox opens it).
    @MainActor static func refusal(_ s: AgentSession) -> String? {
        guard s.strong else { return "«\(s.title)» runs \(s.model.isEmpty ? "an unknown model" : Executors.short(s.model)), not a strong model" }
        if !s.blocked.isEmpty { return "«\(s.title)» can't take messages: \(s.blocked)" }
        if s.kind == .claude, let why = SessionState.blockedNow(claude: s.id) { return "«\(s.title)» can't take messages: \(why)" }
        return nil
    }

    /// The dispatcher (owner 01.12.2026): the user's choice in Settings always wins (unusable: none, with why); else the
    /// newest chat titled «Clodex Dispatcher» that can take messages with a strong model. nil: none, and why. The chat
    /// that installed Clodex is not taken (owner 01.12.2026: a separate session, so an executor's long work does not
    /// hold the routing).
    static func pick(setting: String, titled: [AgentSession], find: (String) -> AgentSession?,
                     refusal: (AgentSession) -> String?) -> (AgentSession?, String) {
        if !setting.isEmpty {
            guard let s = find(setting) else { return (nil, "the dispatcher chosen in Settings is not found (archived or gone)") }
            if let why = refusal(s) { return (nil, "the dispatcher " + why) }
            return (s, "")
        }
        if let s = titled.filter({ $0.kind == .claude && Self.titled($0.title) && refusal($0) == nil }).max(by: { $0.updated < $1.updated }) {
            return (s, "")
        }
        return (nil, "no dispatcher is set")
    }

    /// The dispatcher now, read off the main thread where it can be; nil and why.
    @MainActor static func current() async -> (AgentSession?, String) {
        let setting = Settings.shared.dispatcherId
        let titledList = setting.isEmpty ? await Task.detached(priority: .userInitiated) { Executors.quickList().filter { titled($0.title) } }.value : []
        let (s, why) = pick(setting: setting, titled: titledList, find: Executors.find, refusal: refusal)
        // owner 01.12.2026: one found by itself («Clodex Dispatcher») is saved, so the picker shows it
        if let s, Settings.shared.dispatcherId.isEmpty {
            Settings.shared.dispatcherId = s.id
            Log.info("dispatcher", "found and saved", ["session": s.id])
        }
        return (s, why)
    }

    /// At launch: a dispatcher found by itself when none is set, so the hook and the picker have it; with none, the
    /// owner is offered at once to create one (owner 01.12.2026: «if no dispatcher is set, offer to create it at once,
    /// for Claude and Codex»).
    @MainActor static func adopt() {
        guard Settings.shared.dispatcherId.isEmpty else { settled(); return }   // an offer left from before it was set
        Task { @MainActor in
            let (s, _) = await current()
            if s == nil { offer() }
        }
    }

    // MARK: making a dispatcher

    /// The one-time key a new Claude chat registers with (`Clodex --dispatcher-register <key>`): the draft Clodex opened.
    static let OFFER_KEY = "dispatcher_offer_key"

    /// How a dispatcher can be made here, for the model: Claude (a draft the owner sends) and/or Codex (Clodex makes it).
    static func ways(claude: Bool, codex: Bool) -> String {
        [claude ? "in Claude (create_dispatcher with agent claude: a new chat opens in Claude Desktop with its first message filled in, the owner presses Send)" : nil,
         codex ? "in Codex (create_dispatcher with agent codex: Clodex makes the session itself)" : nil].compactMap { $0 }.joined(separator: " or ")
    }
    static var claudeHere: Bool { FileManager.default.fileExists(atPath: "/Applications/Claude.app") }
    static var waysHere: String { ways(claude: claudeHere, codex: CodexJobs.binary != nil) }

    /// The cause of the notice offering to make a dispatcher.
    static let MISSING = "dispatcher missing"

    /// A dispatcher is set (registered, made in Codex, found or chosen in Settings): the offer to make one, if it still
    /// waits, is closed untold (01.12.2026: it stayed after the owner's dispatcher registered).
    static func settled() {
        DispatchQueue.main.async { Notices.shared.close(cause: MISSING, reason: "a dispatcher is set") }
    }

    /// The notice offering to make a dispatcher (none set and none found).
    @MainActor static func offer() {
        let ways = waysHere
        guard !ways.isEmpty else { Log.warn("dispatcher", "none, and neither Claude Desktop nor Codex to make one"); return }
        guard !Notices.shared.waits(cause: MISSING) else { return }   // one offer waits already: not another at each launch
        Notices.shared.add("No dispatcher session is set: it chooses which session takes each task, Clodex fix and watching, and tasks wait until one is. Offer the owner to create one \(ways); on his yes call create_dispatcher.",
                           cause: MISSING, priority: 1)
        Log.info("dispatcher", "offered to make one")
    }

    /// The first message of the new Claude chat: its role, its name and its registration.
    static func draft(key: String, app: String) -> String {
        """
        You are the dispatcher of Clodex for Mac, the user's voice secretary: you only choose which agent session takes \
        each task, Clodex fix and watching; Clodex sends you a request with your rules each time.
        Now, once: name this chat «\(TITLE)» (set_session_title, if you have it), then run
        \(app) --dispatcher-register \(key)
        and reply «ready». Do nothing else until a request comes.
        """
    }

    /// Where a new dispatcher works (owner 01.12.2026: «don't use my folders; Clodex works on my Mac as for everyone»):
    /// a Claude chat in the home folder (it only reads), a Codex session in Clodex's own folder (a new Codex session
    /// may not have the home folder: all of it would be writable).
    static var claudeFolder: String { NSHomeDirectory() }
    static var codexFolder: String { CodexJobs.ownFolder("Dispatcher") }

    /// Opens Claude Desktop's new chat with the draft filled in (Clodex cannot start a Claude chat itself: the owner
    /// presses Send). "" when opened, else why not.
    @MainActor static func openClaudeDraft() -> String {
        let key = hex(16)
        UserDefaults.standard.set(key, forKey: OFFER_KEY)
        var c = URLComponents()
        c.scheme = "claude"; c.host = "code"; c.path = "/new"
        c.queryItems = [URLQueryItem(name: "q", value: draft(key: key, app: app)), URLQueryItem(name: "folder", value: claudeFolder)]
        guard let url = c.url, NSWorkspace.shared.open(url) else { return "Claude Desktop did not open a new chat (is it installed?)" }
        Log.info("dispatcher", "claude draft opened", ["folder": claudeFolder])
        return ""
    }

    /// create_dispatcher: a Claude draft or a Codex session made by Clodex; the text for the model.
    @MainActor static func create(_ agent: String) -> String {
        if agent == "codex" {
            UserDefaults.standard.set(false, forKey: MADE)   // the owner asked for it: made again if one was before
            if let refused = makeCodex() { return "Not made: \(refused). Tell the owner in a sentence." }
            return "Clodex is making a Codex session «\(TITLE)» as the dispatcher in Clodex's own folder (\(ExecutorMap.tilde(codexFolder))); it is chosen once Codex has made it (within a minute). Tell the owner in a few words."
        }
        let failed = openClaudeDraft()
        if !failed.isEmpty { return "Not opened: \(failed). Tell the owner in a sentence." }
        return "A new chat is open in Claude Desktop in the home folder with its first message filled in: the owner presses Send there; it names itself «\(TITLE)» and registers, and you get an event when it is ready. Tell him in a sentence."
    }

    /// `--dispatcher-register <key>` from the new chat: its id becomes the dispatcher when the key is the draft's
    /// (single use, compared in constant time; any other session or key is refused).
    @MainActor static func register(key: String, session: String) {
        let want = UserDefaults.standard.string(forKey: OFFER_KEY) ?? ""
        guard !want.isEmpty, same(want, key), ClaudeDesktop.isChat(session) else {
            Log.warn("dispatcher", "register refused", ["session": session]); return
        }
        UserDefaults.standard.removeObject(forKey: OFFER_KEY)
        Settings.shared.dispatcherId = session
        Log.info("dispatcher", "registered", ["session": session])
        tell("The new dispatcher chat registered itself and is set. Tell the owner in a few words that the dispatcher is ready.")
    }

    /// For the hook and the model's line: the dispatcher set or found and saved; "" — none.
    static var known: String { UserDefaults.standard.string(forKey: Settings.Key.dispatcher) ?? "" }

    /// Settings → AI → Dispatcher's line under the picker; "" when one is chosen.
    @MainActor static var settingsHint: String {
        guard Settings.shared.dispatcherId.isEmpty else { return "" }
        return "None chosen: tasks wait until one is. Create one below, or choose a chat with a strong model."
    }
    @MainActor static var settingsHintWarns: Bool { Settings.shared.dispatcherId.isEmpty }

    /// The request sent to the dispatcher (a Claude chat: now, or through the outbox when closed; a Codex thread: its
    /// next turn, its end not told); how it went: "", "queued" or "outbox". Throws when not sent.
    @MainActor private static func send(_ text: String, to s: AgentSession, line: String) throws -> String {
        if s.kind == .codex {
            guard CodexJobs.binary != nil else { throw Executors.Failure(description: CodexJobs.MISSING) }
            let busy = CodexJobs.busy(thread: s.cli)
            _ = try CodexJobs.shared.follow(task: text, thread: s.cli, folder: s.cwd, title: s.title, quiet: true) { _, ok, last in
                DispatchQueue.main.async { Task { @MainActor in await codexEnded(ok, last) } }
            }
            Conversation.shared.note(line + (busy ? " · queued" : ""), session: s.id)
            return busy ? "queued" : ""
        }
        if Outbox.waits(s) { _ = Outbox.keep(text, to: s, detail: line); return "outbox" }
        let queued = try Executors.send(text, to: s, strongOnly: false, latest: false)
        Conversation.shared.note(line + (queued ? " · queued" : ""), session: s.id)
        return queued ? "queued" : ""
    }

    /// A Codex user's dispatcher is being made: the requests waiting for it.
    private static var making = false

    /// Makes the Codex dispatcher once (owner 01.12.2026): a thread «Clodex Dispatcher» in Clodex's own folder,
    /// its first turn the Dispatcher Prompt; its id becomes the dispatcher once Codex has made it, and the
    /// requests waiting for it go then. nil: being made; else why it is not (Codex missing, its model weak, made before).
    @MainActor private static func makeCodex() -> String? {
        if making { return nil }
        guard !UserDefaults.standard.bool(forKey: MADE) else { return "Clodex made a Codex dispatcher before and it is gone" }
        guard CodexJobs.binary != nil else { return "Codex is not installed" }
        if let why = Watch.newCodexRefusal(CodexApp.defaultModel()) { return why }
        let folder = codexFolder
        making = true
        UserDefaults.standard.set(true, forKey: MADE)
        let job = CodexJobs.shared.start(task: DispatcherPrompt.full + "\n\nReply «ready» and wait for Clodex's requests.", folder: folder,
                                         name: TITLE, quiet: true, own: true)
        Log.info("dispatcher", "making a codex dispatcher", ["job": job, "folder": folder])
        DispatchQueue.global(qos: .utility).async {
            var thread = ""
            for _ in 0..<120 where thread.isEmpty {   // a minute
                thread = (try? String(contentsOf: CodexJobs.file(job, "thread"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if thread.isEmpty { Thread.sleep(forTimeInterval: 0.5) }
            }
            DispatchQueue.main.async {
                making = false
                guard !thread.isEmpty else {
                    Log.warn("dispatcher", "codex dispatcher not made", ["job": job])
                    tell("Clodex could not make the Codex dispatcher within a minute. The tasks waiting for it stay pending: ask the owner to choose a dispatcher (Settings → AI → Dispatcher) or to name a session for each.")
                    return
                }
                if Settings.shared.dispatcherId.isEmpty { Settings.shared.dispatcherId = thread }
                Log.info("dispatcher", "codex dispatcher made", ["session": thread])
                Task { @MainActor in await sendWaiting() }
            }
        }
        return nil
    }

    /// The requests kept while the dispatcher was being made, sent now.
    @MainActor private static func sendWaiting() async {
        let (dispatcher, why) = await current()
        for p in book.pending.values where p.how == "waiting" {
            guard let dispatcher else { Log.warn("dispatcher", "waiting request not sent", ["why": why]); return }
            do {
                book.set(p.id, how: try send(request(p, prompt: DispatcherPrompt.full, app: app, lastFix: lastFix(), codex: dispatcher.kind == .codex), to: dispatcher,
                                              line: "→ Dispatcher · choosing"))
            } catch { Log.warn("dispatcher", "waiting request not sent", ["error": "\(error)"]) }
        }
        kept()
    }

    /// give_task's task (or hand_fix_to_agent's fix) to the dispatcher: kept pending, the request sent; the text for the
    /// model.
    @MainActor static func give(_ kind: Pending.Kind = .task, task: String, details: String, folder: String, question: Int64?) async -> String {
        let what = kind == .fix ? "fix (then hand_fix_to_agent" : "task (then give_task"
        let (dispatcher, why) = await current()
        // while the Codex dispatcher is being made the task waits for it (below), not refused
        if dispatcher == nil && !making {
            Log.info("dispatcher", "none to ask", ["why": why])
            let ways = Settings.shared.dispatcherId.isEmpty ? waysHere : ""
            if !ways.isEmpty {
                return "Not sent: \(why). Offer the owner to create a dispatcher session \(ways); meanwhile he can name the session for this \(what) with session)."
            }
            Highlight.shared.show("Dispatcher", tab: "AI")
            return "Not sent: \(why) (Settings are open at Dispatcher). Tell the owner in a sentence and ask him to name the session for this \(what) with session) or to choose a dispatcher there."
        }
        // off the main thread: the folder's path and its holder (the edits' table, git)
        let (path, holder) = await Task.detached(priority: .userInitiated) { () -> (String, String) in
            let f = folder.trimmingCharacters(in: .whitespacesAndNewlines)
            let path = f.isEmpty ? "" : (f.hasPrefix("/") || f.hasPrefix("~") ? ExecutorMap.expand(f) : ExecutorMap.project(f) ?? f)
            var holder = ""
            // not the watching session: its small fixes, committed at once, are no reason to give it a task
            if path.hasPrefix("/"), !AreaClaims.tooWide(path), let h = AreaClaims.holders(of: [path]).first(where: { $0.session != Watch.watcher }) {
                holder = (Executors.find(h.session).map { "«\($0.title)» " } ?? "") + "id \(h.session), \(h.why)"
            }
            return (path, holder)
        }.value
        var p = Pending.make(kind, task: task, details: details, folder: path.hasPrefix("/") ? ExecutorMap.tilde(path) : path, question: question)
        guard let dispatcher else {   // the Codex dispatcher is being made: the request goes once it is
            p.how = "waiting"
            add(p)
            timer(p)
            Conversation.shared.note("→ Dispatcher · making a Codex session «\(TITLE)»", detail: Brain.sent(task, details))
            return "No dispatcher yet: Clodex is making a Codex session «\(TITLE)» to be it (once). The \(kind == .fix ? "fix" : "task") waits for it (pending \(p.id)); where it went comes later as an event. Tell the owner in a few words."
        }
        do {
            p.how = try send(request(p, prompt: DispatcherPrompt.full, app: app, holder: holder, lastFix: lastFix(), watching: Watch.watcher ?? "",
                                     codex: dispatcher.kind == .codex), to: dispatcher,
                             line: kind == .fix ? "→ Dispatcher · choosing a session for the fix" : "→ Dispatcher · choosing")
        } catch {
            Log.warn("dispatcher", "request not sent", ["error": "\(error)"])
            return "Not sent: the dispatcher «\(dispatcher.title)» did not take the request (\(error)). Tell the owner in a sentence and ask him to name the session for this \(what) with session)."
        }
        add(p)
        Log.info("dispatcher", "choosing", ["id": p.id, "dispatcher": dispatcher.id, "how": p.how])
        timer(p)
        // an idle dispatcher answers in seconds (01.12.2026: 4.3 s): its choice is given to this turn, said once, not
        // told again as a notice after it (the owner had to say yes to hear what the dialog already showed)
        if p.how.isEmpty, let said = await quickChoice(p.id) { return said }
        // its chat was closed: the request reaches it only once Claude Desktop starts the chat (02.12.2026: «passed on to
        // the dispatcher» was said, and 17 s later the chat had not started at Claude Desktop's cap of loaded chats)
        if p.how == "outbox" {
            return "Not passed on yet: the dispatcher's chat «\(dispatcher.title)» was closed, and Clodex is opening it to give it this \(kind == .fix ? "fix" : "task") (pending \(p.id)). Say only that it is on its way to the dispatcher, never that it was passed on or delivered: you get an event once the dispatcher chose, or a notice if its chat does not start."
        }
        return "The dispatcher «\(dispatcher.title)» is choosing where this \(kind == .fix ? "fix" : "task") goes (pending \(p.id)); Clodex then delivers the text itself and you get an event saying where it went. Say in a few words that it is on its way."
    }

    /// The last fix's session as the request names it, or "".
    @MainActor private static func lastFix() -> String {
        let id = UserDefaults.standard.string(forKey: Brain.FIX_LAST) ?? ""
        return id.isEmpty ? "" : (Executors.find(id).map { "«\($0.title)» (\($0.about), id \(id))" } ?? "id \(id)")
    }

    private static func add(_ p: Pending) {
        book.add(p)
        kept()
    }

    /// The menu's «Watch Clodex» (owner 01.12.2026): the last watching session, else the dispatcher, else a new Codex
    /// session or a notice.
    @MainActor static func watch() { Task { @MainActor in await watching() } }

    @MainActor private static func watching() async {
        let lastId = UserDefaults.standard.string(forKey: Watch.LAST) ?? ""
        let last = usable(lastId)
        let (dispatcher, why) = last == nil ? await current() : (nil, "")
        switch watchStep(lastUsable: last != nil, dispatcherReachable: dispatcher != nil) {
        case .last:
            guard let s = last else { return }
            do {
                try Watch.start(s, show: true, failed: watchFailed(s))
                Conversation.shared.note("👁 Watching · \(s.title)", session: s.id)
            } catch {
                Log.info("dispatcher", "watch: the last session refused", ["error": "\(error)"])
                watchByFallback("«\(s.title)», the last watching session, can't watch: \(error)")
            }
        case .dispatcher:
            guard let dispatcher else { return }
            var p = Pending.make(.watch)
            do {
                p.how = try send(request(p, prompt: DispatcherPrompt.full, app: app,
                                         lastWatch: lastId.isEmpty ? "" : (Executors.find(lastId).map { "«\($0.title)», which can't watch now" } ?? ""),
                                         lastFix: lastFix(), codex: dispatcher.kind == .codex),
                                 to: dispatcher, line: "→ Dispatcher · choosing a watching session")
            } catch {
                Log.warn("dispatcher", "watch request not sent", ["error": "\(error)"])
                watchByFallback("the dispatcher did not take the request: \(error)")
                return
            }
            add(p)
            Log.info("dispatcher", "choosing a watching session", ["id": p.id])
            timer(p)
        case .newCodex, .notice:
            watchByFallback(lastId.isEmpty ? why : "the last watching session can't take messages, and \(why)")
        }
    }

    /// A session that can watch: found, a strong model, taking messages.
    @MainActor private static func usable(_ id: String) -> AgentSession? {
        guard !id.isEmpty, let s = Executors.find(id), s.strong, s.blocked.isEmpty else { return nil }
        if s.kind == .claude, SessionState.blockedNow(claude: s.id) != nil { return nil }
        return s
    }

    private static func timer(_ p: Pending) {
        let left = max(1, p.created + p.limit - Date().timeIntervalSince1970)
        DispatchQueue.main.asyncAfter(deadline: .now() + left) { Task { @MainActor in late() } }
    }

    /// The requests whose time is up: a task becomes an open question for the owner (it stays pending), a watch falls
    /// back.
    @MainActor static func late() {
        let due = book.expired(Date())
        guard !due.isEmpty else { return }
        kept()
        for p in due {
            Log.warn("dispatcher", "no answer in time", ["id": p.id, "kind": p.kind.rawValue])
            switch late(p) {
            case .watchFallback: watchByFallback("the dispatcher did not choose within \(Int(WATCH_S / 60)) minutes")
            case .tell:
                var why = p.how == "queued" ? " (its chat was busy: the request waited in its queue)"
                    : p.how == "outbox" ? " (its chat was closed: Clodex opened it for the request)"
                    : p.how == "waiting" ? " (the dispatcher was still being made)" : ""
                if let blocked = SessionState.blockedNow(claude: Settings.shared.dispatcherId) { why += " (now: \(blocked))" }
                ask(p, why: " within \(Int(TASK_S / 60)) minutes" + why)
            }
        }
    }

    /// Options the owner answers a pending task's question with.
    static let OPTIONS = ["Send it to a session I name", "Wait for the dispatcher", "Cancel it"]

    /// The open question about a pending task (owner 01.12.2026: «the dispatcher hasn't chosen» becomes an open
    /// question): its text (a short summary) and its context (the whole task, and how to answer).
    static func question(_ p: Pending, why: String) -> (text: String, context: String) {
        let what = p.kind == .fix ? "fix of Clodex" : "task"
        let short = p.task.count > 120 ? String(p.task.prefix(120)) + "…" : p.task
        let whole = Brain.sent(p.task, p.details)
        return ("The dispatcher has not chosen where the \(what) «\(short)» goes\(why). Send it to a session you name, wait for the dispatcher, or cancel it?",
                "Pending \(p.id). The whole \(what): " + (whole.count > 3000 ? String(whole.prefix(3000)) + "…" : whole)
                + "\nAnswer it with decision «session: <its name or id>», «wait» or «cancel».")
    }

    /// The pending task put to the owner as an open question (kept across a restart: the questions' table).
    @MainActor static func ask(_ p: Pending, why: String) {
        let (text, context) = question(p, why: why)
        let project = p.kind == .fix ? "Clodex" : p.folder.isEmpty ? "all projects" : (ExecutorMap.expand(p.folder) as NSString).lastPathComponent
        let id = Questions.askAboutPending(p.id, project: project, text: text, context: context, options: OPTIONS)
        Conversation.shared.note("Dispatcher has not chosen yet · question \(id.map(String.init) ?? "not saved")", detail: Brain.sent(p.task, p.details))
    }

    /// Options of the question about the dispatcher's choice that is closed and can be compacted first (owner
    /// 02.12.2026: «send it, or compact first and then send»).
    static let COMPACT_OPTIONS = ["Send it now", "Compact it first, then send", "Send it to a session I name", "Cancel it"]

    /// The dispatcher chose a closed session that can be compacted: the task waits (a fresh key) and the owner is asked,
    /// with its context size, whether to send now or compact it first. His answer is the decision (a delivery the owner
    /// chose is not offered again).
    @MainActor private static func askCompact(_ p: Pending, _ s: AgentSession, _ c: SessionReader.Context, via: String) {
        var again = p
        again.told = true
        restore(again)
        let what = p.kind == .fix ? "fix of Clodex" : "task"
        let short = p.task.count > 120 ? String(p.task.prefix(120)) + "…" : p.task
        let whole = Brain.sent(p.task, p.details)
        let text = "The dispatcher chose «\(s.title)» (\(s.agent)) for the \(what) «\(short)»\(via). That session is closed and its context is \(c.size): Clodex can compact it first (about two minutes; it cannot be undone). Send it now, compact it first and then send, send it to another session, or cancel it?"
        let context = "Pending \(p.id), session \(s.id). The whole \(what): " + (whole.count > 3000 ? String(whole.prefix(3000)) + "…" : whole)
            + "\nAnswer it with decision «session: \(s.id)» (send now), «compact: \(s.id)» (compact first, then send), «session: <another name or id>», «wait» or «cancel»."
        let project = p.kind == .fix ? "Clodex" : p.folder.isEmpty ? "all projects" : (ExecutorMap.expand(p.folder) as NSString).lastPathComponent
        let id = Questions.askAboutPending(p.id, project: project, text: text, context: context, options: COMPACT_OPTIONS)
        Log.info("dispatcher", "compact first? asked", ["id": p.id, "session": s.id, "tokens": c.tokens ?? -1])
        Conversation.shared.note("Dispatcher chose «\(s.title)» · compact first? question \(id.map(String.init) ?? "not saved")" + c.chip, session: s.id, detail: whole)
    }

    /// The owner's answer to a pending task's question, as the decision gives it.
    enum Choice: Equatable { case session(String), compact(String), wait, cancel }
    static func choice(_ decision: String) -> Choice? {
        let d = decision.trimmingCharacters(in: .whitespacesAndNewlines)
        switch d.lowercased() {
        case "wait": return .wait
        case "cancel": return .cancel
        default:
            for (prefix, make) in [("session:", Choice.session), ("compact:", Choice.compact)] where d.lowercased().hasPrefix(prefix) {
                let name = String(d.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? nil : make(name)
            }
            return nil
        }
    }

    /// The owner's answer to the question about pending task `id` (Questions' answer path): the question's next state
    /// ("open" — it stays, "answered" — closed) and the text for the model. A session named is found by Executors.named;
    /// none or several: the model asks him.
    @MainActor static func answered(pending id: String, decision: String) -> (state: String, text: String) {
        guard let c = choice(decision) else {
            return ("open", "Not handled: give the decision as «session: <its name or id>», «compact: <its name or id>» (when the question offers it), «wait» or «cancel». The question stays open.")
        }
        guard let p = book.pending[id] else {
            return ("answered", "That task is no longer pending (delivered or cancelled before): the question is closed. Say so in a sentence.")
        }
        switch c {
        case .wait:
            return ("open", "It stays pending: the dispatcher's answer is still taken, and the question stays open. Say so in a few words.")
        case .cancel:
            _ = book.drop(id)
            kept()
            Outbox.withdraw(route: id)
            Conversation.shared.note("✕ Dispatcher · pending \(id) cancelled", detail: Brain.sent(p.task, p.details))
            Log.info("dispatcher", "pending cancelled by the owner", ["id": id])
            return ("answered", "Cancelled: the \(p.kind == .fix ? "fix" : "task") goes nowhere. Say so in a few words.")
        case .session(let name), .compact(let name):
            var first = false
            if case .compact = c { first = true }
            // compacting is the owner's own word, given in his turn (critic 02.12.2026)
            if first && !Brain.shared.turnByOwner {
                return ("open", "Not handled: compacting first is decided only by the owner's own answer. The question stays open.")
            }
            let found = Executors.named(name)
            guard found.count == 1 else {
                return ("open", found.isEmpty
                    ? "Not sent: no session named «\(name)» among this Mac's sessions of the last 30 days. Ask the owner for its name as shown there; the question stays open."
                    : "Not sent: \(found.count) sessions fit «\(name)»:\n" + Executors.listed(found) + "\nAsk the owner which one, then answer again with its id; the question stays open.")
            }
            let s = found[0]
            _ = book.drop(id)
            kept()
            Outbox.withdraw(route: id)
            Task { @MainActor in await deliver(p, .session(s.id), why: "the owner's choice", by: "the owner", compact: first ? .first : .now) }
            return ("answered", first ? "Compacting «\(s.title)» first, then sending it; both come as events. Say so in a few words."
                                      : "Sending it to «\(s.title)»; where it went comes as an event. Say so in a few words.")
        }
    }

    /// A pending task the owner sends to a named session himself (give_task's pending): taken out before the delivery,
    /// so the dispatcher's later answer is refused.
    @MainActor static func settle(_ id: String) -> Pending? {
        guard let p = book.drop(id.trimmingCharacters(in: .whitespaces)) else { return nil }
        kept()
        Outbox.withdraw(route: p.id)
        Log.info("dispatcher", "pending settled by a named session", ["id": p.id])
        return p
    }

    /// The named delivery failed: the task waits again, with a new key (the old answer stays used).
    @MainActor static func restore(_ p: Pending) {
        var p = p
        p.nonce = hex(16)
        add(p)
    }

    /// The dispatcher's answer (`Clodex --route`, through the inbox): checked, then delivered by Clodex.
    @MainActor static func routed(id: String, nonce: String, target: String, why given: String) async {
        guard let p = book.take(id: id, nonce: nonce) else {
            Log.warn("dispatcher", "route refused", ["id": String(id.prefix(16)), "pending": book.pending[id] != nil])
            return
        }
        kept()
        Outbox.withdraw(route: p.id)
        await handle(p, target: target, why: given)
    }

    /// A Codex dispatcher's answer: the line «route <id> <target> <why>» in its turn's last message (owner 01.12.2026:
    /// Clodex reads it from its own job, so no key is needed); nil — none.
    static func codexAnswer(_ last: String) -> (id: String, target: String, why: String)? {
        for line in last.components(separatedBy: .newlines).reversed() {
            let t = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "`*"))
            guard let r = t.range(of: #"^route\s+([0-9a-f]{8})\s+(\S+)\s*(.*)$"#, options: .regularExpression) else { continue }
            let parts = String(t[r]).split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 3 else { continue }
            return (parts[1], parts[2], parts.count > 3 ? parts[3].trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) : "")
        }
        return nil
    }

    /// The Codex dispatcher's turn ended: its answer taken, if it gave one for a request still pending.
    @MainActor private static func codexEnded(_ ok: Bool, _ last: String) async {
        guard let a = codexAnswer(last) else {
            Log.warn("dispatcher", "codex dispatcher gave no route line", ["ok": ok, "chars": last.count])
            return
        }
        guard let p = book.drop(a.id) else { Log.warn("dispatcher", "codex route refused: not pending", ["id": a.id]); return }
        kept()
        await handle(p, target: a.target, why: a.why)
    }

    /// The dispatcher's choice for a request taken out of the book.
    @MainActor private static func handle(_ p: Pending, target: String, why given: String) async {
        // whole: cut at 160 it lost the very part the owner asked about (02.12.2026), and no limit without his yes
        let why = given.trimmingCharacters(in: .whitespacesAndNewlines)
        Log.info("dispatcher", "route", ["id": p.id, "kind": p.kind.rawValue, "target": String(target.prefix(80))])
        if p.kind == .watch { watchRouted(parse(target), why: why); return }
        // owner 02.12.2026: the architecture review went to the watching session — «it must not get such tasks, the
        // watching itself stops»
        if case .session(let s)? = parse(target), s == Watch.watcher {
            back(p, "it chose the session watching Clodex, which takes no tasks", via: why.isEmpty ? "" : " (dispatcher: \(why))")
            return
        }
        switch parse(target) {
        case nil: back(p, "its answer was not understood («\(target.prefix(80))»)", via: "")
        case .ask: back(p, "it asks the owner to choose", via: why.isEmpty ? "" : " (dispatcher: \(why))")
        case let t?: await deliver(p, t, why: why, by: "dispatcher")
        }
    }

    /// Not delivered: the task waits again (a fresh key) and becomes the owner's open question.
    @MainActor private static func back(_ p: Pending, _ what: String, via: String) {
        var again = p
        again.told = true
        restore(again)
        ask(again, why: ": \(what)\(via)")
    }

    /// A pending task delivered to the session or the new Codex session chosen (by the dispatcher or the owner); its
    /// question closed. A fix goes as hand_fix sends it, refused when the session's model is weak.
    /// The dispatcher's own choice of a closed session that can be compacted is asked first (askCompact); compact: the
    /// owner's choice.
    @MainActor static func deliver(_ p: Pending, _ target: Target, why: String, by: String, compact: SessionCompact.Compact = .now) async {
        let via = " (\(by == "dispatcher" ? "dispatcher: " : "")\(why.isEmpty ? "no reason given" : why))"
        let (what, chooser) = (p.kind == .fix ? "fix" : "task", by == "dispatcher" ? "The dispatcher" : "The owner")
        let tool = p.kind == .fix ? "hand_fix_to_agent" : "give_task"
        let probe = await Task.detached(priority: .userInitiated) { SessionState.Probe.now() }.value
        switch target {
        case .ask: back(p, "it asks the owner to choose", via: via)
        case .session(let sid):
            var result = "", routed: Routed?
            if p.kind == .fix {
                guard let s = Executors.named(sid).first ?? Executors.find(sid) else { back(p, "the choice \(sid) is not found", via: via); return }
                if let refusal = fixRefusal(model: s.model, kind: s.kind == .claude ? "claude" : "codex") { back(p, "the choice «\(s.title)» \(refusal)", via: via); return }
                if let why = SessionState.refusal(s, probe) { back(p, "the choice «\(s.title)» can't take messages: \(why)", via: via); return }
                if by == "dispatcher", let c = SessionCompact.offerable(s) { askCompact(p, s, c, via: via); return }
                (result, routed) = Brain.fix(to: s, problem: p.task, details: p.details, via: via, compact: compact)
            } else {
                if by == "dispatcher", let s = Executors.find(sid) ?? Executors.named(sid).first, SessionState.refusal(s, probe) == nil,
                   let c = SessionCompact.offerable(s) {
                    askCompact(p, s, c, via: via); return
                }
                let handed = Brain.giveTask(toSession: sid, task: p.task, details: p.details, probe: probe, via: via, compact: compact)
                (result, routed) = (handed.result, handed.routed)
            }
            guard let to = routed else { back(p, "the choice \(sid) could not take it — \(result)", via: via); return }
            let told = settled(result, to: to, p: p)
            report(p.id, "\(chooser) chose «\(to.title)» for the \(what) «\(p.task)»\(via). \(told) Tell the owner in a few words where it went and why.", session: sid)
        case .codex(let given):
            let folder = given.isEmpty ? p.folder : given
            guard !folder.isEmpty else { back(p, "a new Codex session, but no folder", via: via); return }
            // checked here: askCodex would report a job started and the task would be closed while Codex refused it
            guard CodexJobs.project(folder) != nil else {
                back(p, "a new Codex session in \(folder), which is not a project folder inside the home folder (not the home itself, not Library)", via: via); return
            }
            let text = p.kind == .fix ? Executors.fixTask(problem: p.task, details: p.details) : Executors.userTask(task: p.task, details: p.details)
            let r = await Brain.askCodex(task: text, folder: folder, fresh: true, via: via)
            let told = settled(r.result, to: r.routed, p: p)
            report(p.id, "\(chooser) gave the \(what) «\(p.task)» to a new Codex session in \(folder)\(via). \(told) Tell the owner in a few words where it went and why.")
        }
    }

    /// Why a session's model may not change Clodex's code (owner 28.11.2026: a strong model only), or nil.
    static func fixRefusal(model: String, kind: String) -> String? {
        Executors.strong(model) ? nil : "runs \(model.isEmpty ? "an unknown model" : Executors.short(model)); a fix of Clodex needs "
            + (kind == "codex" ? "Sol or Astra" : "Opus, Fable or Mythos")
    }

    /// The delivery noted and an own question closed; the text for the model.
    @MainActor private static func settled(_ result: String, to: Routed, p: Pending) -> String {
        delivered(to.id)
        Questions.closePending(p.id, to: to.title)
        if let q = p.question, Questions.settledByTask(q, to: to.title) { return result + " Your question \(q) is closed." }
        return result
    }

    /// The watch request's answer: the session chosen started (shown), a new Codex session, or the fallback.
    @MainActor private static func watchRouted(_ target: Target?, why: String) {
        let via = why.isEmpty ? "" : " (dispatcher: \(why))"
        switch target {
        case .session(let id):
            guard let s = Executors.find(id) else { watchByFallback("the dispatcher's choice \(id) is not found"); return }
            do {
                try Watch.start(s, show: true, failed: watchFailed(s))
                Conversation.shared.note("👁 Watching · \(s.title)" + via, session: s.id)
            } catch {
                watchByFallback("the dispatcher's choice «\(s.title)» can't watch: \(error)")
            }
        case .codex(let folder):
            Watch.startNewCodex(show: true, folder: folder.isEmpty ? nil : folder) { notice("Watching Clodex did not start in a new Codex session, the dispatcher's choice: \($0)") }
            Conversation.shared.note("👁 Watching · a new Codex session" + via)
        case .ask:
            notice("Watching Clodex did not start: the dispatcher asks you to choose the session\(via). Choose it with the dispatcher, then use the menu again.")
        case nil:
            watchByFallback("the dispatcher's answer was not understood")
        }
    }

    /// No session from the last watching or the dispatcher: a new Codex session when Codex's model is strong, else a
    /// notice with why.
    @MainActor static func watchByFallback(_ why: String) {
        let installed = CodexJobs.binary != nil, refusal = Watch.newCodexRefusal(CodexApp.defaultModel())
        switch watchFallback(codexInstalled: installed, refusal: refusal) {
        case .newCodex:
            Log.info("dispatcher", "watch: a new codex session", ["why": why])
            Watch.startNewCodex(show: true) { notice("Watching Clodex did not start in a new Codex session: \($0)") }
            Conversation.shared.note("👁 Watching · a new Codex session (\(why))")
        default:
            notice("Watching Clodex did not start: \(why); and " + (installed ? refusal ?? "" : "Codex is not installed for a new session") + ".")
        }
    }

    private static func watchFailed(_ s: AgentSession) -> (String) -> Void {
        { why in notice("Watching Clodex did not start in «\(s.title)»: \(why)") }
    }

    /// The owner told, as a notice (no model turn).
    private static func notice(_ text: String) {
        Log.info("dispatcher", "watch not started", ["why": String(text.prefix(160))])
        Notices.shared.add(text, cause: "Watching Clodex", priority: 1)
    }

    /// An event for Clodex's model: said to the owner as a notice.
    private static func tell(_ text: String, session: String = "") {
        Brain.shared.ask(["role": "developer", "content": text], session: session)
    }

    /// How long the turn that sent a request to an idle dispatcher waits for its choice before going on.
    static let QUICK_S = 12.0
    /// The requests whose sending turn still waits (`quickChoice`), and what their delivery said for it.
    private static var quick: Set<String> = []
    private static var quickSaid: [String: String] = [:]

    /// The delivery's words for the turn that waits for this request, or nil when no answer came within QUICK_S (the
    /// delivery then tells the model as an event, as before).
    @MainActor private static func quickChoice(_ id: String) async -> String? {
        quick.insert(id)
        defer { quick.remove(id); quickSaid[id] = nil }
        let end = Date().addingTimeInterval(QUICK_S)
        while Date() < end {
            if let said = quickSaid[id] { return said }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return quickSaid[id]
    }

    /// A delivery's words: to the turn still waiting for this request, else as an event.
    @MainActor private static func report(_ id: String, _ text: String, session: String = "") {
        if quick.contains(id) { quickSaid[id] = text; Log.info("dispatcher", "choice said in the sending turn", ["id": id]); return }
        tell(text, session: session)
    }

    /// The sessions the dispatcher delivered to lately (owner 01.12.2026: read_session may read them), the newest last.
    static let DELIVERED = "dispatcher_delivered"
    static func delivered(_ id: String) {
        guard id.hasPrefix("local_") || parse(id) != nil else { return }
        var list = (UserDefaults.standard.stringArray(forKey: DELIVERED) ?? []).filter { $0 != id }
        list.append(id)
        UserDefaults.standard.set(Array(list.suffix(20)), forKey: DELIVERED)
    }

    /// The pending tasks to the defaults (the watch requests are not kept).
    private static func kept() {
        let tasks = book.pending.values.filter { $0.kind != .watch }
        if tasks.isEmpty { UserDefaults.standard.removeObject(forKey: KEPT); return }
        UserDefaults.standard.set(try? JSONEncoder().encode(tasks), forKey: KEPT)
    }

    /// At launch (before the inbox is read): the tasks pending before the restart wait on for their answer; those past
    /// their time and not yet told are told a few seconds after the launch.
    @MainActor static func resume() {
        guard let data = UserDefaults.standard.data(forKey: KEPT),
              let list = try? JSONDecoder().decode([Pending].self, from: data), !list.isEmpty else { return }
        let now = Date()
        Log.info("dispatcher", "pending from before the restart", ["count": list.count, "due": list.filter { $0.due(now) && !$0.told }.count])
        for p in list where p.kind != .watch {
            book.add(p)
            let left = max(5, p.created + p.limit - now.timeIntervalSince1970)
            DispatchQueue.main.asyncAfter(deadline: .now() + left) { Task { @MainActor in late() } }
        }
    }

    // MARK: checks

    /// --dispatcher-test: the rules, without sending anything (the user's own Dispatcher Prompt put back).
    static func selfTest() -> [String] {
        var failed: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { failed.append(what) } }
        let now = Date()

        // a pending task: an id of 8 hex characters, a 128-bit key
        var b = Book()
        let p = Pending.make(.task, task: "Fix the login page", details: "It hangs after the password.", folder: "~/Projects/Site",
                             question: 7, now: now)
        check(p.id.range(of: "^[0-9a-f]{8}$", options: .regularExpression) != nil, "the id is 8 hex characters: \(p.id)")
        check(p.nonce.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil, "the key is 128 bits in hex")
        check(Pending.make(.task).nonce != p.nonce, "two keys differ")
        b.add(p)
        check(b.pending.count == 1, "the task is pending")

        // the key: a wrong one refused and the task kept; the right one once
        let wrong = String(p.nonce.dropLast()) + (p.nonce.hasSuffix("0") ? "1" : "0")
        check(b.take(id: p.id, nonce: wrong) == nil && b.pending[p.id] != nil, "a wrong key refused, the task still pending")
        check(b.take(id: p.id, nonce: "") == nil && b.take(id: p.id, nonce: p.nonce + "00") == nil, "an empty or longer key refused")
        check(b.take(id: "00000000", nonce: p.nonce) == nil, "an unknown id refused")
        check(b.take(id: p.id, nonce: p.nonce) == p, "the right key accepted")
        check(b.take(id: p.id, nonce: p.nonce) == nil, "the same answer again refused")
        check(same("abc", "abc") && !same("abc", "abd") && !same("abc", "abcd") && !same("", ""), "the keys' comparison")

        // the time limit: a task stays pending and is told once, a late answer is still taken; a watch falls back
        let old = Pending.make(.task, task: "old", now: now.addingTimeInterval(-TASK_S - 1))
        let fresh = Pending.make(.task, task: "fresh", now: now.addingTimeInterval(-10))
        let watchOld = Pending.make(.watch, now: now.addingTimeInterval(-WATCH_S - 1))
        let watchFresh = Pending.make(.watch, now: now.addingTimeInterval(-WATCH_S + 30))
        [old, fresh, watchOld, watchFresh].forEach { b.add($0) }
        let due = b.expired(now)
        check(Set(due.map(\.id)) == [old.id, watchOld.id], "the requests past their limit are due, the others wait")
        check(late(old) == .tell && late(watchOld) == .watchFallback, "a task told to the model, a watch to its fallback")
        check(b.pending[old.id]?.told == true && b.pending[watchOld.id] == nil, "the late task stays pending (told), the watch request goes")
        check(b.expired(now).isEmpty, "told once: not told again")
        check(b.take(id: old.id, nonce: old.nonce)?.task == "old", "a late answer for a pending task is accepted")
        check(b.take(id: old.id, nonce: old.nonce) == nil, "and only once: no double delivery")
        check(b.drop(fresh.id) == fresh && b.take(id: fresh.id, nonce: fresh.nonce) == nil, "a task settled by a named session: the dispatcher's answer refused")
        var many = Book()
        for i in 0..<200 { many.add(Pending.make(.task, task: "t\(i)", now: now.addingTimeInterval(Double(-i * 3600)))) }
        check(many.pending.count == 200 && many.expired(now).count == 199 && many.pending.count == 200, "pending tasks never expire, no cap")

        // a fix: pending as a task, told after the time limit, its request names the source folder and the last fix
        let fix = Pending.make(.fix, task: "The bubble flickers", details: "After a notice.", folder: "~/Developer/Clodex-for-Mac",
                               now: now.addingTimeInterval(-TASK_S - 1))
        var fb = Book()
        fb.add(fix)
        check(fb.expired(now).map(\.id) == [fix.id] && fb.pending[fix.id]?.told == true && late(fix) == .tell, "a late fix stays pending, told once")
        let fr = request(fix, prompt: DispatcherPrompt.BUILT_IN, app: "~/A/Clodex", lastFix: "«Clodex fixes» (Claude, Opus 5.5, id local_f)")
        check(fr.contains("Problem: The bubble flickers") && fr.contains("source folder: ~/Developer/Clodex-for-Mac")
              && fr.contains("The last fix went to: «Clodex fixes»") && fr.contains("strong model") && fr.contains("codex:<that folder>")
              && fr.contains("--route \(fix.id) \(fix.nonce)"), "the fix request: problem, folder, the last fix as a hint, strong model, codex")
        check(!fr.contains("--message") && !fr.contains("Your session's id for Clodex"), "the fix request has no trailer")
        check(request(fix, prompt: "", app: "x").contains("The last fix went to: none known"), "no last fix known")
        check(fixRefusal(model: "claude-sonnet-4-5", kind: "claude") != nil && fixRefusal(model: "gpt-5-mini", kind: "codex") != nil,
              "a weak model's choice refused for a fix")
        check(fixRefusal(model: "claude-opus-5-5", kind: "claude") == nil && fixRefusal(model: "gpt-6.2-sol", kind: "codex") == nil,
              "a strong model's choice taken for a fix")
        check(DispatcherPrompt.BUILT_IN.contains("fix of Clodex"), "the built-in rules for a fix")
        check(DispatcherPrompt.BUILT_IN.contains("--forwarded") && DispatcherPrompt.BUILT_IN.contains("never forward it on your own"),
              "the built-in rules: forward only when Clodex asks")

        // the targets
        check(parse("local_0f1e2d3c-aaaa-bbbb") == .session("local_0f1e2d3c-aaaa-bbbb"), "a Claude chat id")
        check(parse("019a2b3c-4d5e-6f70-8192-a3b4c5d6e7f8") == .session("019a2b3c-4d5e-6f70-8192-a3b4c5d6e7f8"), "a Codex thread id")
        check(parse("codex:~/x") == .codex("~/x") && parse("CODEX:/tmp/a b") == .codex("/tmp/a b"), "codex:<folder>")
        check(parse("new-codex") == .codex(""), "new-codex")
        check(parse("ask") == .ask && parse(" Ask ") == .ask, "ask")
        for garbage in ["", "local_", "local_a;rm -rf", "codex:", "Your tasks", "019A2B3C-4D5E-6F70-8192-A3B4C5D6E7F8", "--message"] {
            check(parse(garbage) == nil, "garbage refused: «\(garbage)»")
        }

        // the prompt: the built-in part, then the user's own; every request carries it whole at its top
        check(DispatcherPrompt.compose(own: "").hasPrefix(DispatcherPrompt.BUILT_IN) && DispatcherPrompt.compose(own: "") == DispatcherPrompt.BUILT_IN,
              "no own part: the built-in alone")
        let composed = DispatcherPrompt.compose(own: "~/Projects/Site → «Site»")
        if let a = composed.range(of: DispatcherPrompt.BUILT_IN), let o = composed.range(of: "~/Projects/Site → «Site»") {
            check(a.upperBound <= o.lowerBound, "the own part after the built-in one")
        } else { check(false, "the prompt lacks a part") }
        check(DispatcherPrompt.BUILT_IN.contains("--route") && DispatcherPrompt.BUILT_IN.contains("never try to start a Claude chat")
              && DispatcherPrompt.BUILT_IN.contains("codex:<folder>"), "the built-in rules: --route, no new Claude chat, codex:<folder>")
        check(DispatcherPrompt.BUILT_IN.contains("asks for Claude or for Codex, choose a session of that kind"), "the built-in rules: the kind the task asks for")
        // Clodex's own working folders: a Codex session of Clodex's own works there, and only there besides projects
        let own = CodexJobs.ownFolder("Dispatcher")
        check(CodexJobs.ownPath(own) == own || CodexJobs.ownPath(own) == URL(fileURLWithPath: own).resolvingSymlinksInPath().path, "the dispatcher's own folder is allowed")
        check(CodexJobs.ownPath(Paths.root.path) == nil && CodexJobs.ownPath(NSHomeDirectory()) == nil
              && CodexJobs.ownPath(Paths.root.appendingPathComponent("Secrets").path) == nil, "nothing else of Clodex's or the home folder")
        check(CodexJobs.project(own) == nil, "an own folder is no project for an agent's or the model's choice")
        check(claudeFolder == NSHomeDirectory() && !codexFolder.contains("/Projects"), "no folder of the owner's")

        // the request: the prompt first, id and key, the command, no executor's trailer (its id would be the dispatcher's)
        let r = request(p, prompt: composed, app: "~/A/Clodex", holder: "«Web» id local_w, 2 files edited")
        check(r.hasPrefix(composed), "the request begins with the whole prompt")
        check(r.contains("--route \(p.id) \(p.nonce) <target>"), "the request carries the id, the key and the command")
        check(r.contains(Outbox.routeMark(p.id)) && !Outbox.routeMark(p.id).contains("%") && Outbox.routeMark("a%b").isEmpty,
              "a settled task's waiting request is found by its id (and only a plain id is matched)")
        check(r.contains("Fix the login page") && r.contains("It hangs after the password.") && r.contains("~/Projects/Site"), "the task, details and folder")
        check(r.contains("local_w"), "the folder's holder")
        check(request(p, prompt: composed, app: "~/A/Clodex", watching: "local_watch").contains("watching Clodex (now or last): local_watch — never a target")
              && !r.contains("watching Clodex (now or last)"), "the watching session, now or last, named as no target")
        let trailer = Executors.clodexLines("local_dispatcher")
        check(!r.contains("--message") && !r.contains("--ask") && !r.contains("Your session's id for Clodex")
              && !r.contains(trailer) && !r.contains("A task from your user, passed on by Clodex"), "no userTask trailer")
        let w = request(Pending.make(.watch), prompt: composed, app: "~/A/Clodex", lastFix: "«Dev»")
        check(w.hasPrefix(composed) && w.contains("--route ") && w.contains("«Dev»") && w.contains("codex:<folder>") && !w.contains("--message"),
              "the watch request")

        // which tasks go to the dispatcher
        check(applies(tool: "give_task", named: "", openChat: false), "give_task with no session goes to it")
        check(!applies(tool: "give_task", named: "Daily report", openChat: false), "a named session does not")
        check(!applies(tool: "give_task", named: "", openChat: true), "open_chat does not")
        check(!applies(tool: "hand_fix_to_agent", named: "", openChat: false), "hand_fix_to_agent does not")
        check(!applies(tool: "ask_codex", named: "", openChat: false), "ask_codex does not")

        // watching: the last session first with no request; else the dispatcher; else a new Codex session or a notice
        check(watchStep(lastUsable: true, dispatcherReachable: true) == .last, "the last watching session first, no dispatcher asked")
        check(watchStep(lastUsable: false, dispatcherReachable: true) == .dispatcher, "no last session: the dispatcher")
        check(watchStep(lastUsable: false, dispatcherReachable: false) == .newCodex, "nobody: the fallback")
        check(watchFallback(codexInstalled: true, refusal: nil) == .newCodex, "the fallback: a new Codex session with a strong model")
        check(watchFallback(codexInstalled: true, refusal: Watch.newCodexRefusal("gpt-5-mini")) == .notice
              && watchFallback(codexInstalled: false, refusal: nil) == .notice, "a weak Codex model or no Codex: a notice")

        // the hook: the session's id always; the dispatcher only when one is set
        let plain = ExecutorMap.context(agent: "claude", sessionId: "local_me", dispatcher: nil)
        check(plain.contains("local_me") && plain.contains("--ask local_me") && plain.contains("--message --session local_me") && !plain.contains("dispatcher"),
              "the hook without a dispatcher: the id lines only")
        let withD = ExecutorMap.context(agent: "claude", sessionId: "local_me", dispatcher: (id: "local_d", title: "Dispatcher"))
        check(withD.contains("ask the dispatcher «Dispatcher» (id local_d)") && withD.contains("SendMessage"), "the hook with a dispatcher")
        check(ExecutorMap.context(agent: "codex", sessionId: "t1", dispatcher: (id: "local_d", title: "D")).contains("--send-to"), "a Codex session's hook")
        check(ExecutorMap.context(agent: "claude", sessionId: "local_d", dispatcher: (id: "local_d", title: "D")).contains("You are Clodex's dispatcher"),
              "the dispatcher's own hook")

        // which session is the dispatcher: the setting wins; else the installer's chat when it can; else «Clodex Dispatcher»
        func session(_ id: String, _ title: String, model: String = "claude-opus-5-5", kind: AgentSession.Kind = .claude,
                     blocked: String = "", ago: Double = 0) -> AgentSession {
            AgentSession(kind: kind, id: id, cli: id, title: title, cwd: "", model: model, updated: now.addingTimeInterval(-ago), open: true, blocked: blocked)
        }
        let inst = session("local_inst", "Install Clodex"), weak = session("local_weak", "Install Clodex", model: "claude-sonnet-4-5")
        let shut = session("local_shut", "Install Clodex", blocked: "a scheduled task's session")
        let mine = session("local_mine", "My dispatcher")
        let titledNew = session("local_t2", "Clodex Dispatcher", ago: 10), titledOld = session("local_t1", "clodex dispatcher", ago: 999)
        let all = [inst, weak, shut, mine, titledNew, titledOld]
        func find(_ id: String) -> AgentSession? { all.first { $0.id == id } }
        func refusal(_ s: AgentSession) -> String? { !s.strong ? "weak" : !s.blocked.isEmpty ? s.blocked : nil }
        func chosen(_ setting: String, _ titledList: [AgentSession] = []) -> String? {
            pick(setting: setting, titled: titledList, find: find, refusal: refusal).0?.id
        }
        check(chosen("") == nil, "no setting and no «Clodex Dispatcher»: none (the installer's chat is not taken)")
        check(chosen("local_mine", [titledNew]) == "local_mine", "the setting wins")
        check(chosen("local_weak", [titledNew]) == nil && chosen("local_gone") == nil, "an unusable setting: none, not another")
        check(chosen("", [titledOld, titledNew]) == "local_t2", "the newest «Clodex Dispatcher»")
        check(chosen("", [session("local_tw", "Clodex Dispatcher", model: "claude-sonnet-4-5")]) == nil, "a weak «Clodex Dispatcher» is not used")
        _ = (inst, shut)
        let draftText = draft(key: "0123abcd", app: "/A/Clodex")
        check(draftText.contains("/A/Clodex --dispatcher-register 0123abcd") && draftText.contains("«\(TITLE)»"), "the new chat's draft: its name and its registration")
        check(ways(claude: true, codex: true).contains("agent claude") && ways(claude: true, codex: true).contains("agent codex")
              && !ways(claude: true, codex: false).contains("codex") && ways(claude: false, codex: false).isEmpty, "the ways to make one offered")
        check(titled("Clodex Dispatcher") && titled("The Clodex dispatcher chat") && !titled("Clodex fixes") && !titled("Dispatcher"), "the title match")

        // a Codex dispatcher answers in its reply: the route line read, no key
        check(codexAnswer("I looked at the sessions.\nroute 0a1b2c3d local_abc The site's executor") ?? ("", "", "") == ("0a1b2c3d", "local_abc", "The site's executor"),
              "the Codex dispatcher's route line")
        check(codexAnswer("`route 0a1b2c3d codex:~/Projects/New new project`")?.target == "codex:~/Projects/New", "a route line in backticks")
        check(codexAnswer("ready") == nil && codexAnswer("route xyz local_a") == nil, "no route line")
        let cr = request(p, prompt: "", app: "~/A/Clodex", codex: true)
        check(cr.contains("route \(p.id) <target>") && !cr.contains(p.nonce) && !cr.contains("--route"), "a Codex dispatcher's request: the line, no key")
        check(DispatcherPrompt.BUILT_IN.contains("route <id> <target> <reason>") && DispatcherPrompt.BUILT_IN.contains("--sessions"),
              "the built-in rules for both kinds and --sessions")

        // not chosen in time: an open question with three choices; the owner's decision read
        let (qt, qc) = question(p, why: " within 3 minutes")
        check(qt.contains("Fix the login page") && qt.contains("has not chosen") && qc.contains("It hangs after the password.") && qc.contains("Pending \(p.id)")
              && qc.contains("session: <its name or id>"), "the pending task's question: summary, whole text, how to answer")
        check(OPTIONS.count == 3, "three choices")
        check(choice("session: Daily report") == .session("Daily report") && choice("Session:local_x") == .session("local_x")
              && choice("wait") == .wait && choice(" Cancel ") == .cancel && choice("session:") == nil && choice("yes") == nil
              && choice("compact: local_x") == .compact("local_x") && choice("Compact:") == nil, "the owner's decision")

        // kept across a restart
        let encoded = try? JSONEncoder().encode([p])
        check(encoded.flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } == [p], "a pending task kept and read back")

        // the conversation's tail in a task and a fix: the last 6 lines that are not tool chips, one line each
        let talk = [Message(who: .me, text: "line 1"), Message(who: .clodex, text: "line 2"), Message(who: .me, text: "line 3"),
                    Message(who: .tool, text: "→ chip"), Message(who: .clodex, text: "line 4\nwrapped"), Message(who: .me, text: "line 5"),
                    Message(who: .clodex, text: "line 6"), Message(who: .me, text: "line 7")]
        let tail = "\n\nThe conversation's last lines, for context only (other requests in them went elsewhere; do not act on them):\n"
            + "Clodex: line 2\nUser: line 3\nClodex: line 4 wrapped\nUser: line 5\nClodex: line 6\nUser: line 7\n\n"
        let task = Executors.userTask(task: "Check it", details: "", conversation: talk)
        check(task.contains("Task: Check it" + tail + "Do it as your user would want."), "a task's conversation tail")
        let fixed = Executors.fixTask(problem: "Check it", details: "none", conversation: talk)
        check(fixed.contains("Details: none" + tail), "a fix's conversation tail")
        check(!Executors.userTask(task: "Check it", details: "", conversation: [Message(who: .tool, text: "→ chip")]).contains("last lines")
              && !Executors.fixTask(problem: "Check it", details: "", conversation: []).contains("last lines"), "no tail without the user's words")
        return failed
    }
}

/// The Dispatcher Prompt (owner 01.12.2026: «one place to edit it in Settings; like the other prompts, a built-in
/// part and the user's»): the built-in rules come with the app, the user's own lines (Settings → Prompts → Dispatcher
/// Prompt) are kept in Application Support/Clodex/dispatcher.md. Every request to the dispatcher carries both at its
/// top, so an edit counts from the next request.
enum DispatcherPrompt {
    static let MAX = 8000
    static let own = OwnPrompt(title: "Dispatcher Prompt", file: "dispatcher.md", max: MAX)
    static var url: URL { own.url }

    static let BUILT_IN = """
        You are the dispatcher of Clodex for Mac, the user's voice secretary. Clodex sends you a request each time a task \
        of the user's must go to an agent session, and each time the user starts watching Clodex.
        - Choose where each task goes among this Mac's agent sessions (Claude Desktop chats and Codex threads): the \
        session that leads that project or whose work the task continues. Look with ListAgents or list_sessions, the \
        sessions' transcripts and the projects' memory; `Clodex --sessions --json` (the binary the request's command \
        names) lists them for any dispatcher, Codex too.
        - When the task asks for Claude or for Codex, choose a session of that kind; when none of that kind fits, answer \
        `ask` (a new Claude chat cannot be started; codex:<folder> only when Codex was asked for or the kind is not named).
        - One writer per folder: when the request names a session editing the task's folder now, a task that changes \
        files there goes to that session.
        - Never do the task yourself and never forward it on your own: Clodex delivers the original text itself, so the \
        session reports to Clodex. Only when a request of Clodex's asks you to forward a message (a chat that did not \
        start), send that text unchanged with send_message and answer with the `Clodex --forwarded` command it gives.
        - Ask the user nothing yourself, neither a question form nor a question through Clodex: when you are not sure, answer `ask` \
        and Clodex asks him once.
        - Answer a request within 2 minutes, only as it says: a Claude dispatcher runs the `Clodex --route` command it \
        gives (with its one-time key); a Codex dispatcher ends its reply with the line `route <id> <target> <reason>`, \
        which Clodex reads from its own job. Answer `ask` as the target when you are not sure.
        - For watching: choose a session with a strong model (Opus, Fable, Mythos; Sol, Astra) that takes messages; if \
        no existing session fits, answer codex:<folder> for a new Codex session; never try to start a Claude chat (in a \
        turn begun by a message, Claude Desktop only shows a card waiting for the user's click).
        - For a fix of Clodex itself: choose a session that changes Clodex's own code, with a strong model, in Clodex's \
        source folder given in the request; prefer the session that already works there (the last fix's session is a \
        hint, not a rule); answer codex:<that folder> for a new Codex session when none fits.
        - Another session may ask you which session leads a project: answer that session with its id.
        """

    /// The whole prompt: the built-in part, then the user's own lines.
    static func compose(own: String) -> String {
        own.isEmpty ? BUILT_IN : BUILT_IN + "\n\nThe user's own rules and notes:\n" + own
    }
    static var full: String { compose(own: text) }

    /// The user's own lines.
    static var text: String { own.text }
    static func save(_ text: String) throws { try own.save(text) }
}
