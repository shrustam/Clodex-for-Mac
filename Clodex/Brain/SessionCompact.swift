import AppKit
import Foundation

/// One compaction for Claude and Codex sessions, of closed ones only (owner 02.12.2026: «compact only closed sessions:
/// Claude and Codex get one mechanism that compacts closed sessions»; 29.11.2026 it was Codex only). The session's agent
/// sums up its context, so its next turns carry a summary instead of the whole conversation. The history stays in
/// Claude Desktop and the Codex app; it cannot be undone.
///
/// Closed means nobody else writes the session now:
/// - a Claude chat with no live process in Claude Desktop (AgentSession.open false) and a transcript not written in the
///   last minute. Clodex runs its own Claude Code CLI — its own config folder and its own subscription sign-in, never
///   the token Claude Desktop gives its own processes — as `claude -p /compact --resume <transcript>.jsonl` in the
///   session's folder and with its model; the CLI appends the compaction to that transcript, and Claude Desktop's next
///   `claude --resume` reads it from the new compact_boundary. A chat that opens meanwhile stops the CLI (two writers of
///   one transcript). An API key alone is not used: a compaction of a large chat would be billed. Without Clodex's own
///   sign-in no Claude session is compacted.
/// - a Codex thread whose writer lock (~/.codex/thread-writer-locks/<id>.lock) nobody holds, with no turn running and
///   nothing queued for it in the Codex app. The app's own app-server holds the lock of every thread it loaded since it
///   started, also after the owner switches to another chat (checked 02.12.2026). Clodex runs `codex app-server` over
///   stdio, resumes the thread with its own settings and folder (excludeTurns) and calls thread/compact/start; the end
///   is item/completed of type contextCompaction and turn/completed. No tool runs in that turn, so a thread with
///   approvals «never» is compacted too. Checked 29.11.2026 on Codex 0.171: threads of 111 267 and 70 125 tokens came to
///   31 484 and 35 080 in 100 and 54 s.
///
/// An open session is refused, with the reason (owner 02.12.2026): from outside it cannot be compacted — every way into
/// an open Claude chat skips slash commands, the Codex app's app-server is stdio only, and «/compact» through `codex
/// queue` is a plain message to the model (29.11.2026: a whole turn of 118 000 tokens, nothing compacted). There the
/// owner types /compact himself.
///
/// Before a task goes into a closed session that can be compacted, Clodex tells its context size and offers to compact
/// it first (owner 02.12.2026: «send the task, or compact first and then send»; `before`). The task then waits in the
/// outbox, held, and goes when the compaction ends, also when it failed (`thenSend`): a send during it would make the
/// Codex app load the thread, or open the Claude chat — queueing it behind the compaction is not possible here.
enum SessionCompact {
    static let LIMIT: TimeInterval = 300
    /// Below this a compaction saves little: no offer before a send (owner 02.12.2026).
    static let OFFER_TOKENS = 50_000
    /// A Claude transcript written this recently: the chat may be closing or opening.
    static let QUIET_S = 60.0
    /// How long an offer waits for the owner's answer.
    static let OFFER_S = 1800.0

    static let TOOL: [String: Any] = [
        "type": "function", "name": "compact_session",
        "description": "Compact a closed Claude or Codex session the owner names (only when he asks): its agent sums up its context, so its next turns are cheaper; its history stays, and it cannot be undone. Only a closed one: a Claude chat Claude Desktop is not running, a Codex thread the Codex app has not loaded; an open one is refused with the reason. Tell the owner its context size before he decides (read_session's first line, or this tool's refusal). It runs in the background, about two minutes; the result comes as a notice.",
        "parameters": ["type": "object", "additionalProperties": false, "required": ["session"], "properties": [
            "session": ["type": "string", "description": "The session's name as the owner said it, or its id from a list this tool gave."],
            "confirmed": ["type": "boolean", "description": Brain.CONFIRMED]]]]

    /// What a compaction of this session would do.
    enum Plan: Equatable {
        case open(String)      // in use: why, in words
        case recent            // a Claude transcript written in the last minute
        case busy              // a turn of it runs
        case queued(Int)       // messages wait for it in the Codex app's queue
        case running           // Clodex compacts it already
        case noCodex
        case noClaude          // no Claude Code CLI
        case signIn            // Clodex's own Claude is not signed in to a subscription
        case noTranscript
        case go
    }

    /// What plan reads about a session, apart so a check can give made-up ones.
    struct Facts {
        var kind: AgentSession.Kind
        var running = false
        var tool = true            // the codex command, or the Claude Code CLI
        var live = false           // Claude: its chat runs in Claude Desktop
        var transcript = true
        var writtenAgo: TimeInterval? = nil
        var signedIn = true        // Claude: Clodex's subscription sign-in
        var holders: [String] = [] // Codex: the writer lock's holders
        var byApp = false          // Codex: one of them is the Codex app
        var busy = false
        var queued = 0
    }

    static func decide(_ f: Facts) -> Plan {
        if f.running { return .running }
        switch f.kind {
        case .claude:
            if f.live { return .open("Claude Desktop runs it now") }
            if !f.transcript { return .noTranscript }
            if let ago = f.writtenAgo, ago < QUIET_S { return .recent }
            if !f.tool { return .noClaude }
            if !f.signedIn { return .signIn }
        case .codex:
            if !f.tool { return .noCodex }
            if !f.holders.isEmpty {
                return .open(f.byApp ? "the Codex app has it loaded" : "another program holds it (\(f.holders.joined(separator: ", ")))")
            }
            if f.busy { return .busy }
            if f.queued > 0 { return .queued(f.queued) }
        }
        return .go
    }

    /// The sessions being compacted now. Main thread only.
    private static var running: Set<String> = []
    /// Something is being compacted: Busy keeps a restart off till it ends.
    static var active: Bool { !running.isEmpty }

    static func lock(_ thread: String) -> URL {
        Executors.codexHome.appendingPathComponent("thread-writer-locks").appendingPathComponent(thread + ".lock")
    }

    /// The processes holding the thread's writer lock: none when there is no lock file or nobody has it open (left by a
    /// crash). When lsof cannot say (it did not start or end within 15 s), the thread counts as held.
    static func holders(_ thread: String) -> [String] {
        let file = lock(thread)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let r = Shell.run("/usr/sbin/lsof", ["-t", "--", file.path], timeout: 15)
        if r.status == Shell.NOT_STARTED { return ["unknown (lsof did not run)"] }
        if r.status == Shell.TIMED_OUT { return ["unknown (lsof did not finish)"] }
        let pids = r.out.split(whereSeparator: \.isNewline).map { "pid " + $0 }
        if r.status == 1 && pids.isEmpty { return [] }   // lsof: nobody has it open
        return pids.isEmpty ? ["unknown (lsof exit \(r.status))"] : pids
    }

    /// Claude Desktop runs this chat now (its live row), whatever the session list said a moment ago.
    static func live(_ s: AgentSession) -> Bool {
        ClaudeDesktop.live().contains { $0["sessionId"] as? String == s.cli || $0["hostSessionId"] as? String == s.id }
    }

    static func plan(_ s: AgentSession) -> Plan {
        var f = Facts(kind: s.kind)
        f.running = onMain { running.contains(s.id) }
        switch s.kind {
        case .claude:
            f.live = s.open || live(s)
            let file = Executors.transcript(s)
            f.transcript = file != nil
            f.writtenAgo = file.flatMap { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
                .map { Date().timeIntervalSince($0) }
            f.tool = ClaudeCli.binary != nil
            f.signedIn = onMain { ClaudeSignIn.shared.loggedIn }
        case .codex:
            f.tool = CodexJobs.binary != nil
            guard f.tool else { break }
            f.holders = holders(s.id)
            if !f.holders.isEmpty {
                let app = appProcesses()
                f.byApp = f.holders.contains { h in app.contains { h == "pid \($0)" } }
            }
            f.busy = CodexJobs.busy(thread: s.id)
            f.queued = CodexApp.queued(s.id)
        }
        return decide(f)
    }

    /// Why it is not compacted, for the model.
    static func refusal(_ p: Plan, _ s: AgentSession) -> String {
        let name = "«\(s.title)» (\(s.agent))"
        switch p {
        case .open(let why):
            let after = s.kind == .claude
                ? "It can be compacted once Claude Desktop has stopped running it (it keeps only a few chats running); else the owner types /compact in it."
                : "The Codex app keeps every thread it loaded since it started, also after he switches to another chat: it is free once he quits and reopens the Codex app without opening this thread; else he types /compact in it there."
            return "Not compacted: \(name) is open — \(why) — and Clodex compacts only closed sessions. \(after) Say so in a sentence."
        case .recent: return "Not compacted: \(name) was written to less than a minute ago (it may be opening or closing). Try again in a minute."
        case .busy: return "Not compacted: a turn of \(name) is running. Say so; it can be compacted after that turn ends."
        case .queued(let n): return "Not compacted: \(n) message\(n == 1 ? "" : "s") wait\(n == 1 ? "s" : "") for \(name) in the Codex app's queue; it can be compacted after they ran."
        case .running: return "\(name) is being compacted already; the result comes as a notice."
        case .noCodex: return "Not compacted: Codex is not installed (no codex command on this Mac)."
        case .noClaude: return "Not compacted: the Claude Code CLI is not found (it comes with the Claude app)."
        case .signIn:
            // owner 02.12.2026: he does not sign Clodex's Claude in on this Mac; the refusal states it, never urges a sign-in
            return "Not compacted: Clodex's own Claude sign-in is missing, and Clodex compacts a Claude session only through it (never with an API key or Claude Desktop's own sign-in). Say so plainly in a sentence; the owner can type /compact in that chat himself."
        case .noTranscript: return "Not compacted: \(name)'s transcript is not found on this Mac."
        case .go: return ""
        }
    }

    /// The tool's answer for the model; a compaction that starts runs in the background and done(text) tells its end.
    @MainActor static func tool(_ args: [String: Any], done: @escaping (String) -> Void) -> String {
        let name = (args["session"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "No session named: ask the owner which session to compact." }
        let found = Brain.ownerNamed(name)
        guard let s = found.first else {
            return "Nothing compacted: no Claude or Codex session named «\(name)» among this Mac's sessions of the last 30 days (archived ones aside). Ask the owner for its name as Claude Desktop or the Codex app shows it."
        }
        guard found.count == 1 else {
            return "Nothing compacted yet: \(found.count) sessions fit «\(name)»:\n" + Executors.listed(found)
                + "\nAsk the owner which one, then call compact_session again with its id as session."
        }
        let context = SessionReader.Context.now(s)
        let p = plan(s)
        guard p == .go else { return refusal(p, s) + " Its context: \(context.size)." }
        start(s, line: "compacting", context: context) { text, _ in done(text) }
        return "Compacting \(s.agent) session «\(s.title)» (its context: \(context.size)) started; it takes about two minutes, and the result comes as a notice. Say so in a few words."
    }

    /// Starts the compaction in the background; then(text, ok) on the main thread at its end, text saying how it went.
    /// False when it is running already.
    @MainActor @discardableResult
    static func start(_ s: AgentSession, line: String, context: SessionReader.Context, via: String = "", detail: String? = nil,
                      then: @escaping (String, Bool) -> Void) -> Bool {
        guard running.insert(s.id).inserted else { return false }
        Busy.shared.changed()
        Conversation.shared.note("⇲ \(s.title)\(via) · \(line)" + context.chip, session: s.id, detail: detail)
        Log.info("compact", "started", ["session": s.id, "agent": s.kind.rawValue, "tokens": context.tokens ?? -1])
        let app = s.kind == .claude ? "Claude Desktop" : "the Codex app"
        Thread.detachNewThread {
            let text: String, ok: Bool
            do {
                let r = s.kind == .claude ? try runClaude(s) { _ in } : try run(thread: s.id, cwd: s.cwd) { _ in }
                let before = r.before ?? context.tokens
                text = "The \(s.agent) session «\(s.title)» was compacted: its context was " + (before.map { SessionReader.Context.n($0) } ?? "of unknown size")
                    // no «now N» (owner 03.12.2026: the exact size or none): what it left is a lower estimate
                    + " tokens; its new size is known after its next turn: say no figure for it"
                    + ". Its history stays in \(app); its next turns carry the summary."
                ok = true
                Log.info("compact", "done", ["session": s.id, "before": r.before ?? -1, "after": r.after ?? -1])
            } catch {
                text = "The \(s.agent) session «\(s.title)» was not compacted: \(error)"
                ok = false
                Log.warn("compact", "failed", ["session": s.id, "error": "\(error)"])
            }
            DispatchQueue.main.async {
                running.remove(s.id)
                Busy.shared.changed()
                Conversation.shared.note("⇲ \(s.title) · " + (ok ? "compacted" : "not compacted"), session: s.id, detail: text)
                then(text, ok)
            }
        }
        return true
    }

    static func tokens(_ n: Int?) -> String { n.map { String($0) } ?? "?" }

    // MARK: Codex

    /// The compaction itself, waiting for its end (at most LIMIT): the context's tokens before and after, as Codex
    /// counts them (the last turn's total, then the compaction's). Throws when it did not complete.
    static func run(thread: String, cwd: String, say: @escaping (String) -> Void) throws -> (before: Int?, after: Int?) {
        guard let binary = CodexJobs.binary else { throw CodexTurn.Failure(description: CodexJobs.MISSING) }
        let server = CodexTurn.Server(binary: binary, cwd: NSHomeDirectory())
        defer { server.stop() }
        var before: Int?, after: Int?, turn = "", compacted = false
        func note(_ m: [String: Any]) {
            let params = m["params"] as? [String: Any] ?? [:]
            switch m["method"] as? String {
            case "thread/tokenUsage/updated":
                guard params["threadId"] as? String == thread else { return }
                let total = ((params["tokenUsage"] as? [String: Any])?["last"] as? [String: Any])?["totalTokens"] as? Int
                if let id = params["turnId"] as? String, !turn.isEmpty, id == turn { after = total } else if before == nil { before = total }
            case "turn/started":
                if params["threadId"] as? String == thread, turn.isEmpty { turn = (params["turn"] as? [String: Any])?["id"] as? String ?? "" }
            case "item/completed":
                if params["threadId"] as? String == thread, (params["item"] as? [String: Any])?["type"] as? String == "contextCompaction" {
                    compacted = true
                    say("context compacted")
                }
            default: break
            }
        }
        server.passed = note
        try server.start()
        _ = try server.request("initialize", ["clientInfo": ["name": "Clodex", "title": "Clodex", "version": "1"]])
        server.notify("initialized")
        // the thread's own approvals and sandbox: none is given. Its folder is, as the app's state has it: without it the
        // resume takes the folder of the thread's last turn, and kept it with its sandbox (29.11.2026: a thread of 03.11
        // got back a folder moved since, one that is no longer there)
        var resume: [String: Any] = ["threadId": thread, "excludeTurns": true]
        if !cwd.isEmpty, FileManager.default.fileExists(atPath: cwd) { resume["cwd"] = cwd }
        _ = try server.request("thread/resume", resume, timeout: 180)
        say("resumed; compacting")
        _ = try server.request("thread/compact/start", ["threadId": thread])
        var status = "", error = ""
        let ended = try server.watch(for: LIMIT) { m in
            note(m)
            let params = m["params"] as? [String: Any] ?? [:]
            guard m["method"] as? String == "turn/completed", params["threadId"] as? String == thread,
                  let t = params["turn"] as? [String: Any], turn.isEmpty || t["id"] as? String == turn else { return false }
            status = t["status"] as? String ?? ""
            error = (t["error"] as? [String: Any])?["message"] as? String ?? ""
            return true
        }
        guard ended else { throw CodexTurn.Failure(description: "Codex did not finish compacting in \(Int(LIMIT / 60)) minutes") }
        guard status == "completed", compacted else {
            throw CodexTurn.Failure(description: "the compaction turn ended \(status.isEmpty ? "without a status" : status)" + (error.isEmpty ? "" : ": \(error)"))
        }
        return (before, after)
    }

    /// The Codex app's processes (the app and its helpers, from ps): its app-server is a child of one of its helpers.
    static func appProcesses() -> [Int32] {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: CodexApp.BUNDLE).first?.processIdentifier else { return [] }
        let rows = (AreaClaims.run("/bin/ps", ["-axo", "pid=,ppid="], env: [:]) ?? "").split(separator: "\n").compactMap { line -> (Int32, Int32)? in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { return nil }
            return (pid, ppid)
        }
        var under: Set<Int32> = [app], grew = true
        while grew {
            grew = false
            for (pid, ppid) in rows where under.contains(ppid) && !under.contains(pid) { under.insert(pid); grew = true }
        }
        return Array(under)
    }

    // MARK: Claude

    /// The running CLIs of Claude compactions (Clodex's own children), stopped when Clodex quits.
    private static let children = NSHashTable<Process>.weakObjects()
    private static let childrenLock = NSLock()
    static func stopAll() {
        let list = childrenLock.withLock { children.allObjects }
        for p in list where p.isRunning { p.terminate() }
    }

    /// The CLI's arguments: /compact on that transcript, given by its path (Claude Code 2.1.330 takes a .jsonl path for
    /// --resume, so Clodex's own config folder needs no copy of it), the session's own model as recorded ([1m] too), no
    /// settings (so no hooks) and no MCP servers.
    static func claudeArgs(transcript: String, model: String) -> [String] {
        ["-p", "/compact", "--resume", transcript, "--output-format", "json", "--setting-sources", "", "--strict-mcp-config"]
            + (model.isEmpty ? [] : ["--model", model])
    }

    /// The Claude compaction, waiting for its end (at most LIMIT): the tokens before (the last turn's) and after (the
    /// compaction's own estimate, when its boundary gives one). Throws when no new compact_boundary reached the transcript.
    static func runClaude(_ s: AgentSession, say: @escaping (String) -> Void) throws -> (before: Int?, after: Int?) {
        guard let binary = ClaudeCli.binary else { throw Executors.Failure(description: "the Claude Code CLI is not found") }
        guard onMain({ ClaudeSignIn.shared.loggedIn }) else {
            throw Executors.Failure(description: "Clodex's own Claude sign-in is missing")
        }
        guard let file = Executors.transcript(s) else { throw Executors.Failure(description: "its transcript is not found") }
        let before = SessionReader.Context.of(Executors.tail(file, bytes: 3_000_000), kind: .claude)
        guard !live(s) else { throw Executors.Failure(description: "Claude Desktop runs it now, so it is not closed") }
        let started = Date()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = claudeArgs(transcript: file.path, model: s.model)
        var folder: ObjCBool = false
        p.currentDirectoryURL = URL(fileURLWithPath: !s.cwd.isEmpty && FileManager.default.fileExists(atPath: s.cwd, isDirectory: &folder) && folder.boolValue
                                    ? s.cwd : NSHomeDirectory())
        p.environment = onMain { ClaudeSignIn.shared.environment() }   // no API key: the subscription only
        let out = Paths.folder("claude").appendingPathComponent("compact-\(UUID().uuidString.prefix(8)).json")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: out) }
        p.standardOutput = try? FileHandle(forWritingTo: out)
        p.standardError = p.standardOutput
        p.standardInput = FileHandle.nullDevice
        try p.run()
        childrenLock.withLock { children.add(p) }
        say("claude started, pid \(p.processIdentifier)")
        var stopped: String?
        while p.isRunning {
            Thread.sleep(forTimeInterval: 1)
            guard p.isRunning else { break }
            if Date().timeIntervalSince(started) > LIMIT {
                stopped = "Claude Code did not finish compacting in \(Int(LIMIT / 60)) minutes, so Clodex stopped it"
            } else if live(s) {
                stopped = "the chat opened in Claude Desktop meanwhile, so Clodex stopped its compaction (two programs must not write one transcript)"
            }
            if stopped != nil { p.terminate(); break }
        }
        p.waitUntilExit()
        let after = SessionReader.Context.of(Executors.tail(file, bytes: 3_000_000), kind: .claude)
        let compacted = (after.compactedAt ?? 0) >= Int64(started.timeIntervalSince1970 * 1000) - 2000
        let said = (try? Data(contentsOf: out)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let result = JSON.object(Data(said.utf8))
        say("claude ended, status \(p.terminationStatus), boundary \(compacted ? "written" : "not written")")
        if let stopped { throw Executors.Failure(description: stopped + (compacted ? " (its compaction had been written all the same)" : "")) }
        guard compacted else {
            let why = (result?["result"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? String(said.suffix(300))
            throw Executors.Failure(description: "Claude Code ended (status \(p.terminationStatus)) without a compaction in its transcript"
                                    + (why.isEmpty ? "" : ": " + why.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return (before.tokens ?? before.after, after.after)
    }

    // MARK: before a send

    /// What a send's caller says about compacting first (give_task's, hand_fix_to_agent's and ask_codex's compact).
    enum Compact: Equatable {
        case ask(Bool?)   // the model's call: its compact parameter, nil when not given
        case now          // send now, no offer: the dispatcher's own choice, the owner chose to send
        case first        // the owner chose to compact first (the dispatcher's question)
    }

    enum Step: Equatable { case offer, send, compactFirst }

    /// The decision on made-up facts: closed — it can be compacted now (plan go); large — its context is at least
    /// OFFER_TOKENS; offered — Clodex offered it in an earlier turn the owner answers now. Only the owner's own turn is
    /// offered or compacted (critic 02.12.2026: the model cannot answer its own offer, and an event never compacts).
    static func step(_ c: Compact, byOwner: Bool, closed: Bool, large: Bool, offered: Bool) -> Step {
        guard closed else { return .send }
        switch c {
        case .now: return .send
        case .first: return .compactFirst
        case .ask(let given):
            guard byOwner, given != false else { return .send }
            if given == true && offered { return .compactFirst }
            return large || given == true ? .offer : .send
        }
    }

    /// The offers waiting for the owner's answer: the session, the owner's turn it was made in, its time. Main thread.
    private static var offers: [String: (turn: Int, at: Date)] = [:]

    /// The offer is made now (the dispatcher's question too): answered in a later turn of the owner's.
    @MainActor static func offered(_ id: String) { offers[id] = (Brain.shared.ownerTurns, Date()) }

    enum Before: Equatable {
        case send(String)   // a note for the model when the owner wanted a compaction that cannot be
        case offer(String)
        case compactFirst
    }

    /// What goes before a send to s. tool: the tool to call again after the owner's answer.
    @MainActor static func before(_ s: AgentSession, _ c: Compact, context: SessionReader.Context, tool: String) -> Before {
        let byOwner = Brain.shared.turnByOwner
        if c == .now || c == .ask(false) || (!byOwner && c != .first) { return .send("") }
        let large = (context.tokens ?? 0) >= OFFER_TOKENS
        if c == .ask(nil) && !large { return .send("") }   // no lsof for a small one
        let p = plan(s)
        let offer = offers[s.id]
        let earlier = offer.map { Brain.shared.ownerTurns > $0.turn && Date().timeIntervalSince($0.at) < OFFER_S } ?? false
        switch step(c, byOwner: byOwner, closed: p == .go, large: large, offered: earlier) {
        case .send:
            return .send(p == .go || c == .ask(nil) ? "" : " It was not compacted first: " + refusal(p, s))
        case .offer:
            offered(s.id)
            return .offer(offerText(s, context: context, tool: tool))
        case .compactFirst:
            offers[s.id] = nil
            return .compactFirst
        }
    }

    /// Whether the dispatcher's choice is offered to compact first (its context, saved as offered), or nil.
    @MainActor static func offerable(_ s: AgentSession) -> SessionReader.Context? {
        let context = SessionReader.Context.now(s)
        guard (context.tokens ?? 0) >= OFFER_TOKENS, plan(s) == .go else { return nil }
        offered(s.id)
        return context
    }

    /// The first call's answer: nothing sent; the owner hears the context size and chooses (owner 02.12.2026: «always
    /// tell me its context size before asking»).
    static func offerText(_ s: AgentSession, context: SessionReader.Context, tool: String) -> String {
        "Not sent yet: «\(s.title)» (\(s.agent)) is closed and its context is \(context.size); Clodex can compact it before the task goes (about two minutes; it cannot be undone, its history stays). Tell the owner its context size and ask whether to compact it first: offer_choices with «Send now» and «Compact first, then send». After his answer call \(tool) again with the same arguments\(tool == "ask_codex" ? "" : " (session \(s.id))") and compact false (send now) or true (compact first, then send)."
    }

    /// The task held in the outbox while the session is compacted, sent when the compaction ends, also when it failed
    /// (critic 02.12.2026: a send during it would make the Codex app load the thread or open the Claude chat; queueing
    /// behind the compaction is not possible). What to tell the model; nil: the task could not be held, nothing is
    /// compacted and the caller sends it as without a compaction, adding NOT_HELD.
    @MainActor static func thenSend(_ message: String, to s: AgentSession, context: SessionReader.Context, detail: String, via: String = "") -> String? {
        guard !running.contains(s.id) else {
            return "Not sent: «\(s.title)» is being compacted already; give the task again when that ends (it comes as a notice). Say so in a few words."
        }
        guard let row = Outbox.hold(message, to: s, mark: holdMark()) else { return nil }
        // what the task will wait for after the compaction, said now (the watching session, 03.12.2026: «waits for
        // Claude Desktop» came only when the compaction ended)
        var after = ""
        if Outbox.waits(s), let why = Outbox.cannotOpen(s.id) {
            after = why == Outbox.NOT_RUNNING ? " Claude Desktop is not running: when the compaction ends you start it and open the session, and the task goes then."
                : " When it ends the task still waits: \(why)."
        }
        start(s, line: "compacting, then the task", context: context, via: via, detail: detail) { text, ok in
            let went = Outbox.release(row, s)
            Brain.shared.ask(["role": "developer", "content": text + (ok ? " The task that waited for it: " : " The task that waited for it goes all the same: ") + went + "."],
                             session: s.id)
        }
        return "Compacting «\(s.title)» (its context: \(context.size)) started; the task waits in Clodex and goes when the compaction ends, in about two minutes, also if it fails; both come as a notice.\(after) Say so in a few words."
    }

    /// What the model is told when thenSend could not hold the task and it went without a compaction.
    static let NOT_HELD = " It was not compacted first: Clodex could not keep the task while compacting, so it went the usual way."

    /// The outbox row's hold while its session is compacted: «compact:<Clodex's pid>:<start, seconds>».
    static func holdMark(now: Date = Date()) -> String { "compact:\(ProcessInfo.processInfo.processIdentifier):\(Int(now.timeIntervalSince1970))" }

    /// A hold nobody will clear: its Clodex is gone (a restart), or it is older than a compaction can take, or not
    /// readable.
    static func stale(_ hold: String, now: Date = Date(), alive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) -> Bool {
        let parts = hold.split(separator: ":")
        guard parts.count == 3, parts[0] == "compact", let pid = Int32(parts[1]), let at = Double(parts[2]) else { return true }
        return !alive(pid) || now.timeIntervalSince1970 - at > LIMIT + 60
    }

    // MARK: checks

    /// --compact-session-test: the closed/open decision, the offer's steps and threshold, the hold's age, the context
    /// read after a compaction — on made-up sessions.
    static func selfTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append("compact: " + what) } }
        expect(decide(Facts(kind: .claude)) == .go, "a closed Claude chat, signed in, goes")
        expect(decide(Facts(kind: .claude, live: true)) == .open("Claude Desktop runs it now"), "a live Claude chat is open")
        expect(decide(Facts(kind: .claude, writtenAgo: 20)) == .recent, "a chat written 20 s ago waits")
        expect(decide(Facts(kind: .claude, writtenAgo: 600)) == .go, "a chat written 10 minutes ago goes")
        expect(decide(Facts(kind: .claude, signedIn: false)) == .signIn, "no subscription sign-in: refused")
        expect(decide(Facts(kind: .claude, live: true, signedIn: false)) == .open("Claude Desktop runs it now"), "open says open before the sign-in")
        expect(decide(Facts(kind: .claude, running: true, live: true)) == .running, "one being compacted says so")
        expect(decide(Facts(kind: .codex)) == .go, "a free Codex thread goes")
        expect(decide(Facts(kind: .codex, holders: ["pid 1"], byApp: true)) == .open("the Codex app has it loaded"), "a thread the app holds is open")
        expect(decide(Facts(kind: .codex, holders: ["pid 1"], busy: true)) == .open("another program holds it (pid 1)"), "another holder is named")
        expect(decide(Facts(kind: .codex, busy: true)) == .busy, "a running turn")
        expect(decide(Facts(kind: .codex, queued: 2)) == .queued(2), "messages queued in the Codex app")
        expect(decide(Facts(kind: .codex, tool: false)) == .noCodex, "no codex command")

        expect(step(.ask(nil), byOwner: true, closed: true, large: true, offered: false) == .offer, "a large closed one is offered")
        expect(step(.ask(nil), byOwner: true, closed: true, large: false, offered: false) == .send, "below the threshold it goes")
        expect(step(.ask(nil), byOwner: true, closed: false, large: true, offered: false) == .send, "an open one goes as before")
        expect(step(.ask(nil), byOwner: false, closed: true, large: true, offered: false) == .send, "an event's turn is never offered")
        expect(step(.ask(true), byOwner: true, closed: true, large: true, offered: true) == .compactFirst, "the owner's yes compacts")
        expect(step(.ask(true), byOwner: true, closed: true, large: true, offered: false) == .offer, "a yes without an earlier offer is asked")
        expect(step(.ask(true), byOwner: false, closed: true, large: true, offered: true) == .send, "an event's yes never compacts")
        expect(step(.ask(false), byOwner: true, closed: true, large: true, offered: true) == .send, "«send now» sends")
        expect(step(.first, byOwner: false, closed: true, large: false, offered: false) == .compactFirst, "the owner's choice to the dispatcher's question")
        expect(step(.first, byOwner: true, closed: false, large: true, offered: true) == .send, "a session no longer closed: sent")
        expect(step(.now, byOwner: true, closed: true, large: true, offered: false) == .send, "the dispatcher's own delivery is not offered")
        let s = AgentSession(kind: .codex, id: "t", cli: "t", title: "Site", cwd: "", model: "", updated: Date(), open: true)
        let offer = offerText(s, context: SessionReader.Context(tokens: 247_000, window: 828_000), tool: "give_task")
        expect(offer.contains("its context is 247 thousand of 828 thousand tokens") && offer.contains("«Compact first, then send»")
               && offer.contains("«Send now»"), "the offer names the context size and both choices")
        expect(!refusal(.signIn, s).lowercased().contains("settings"), "the missing sign-in is stated, not urged")

        let now = Date(timeIntervalSince1970: 1_000_000)
        expect(!stale("compact:42:\(1_000_000 - 100)", now: now, alive: { _ in true }), "a running compaction's hold stays")
        expect(stale("compact:42:\(1_000_000 - 100)", now: now, alive: { _ in false }), "a hold of a Clodex gone is released")
        expect(stale("compact:42:\(1_000_000 - Int(LIMIT) - 61)", now: now, alive: { _ in true }), "a hold past its time is released")
        expect(stale("junk", now: now, alive: { _ in true }), "an unreadable hold is released")
        expect(claudeArgs(transcript: "/x/a.jsonl", model: "claude-opus-5-5[1m]").suffix(2) == ["--model", "claude-opus-5-5[1m]"],
               "the session's model goes as recorded")

        // 02.12.2026: a chat compacted at 01:33:05 from 137 488 tokens was told as «137k» at 01:36, before its next turn
        func usage(_ t: String, _ n: Int) -> String {
            #"{"type":"assistant","timestamp":"\#(t)","message":{"usage":{"input_tokens":\#(n),"cache_read_input_tokens":0}}}"#
        }
        let boundary = #"{"type":"system","subtype":"compact_boundary","timestamp":"2026-12-02T01:33:05.000Z","compactMetadata":{"trigger":"manual","preTokens":137488,"postTokens":24186}}"#
        let just = SessionReader.Context.of([usage("2026-12-02T01:32:28.000Z", 137_025), boundary].joined(separator: "\n"), kind: .claude)
        expect(just.tokens == nil && just.fresh && just.before == 137_488 && just.after == 24_186, "a compaction after the last size: not the old size")
        expect(just.size.contains("just compacted from 137 thousand") && !just.chip.contains("137"), "it is said as just compacted, never as 137k")
        expect(!just.size.contains("24 thousand"), "what the compaction left is no figure to say (the exact size or none)")
        expect(step(.ask(nil), byOwner: true, closed: true, large: (just.tokens ?? 0) >= OFFER_TOKENS, offered: false) == .send,
               "the old size does not make an offer")
        let later = SessionReader.Context.of([usage("2026-12-02T01:32:28.000Z", 137_025), boundary, usage("2026-12-02T01:36:26.000Z", 107_801)]
            .joined(separator: "\n"), kind: .claude)
        expect(later.tokens == 107_801 && !later.fresh && later.before == 137_488, "the first turn after it gives the size again")
        let codex = [#"{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":200000}}}}"#,
                     #"{"type":"compacted","timestamp":"2026-12-02T01:33:05.000Z","payload":{}}"#].joined(separator: "\n")
        expect(SessionReader.Context.of(codex, kind: .codex).tokens == nil, "a Codex thread compacted after its last size: not the old size")
        return failed
    }

}
