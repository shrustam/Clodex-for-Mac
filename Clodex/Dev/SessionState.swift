import AppKit
import Foundation

/// One agent session's state at a moment, by one set of rules (30.11.2026: it was worked out in about nine places, and
/// the refusal of a named session depended on the routing trial): its kind (idle, busy, held by its question form,
/// waiting for an approval, closed, or why Clodex cannot write into it now), whether a message can go in now (reach)
/// and the reason in words.
///
/// The whole snapshot (`of`) reads a Probe, which is taken off the main thread (files, ps, SQLite). Its parts are the
/// rules each caller uses alone, with no more reads than it made before: an open Claude chat by its live row (`chat`),
/// a Codex turn by its journal (`turn`), what a session is made to refuse (`Blocked`). Values and pure functions only:
/// no caches.
struct SessionState: Equatable {
    enum Kind: String {
        case idle, busy, form, approval, closed, stale, refuses, ambiguous, channel, archived, new, none
        case noChannel = "no-channel", noRecord = "no-record", desktopOff = "desktop-off", noCodex = "no-codex"
        case notApp = "not-app", loadedElsewhere = "loaded-elsewhere", otherAppServer = "other-app-server"
        case appClosed = "app-closed", notDesktop = "not-desktop"
    }

    /// yes: a message is written now (it starts at once, or waits in the session's own queue: the kind says which);
    /// no: Clodex cannot write into it now; resume: a closed chat Clodex opens first; unknown: not checkable read-only.
    enum Reach: String { case yes, no, unknown, resume }

    let kind: Kind
    let reach: Reach
    let reason: String
    /// An open Claude chat: what its live row says it waits for (its question form, a permission); empty: nothing.
    var waitingFor = ""
    /// A Codex thread made with approvals «never».
    var never = false

    var short: String { "\(reach.rawValue) · \(kind.rawValue)" }
    var line: String { "\(short): \(reason)" }

    /// A message written into the open chat now waits in Claude Desktop's queue: the chat is not idle, or its row
    /// waits for its user (whatever its status), rather than starting its turn.
    var queued: Bool { kind != .idle || !waitingFor.isEmpty }

    /// Why Clodex does not write a task into this session, or nil. A Claude chat: only what it is made to refuse (a
    /// Bypass one, a scheduled task's: Bypass stays refused, for security); a closed, archived or channel-less chat is
    /// left to the outbox and the send, which say why. A Codex thread: made with approvals «never» (Codex cannot ask
    /// there for what a task needs), or one Clodex cannot write into now (another process holds it: the Codex app shows
    /// it read-only; Codex missing; archived).
    func refusal(_ agent: AgentSession.Kind) -> String? {
        guard agent == .codex else { return kind == .refuses ? reason : nil }
        if never { return Blocked.never.why }
        guard reach == .no else { return nil }
        switch kind {
        case .loadedElsewhere: return reason + ": close that program or wait until it ends, then ask again"
        case .noCodex: return "Codex is not installed: install the Codex app (it brings the codex command), then ask again"
        case .archived: return "it is archived: unarchive it in the Codex app (Archived threads), then ask again"
        default: return reason
        }
    }

    /// give_task's refusal of a named session, run where it ran before (the main thread) with no more reads: a Claude
    /// chat by its record alone (the whole state would read its channel's key too), a Codex thread by its state.
    static func refusal(_ s: AgentSession, _ p: Probe) -> String? {
        s.kind == .claude ? Blocked.of(claude: s.id)?.why : of(s, p).refusal(.codex)
    }

    /// Why a Claude chat cannot take a task now, checked on the main thread just before sending (the dispatcher's
    /// choice): refusing, archived, held by its question form. nil: it can (a closed one goes through the outbox).
    @MainActor static func blockedNow(claude id: String) -> String? {
        if let b = Blocked.of(claude: id) { return b.short }
        guard let r = ClaudeDesktop.record(id) else { return "no Claude Desktop record of it" }
        if r["isArchived"] as? Bool == true { return "archived" }
        if open(host: id)?.kind == .form { return "held by its question form" }
        return nil
    }

    // MARK: what a session is made to refuse

    /// Why Clodex can never write into a session, whatever its state (owner 29.11.2026: Clodex kept switching Claude
    /// Desktop to the daily checks' chats): a scheduled task's chat gets no message channel, a Bypass chat refuses, a
    /// Codex thread made with approvals «never» cannot ask for what a task needs.
    enum Blocked {
        case scheduled, bypass, never

        static func of(record r: [String: Any]) -> Blocked? {
            if let task = r["scheduledTaskId"] as? String, !task.isEmpty { return .scheduled }
            return bypass(r) ? .bypass : nil
        }

        /// A Claude chat, from Claude Desktop's own record of it (one file read).
        static func of(claude host: String) -> Blocked? { ClaudeDesktop.record(host).flatMap { of(record: $0) } }

        static func bypass(_ r: [String: Any]) -> Bool { r["permissionMode"] as? String == "bypassPermissions" }

        /// In a few words, for the session pickers.
        var short: String {
            switch self {
            case .scheduled: return "a scheduled task's session"
            case .bypass: return "Bypass permissions mode"
            case .never: return "made with approvals «never»"
            }
        }

        /// With what the owner can do, for the model.
        var why: String {
            switch self {
            case .scheduled:
                return "it is a scheduled task's session, and Claude Desktop gives those no message channel; type it into that session yourself"
            case .bypass:
                return "that session runs in Bypass permissions, and Clodex doesn't write there: switch the permission mode at the bottom of that session, next to the input, to another one (e.g. Auto)"
            case .never:
                return "the session was made with approvals «never», so Codex could not ask there for what a task needs: write in it yourself, or name another session"
            }
        }
    }

    // MARK: an open Claude chat

    /// An open chat by its live row alone (nothing read): held by its question form (the live waiting status with what
    /// it waits for: a form is gone when Claude restarts, an old question in the transcript holds nothing), idle, or busy
    /// with any other status. What the row waits for is kept whatever the status (queued, read_session).
    static func chat(_ row: [String: Any]) -> SessionState {
        let waiting = row["waitingFor"] as? String ?? "", status = row["status"] as? String ?? ""
        if status == "waiting" && !waiting.isEmpty {
            return SessionState(kind: .form, reach: .yes, reason: "open, held by its question form: the message is written now and waits until the owner answers the form there",
                                waitingFor: waiting)
        }
        if status == "idle" {
            return SessionState(kind: .idle, reach: .yes, reason: "open and idle: the message starts its turn now", waitingFor: waiting)
        }
        return SessionState(kind: .busy, reach: .yes, reason: "open, status \(status.isEmpty ? "unknown" : status): Claude Desktop queues the message for after its turn",
                            waitingFor: waiting)
    }

    /// The open chat's state from Claude Desktop's live rows, by the Desktop chat's id; nil when it is not open. One
    /// read of the rows.
    static func open(host: String) -> SessionState? {
        ClaudeDesktop.live().first { $0["hostSessionId"] as? String == host }.map(chat)
    }

    /// The same by the chat's Claude Code session id.
    static func open(cli: String) -> SessionState? {
        ClaudeDesktop.live().first { $0["sessionId"] as? String == cli }.map(chat)
    }

    /// A Desktop chat: refusing (Blocked); open (one live row, a message channel whose socket and key match its process)
    /// and idle, busy or held by its question form; or not open: archived (whether opening revives one is not checked:
    /// blocked), Claude Desktop down, closed (reachable by resume: the outbox opens it).
    static func claude(rows: [[String: Any]], record: [String: Any]?, desktopUp: Bool, channel: ([String: Any]) -> String?) -> SessionState {
        if let r = record, let b = Blocked.of(record: r) { return SessionState(kind: .refuses, reach: .no, reason: b.why) }
        if rows.count > 1 { return SessionState(kind: .ambiguous, reach: .no, reason: "\(rows.count) open rows for this chat: Clodex sends into none") }
        if let row = rows.first {
            if row["messagingSocketPath"] as? String == nil {
                return SessionState(kind: .noChannel, reach: .no, reason: "open, but Claude Desktop gives it no message channel")
            }
            if let bad = channel(row) { return SessionState(kind: .channel, reach: .no, reason: "open, but " + bad) }
            return chat(row)
        }
        guard let r = record else { return SessionState(kind: .noRecord, reach: .unknown, reason: "no Claude Desktop record of this chat on this Mac") }
        if r["isArchived"] as? Bool == true { return SessionState(kind: .archived, reach: .no, reason: "archived in Claude Desktop") }
        guard desktopUp else {
            // owner 03.12.2026: «if Claude or Codex has to be opened, Clodex opens what it needs»: a task or answer the
            // owner gives starts Claude Desktop (Outbox.launch) and opens the chat; signed out, a notice tells
            return SessionState(kind: .desktopOff, reach: .resume,
                                reason: "no Claude Desktop chat runs now (it is closed, or not signed in): Clodex starts Claude Desktop for the owner's task and opens this chat; signed out, a notice says so")
        }
        // owner 29.11.2026: «we can write into closed sessions»: the outbox opens it (claude://code/continue) and sends
        return SessionState(kind: .closed, reach: .resume,
                            reason: "not open: Clodex opens it once (claude://code/continue) and sends a few seconds later (3 of 3 went on 28–29.11)")
    }

    /// What is wrong with an open chat's channel, or nil: the protocol, the socket there, its key matching its process
    /// (the key is read and dropped; nothing is connected or sent).
    static func channel(_ row: [String: Any]) -> String? {
        guard row["peerProtocol"] as? Int == 1, let path = row["messagingSocketPath"] as? String, path.hasPrefix("/"),
              let pid = row["pid"] as? Int else { return "its channel's protocol is not supported" }
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFSOCK else { return "its channel's socket is missing" }
        guard (try? ClaudeDesktop.token(pid: pid, row: row, path: path)) != nil else { return "its channel's key does not match its Claude process" }
        return nil
    }

    // MARK: a Codex thread

    /// A Codex thread's last turn: running, how long its journal has not changed, whether its last model step is a tool
    /// call with no output yet (CodexApp.awaitsApproval) or one asking to run outside the sandbox (CodexApp.escalation).
    struct Turn: Equatable {
        let running: Bool
        let quiet: Double
        let onCall: Bool
        var beforeApp = false   // its journal last changed before the running Codex app started: an approval it waited on is gone
        var escalated = false
    }

    /// A running turn: left from before the Codex app restarted (stale); waiting for an approval — a call asking to run
    /// outside the sandbox after CodexTurn.ESCALATION_S, any call standing a minute; its journal unchanged for 30
    /// minutes (stale: a crash, or stuck); else busy. `tail`: notes added to the reason.
    static func turn(_ t: Turn, tail: String = "") -> SessionState {
        let minutes = Int(t.quiet / 60)
        if t.beforeApp {
            return SessionState(kind: .stale, reach: .unknown, reason: "a turn shows as running from before the Codex app restarted: what it waited on is likely gone (not checked)" + tail)
        }
        if t.escalated && t.quiet > CodexTurn.ESCALATION_S || t.onCall && t.quiet >= 60 {
            return SessionState(kind: .approval, reach: .yes, reason: "its turn stands on a tool call for \(minutes) min, likely the owner's approval in the Codex app: a queued message waits behind it" + tail)
        }
        if t.quiet > 1800 {
            return SessionState(kind: .stale, reach: .unknown, reason: "a turn shows as running, its journal unchanged for \(minutes) min: left open by a crash, or stuck" + tail)
        }
        return SessionState(kind: .busy, reach: .yes, reason: "its turn runs: a queued message starts after it" + tail)
    }

    /// A thread's turn as its journal shows it now, for a task just queued there (on the main thread, as before): its
    /// rollout found by a walk of Codex's sessions folder, its last step read; taken as running (the journal alone does
    /// not say). Nil without a rollout.
    static func journal(thread: String) -> SessionState? {
        guard let rollout = Executors.rollouts([thread])[thread] else { return nil }
        guard CodexApp.awaitsApproval(rollout) else { return turn(Turn(running: true, quiet: 0, onCall: false)) }
        let changed = (try? rollout.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return turn(Turn(running: true, quiet: changed.map { Date().timeIntervalSince($0) } ?? 0, onCall: true))
    }

    /// A task Clodex handed over to a Codex thread the old way runs as «codex exec resume <thread>» until it ends (a
    /// process, not the Codex app's own turns: those are the Probe's).
    static func codexRunning(_ id: String) -> Bool {
        Shell.run("/usr/bin/pgrep", ["-f", "codex.* resume .*" + id], timeout: 10).status == 0
    }

    /// A Codex thread's turn now, in words for read_session: a «codex exec resume» process, else the Codex app's last
    /// turn in its history (a running one judged as the probe does: busy, on an approval, or stale), else what is known
    /// (03.12.2026: only that process was looked for, and a Codex app thread in the middle of a turn was told «idle now»).
    static func codexNow(_ id: String) -> String {
        if codexRunning(id) { return "working now (a codex resume process runs it)" }
        let last = CodexApp.file("thread_history_").flatMap {
            CodexApp.query($0, "SELECT status, MAX(rollout_ordinal) AS n FROM thread_turns WHERE thread_id = ?", [id]).first
        }
        let thread = CodexApp.file("state_").flatMap {
            CodexApp.query($0, "SELECT rollout_path, source FROM threads WHERE id = ?", [id]).first
        }
        if let status = last?["status"] as? String {
            guard status == "inProgress" else { return "idle now (its last turn in the Codex app: \(status))" }
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: CodexApp.BUNDLE).first?.processIdentifier
            guard app != nil else { return "not known: a turn shows as running, but the Codex app is not running (likely cut off, not checked)" }
            guard let path = thread?["rollout_path"] as? String else { return "working now (a turn runs in the Codex app)" }
            let url = URL(fileURLWithPath: path)
            let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let s = turn(Turn(running: true, quiet: Date().timeIntervalSince(changed), onCall: CodexApp.awaitsApproval(url),
                              beforeApp: app.flatMap(started).map { changed < $0 } ?? false))
            switch s.kind {
            case .busy: return "working now (\(s.reason))"
            case .approval: return "waiting for the owner's approval in the Codex app (\(s.reason))"
            default: return "not known (\(s.reason))"
            }
        }
        // not in the app's history: a codex exec thread ends with its process
        if thread?["source"] as? String == "exec" { return "idle now (a codex exec thread, no process runs it)" }
        return "not known: neither the Codex app's history nor a codex process shows its turn"
    }

    /// A Codex thread: the Codex app's own (codex queue and the wake link take it), not archived, not loaded by another
    /// process (the app then shows «This chat is open in another app»), its turn idle, running, or standing on a call.
    static func codex(thread r: [String: Any]?, turn t: Turn?, installed: Bool, appUp: Bool, loader: String?, other: String?, queued: Int) -> SessionState {
        guard installed else { return SessionState(kind: .noCodex, reach: .no, reason: "no codex command on this Mac") }
        guard let r else { return SessionState(kind: .noRecord, reach: .unknown, reason: "not among the Codex app's threads") }
        let never = r["approval_mode"] as? String == "never"
        func state(_ kind: Kind, _ reach: Reach, _ reason: String) -> SessionState {
            SessionState(kind: kind, reach: reach, reason: reason, never: never)
        }
        if r["archived"] as? Int64 != 0 { return state(.archived, .no, "archived in Codex") }
        let source = r["source"] as? String ?? ""
        if source != "vscode" {
            return state(.notApp, .unknown, "a \(source.isEmpty ? "?" : source) thread, not the Codex app's: codex queue and the wake link were checked only on the app's threads")
        }
        if let loader { return state(.loadedElsewhere, .no, "loaded by another process (\(loader)): the Codex app shows it read-only") }
        var notes: [String] = []
        if never { notes.append("approvals «never»: ask_codex passes such threads by, Codex cannot ask for what a task needs there") }
        if queued > 0 { notes.append("\(queued) message\(queued == 1 ? "" : "s") already queued for it") }
        let tail = notes.isEmpty ? "" : "; " + notes.joined(separator: "; ")
        if let other { return state(.otherAppServer, .unknown, "another codex app-server runs (\(other)): which threads it holds is not visible" + tail) }
        guard appUp else {
            return state(.appClosed, .unknown, "the Codex app is not running: the wake link should start it and the queue then runs (not checked)" + tail)
        }
        if let t, t.running {
            var s = turn(t, tail: tail)
            s.never = never
            return s
        }
        return state(.idle, .yes, "the Codex app's thread, not loaded elsewhere, the app running, no turn running: a queued message starts at once" + tail)
    }

    /// Another process holding the thread (a codex command naming it, or the app-server of a Clodex job helper for it:
    /// the queue refused, the turn runs there), and any other codex app-server outside the Codex app (which threads it
    /// holds is not visible). Clodex's job watchers and codex queue only read or queue.
    static func loaders(of id: String, _ p: Probe) -> (String?, String?) {
        let byPid = Dictionary(p.procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        func isCodex(_ c: String) -> Bool {
            let exe = c.split(separator: " ").first.map(String.init) ?? ""
            return exe == "codex" || exe.hasSuffix("/codex")
        }
        func underApp(_ pid: Int32) -> Bool {
            var at = pid
            for _ in 0..<16 {
                if at == p.codexApp { return true }
                guard let up = byPid[at]?.ppid, up > 1 else { return false }
                at = up
            }
            return false
        }
        var other: String?
        for q in p.procs where isCodex(q.command) && !q.command.contains(" queue ") && !underApp(q.pid) {
            // only the pid and the subcommand are kept (a command may carry a prompt)
            if q.command.contains(id) { return ("pid \(q.pid): codex \(q.command.split(separator: " ").dropFirst().first ?? "")", nil) }
            guard q.command.contains(" app-server") else { continue }
            if let parent = byPid[q.ppid], parent.command.contains(CodexTurn.FLAG) {
                if parent.command.contains(id) { return ("pid \(q.pid): the app-server of Clodex's job helper for it", nil) }
            }
            other = "pid \(q.pid)"
        }
        return (nil, other)
    }

    // MARK: the whole snapshot

    /// The turns the probe looks at, and the sessions `--sessions` lists: started in the last days.
    static let TURN_DAYS = 3.0

    /// The states the snapshot is read from, taken once (before a task changes them, when Brain passes it): Claude
    /// Desktop's open chats, the processes, the Codex app, its threads' running turns and queues. All reads: files, ps,
    /// SQLite — never on the main thread.
    struct Probe {
        struct Proc { let pid: Int32; let ppid: Int32; let command: String }
        var live: [[String: Any]] = []
        var procs: [Proc] = []
        var codexApp: Int32?
        var installed = false
        var turns: [String: Turn] = [:]
        var queued: [String: Int] = [:]
        var jobs: Set<Int>? = nil      // the Codex jobs running before the task: its own job holds nothing

        static func now() -> Probe {
            var p = Probe()
            p.live = ClaudeDesktop.live()
            p.procs = (AreaClaims.run("/bin/ps", ["-axww", "-o", "pid=,ppid=,command="], env: [:]) ?? "").split(separator: "\n").compactMap { line in
                let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                guard parts.count == 3, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { return nil }
                return Proc(pid: pid, ppid: ppid, command: String(parts[2]))
            }
            p.codexApp = NSRunningApplication.runningApplications(withBundleIdentifier: CodexApp.BUNDLE).first?.processIdentifier
            p.installed = CodexJobs.binary != nil
            let appStart = p.codexApp.flatMap(started)
            p.jobs = Set(AreaClaims.codexJobs().map(\.job))
            if let history = CodexApp.file("thread_history_"), let state = CodexApp.file("state_") {
                let since = Int64(Date().addingTimeInterval(-TURN_DAYS * 86400).timeIntervalSince1970)
                // the last turn of each thread with a turn lately (SQLite takes the bare column from the MAX row)
                let last = CodexApp.query(history, "SELECT thread_id, status, MAX(rollout_ordinal) AS n FROM thread_turns WHERE started_at >= ? GROUP BY thread_id",
                                          [String(since)])
                for r in last where r["status"] as? String == "inProgress" {
                    guard let id = r["thread_id"] as? String,
                          let path = CodexApp.query(state, "SELECT rollout_path FROM threads WHERE id = ?", [id]).first?["rollout_path"] as? String else { continue }
                    let url = URL(fileURLWithPath: path)
                    let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    p.turns[id] = Turn(running: true, quiet: Date().timeIntervalSince(changed), onCall: CodexApp.awaitsApproval(url),
                                       beforeApp: appStart.map { changed < $0 } ?? false)
                }
            }
            if let queue = CodexApp.file("queue_") {
                for r in CodexApp.query(queue, "SELECT thread_id, COUNT(*) AS n FROM queued_items GROUP BY thread_id", []) {
                    if let id = r["thread_id"] as? String { p.queued[id] = Int(r["n"] as? Int64 ?? 0) }
                }
            }
            return p
        }
    }

    /// When a process started (sysctl), nil when it is gone.
    static func started(_ pid: Int32) -> Date? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }

    /// A session's state from the probe: a Claude chat by its id (local_…), a Codex thread.
    static func of(_ s: AgentSession, _ p: Probe) -> SessionState {
        s.kind == .claude ? claude(id: s.id, p) : of(id: s.id, p)
    }

    /// A session id as the routing writes it: a Desktop chat (local_…), a Codex thread, a new thread, none.
    static func of(id: String, _ p: Probe) -> SessionState {
        if id.hasPrefix("local_") { return claude(id: id, p) }
        if id == "codex-new" || id == "new" { return SessionState(kind: .new, reach: .unknown, reason: "a new session: there was none to check") }
        if id.hasPrefix("codex-job-") {
            guard let job = Int(id.dropFirst(10)), let thread = CodexJobs.thread(job) else {
                return SessionState(kind: .new, reach: .unknown, reason: "a new Codex thread made for this task; its id is not written yet")
            }
            return SessionState(kind: .new, reach: .unknown, reason: "a new Codex thread made for this task: \(thread)")
        }
        if id.range(of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression) != nil {
            let row = CodexApp.file("state_").flatMap {
                CodexApp.query($0, "SELECT archived, source, COALESCE(thread_source, '') AS thread_source, approval_mode FROM threads WHERE id = ?", [id]).first
            }
            let (loader, other) = loaders(of: id, p)
            var s = codex(thread: row, turn: p.turns[id], installed: p.installed, appUp: p.codexApp != nil, loader: loader, other: other,
                          queued: p.queued[id] ?? 0)
            s.never = row?["approval_mode"] as? String == "never"
            return s
        }
        return SessionState(kind: id.isEmpty ? .none : .notDesktop, reach: .unknown,
                            reason: id.isEmpty ? "no session" : "not a Claude Desktop chat nor a Codex thread (a Claude Code CLI session?): Clodex has no way to write into it")
    }

    private static func claude(id: String, _ p: Probe) -> SessionState {
        claude(rows: p.live.filter { $0["hostSessionId"] as? String == id }, record: ClaudeDesktop.record(id),
               desktopUp: !p.live.isEmpty, channel: channel)
    }
}
