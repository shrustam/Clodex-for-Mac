import AppKit
import Foundation

/// A Codex thread the owner names, compacted (owner 29.11.2026: «Clodex should be able to compact a chat», then «only
/// Codex»): Codex sums up the thread's context, so its next turns carry a summary instead of the whole conversation.
/// The history stays: the Codex app still shows every turn, and the compaction is one more turn with a «context
/// compacted» item. It cannot be undone.
///
/// Only a thread the Codex app does not have open: its writer lock (~/.codex/thread-writer-locks/<id>.lock, held by the
/// app's own app-server while the thread is open there) is free. Then Clodex runs `codex app-server` over stdio, resumes
/// the thread with its own settings and folder (excludeTurns) and calls thread/compact/start; the end is item/completed of type
/// contextCompaction and turn/completed. No tool runs in that turn, so a thread with approvals «never» is compacted too.
/// Checked 29.11.2026 on Codex 0.171: threads of 111 267 and 70 125 tokens came to 31 484 and 35 080 in 100 and 54 s.
///
/// What does not work, and is never sent (29.11.2026): «/compact» through `codex queue` is a plain message to the model
/// (a whole turn, 118 000 tokens, nothing compacted), and through a Claude chat's message channel Claude Code skips the
/// command (peer messages run no slash commands). A Claude chat is compacted only by /compact typed in it, or by Claude
/// Desktop itself when its context is nearly full.
enum CodexCompact {
    static let LIMIT: TimeInterval = 300

    static let TOOL: [String: Any] = [
        "type": "function", "name": "compact_session",
        "description": "Compact a Codex session the owner names (only when he asks): Codex sums up its context, so its next turns are cheaper; its history stays in the Codex app, and it cannot be undone. It runs in the background, about two minutes; the result comes as a notice. Claude sessions cannot be compacted from outside.",
        "parameters": ["type": "object", "additionalProperties": false, "required": ["session"], "properties": [
            "session": ["type": "string", "description": "The session's name as the owner said it, or its id from a list this tool gave."],
            "open_chat": ["type": "boolean", "description": "True only after this tool offered to open that session and the owner said yes: it is brought up, nothing is compacted."],
            "confirmed": ["type": "boolean", "description": Brain.CONFIRMED]]]]

    /// What a compaction of this session would do.
    enum Plan: Equatable {
        case claude            // a Claude chat: not from outside
        case held(String)      // another process holds the thread (the Codex app has it open)
        case busy              // a turn of it runs
        case running           // Clodex compacts it already
        case noCodex
        case go
    }

    /// The threads being compacted now. Main thread only.
    private static var running: Set<String> = []

    static func lock(_ thread: String) -> URL {
        Executors.codexHome.appendingPathComponent("thread-writer-locks").appendingPathComponent(thread + ".lock")
    }

    /// The processes holding the thread's writer lock: none when there is no lock file or nobody has it open (left by a
    /// crash). When lsof cannot say, the thread counts as held.
    static func holders(_ thread: String) -> [String] {
        let file = lock(thread)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-t", "--", file.path]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return ["unknown (lsof did not run)"] }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let pids = text.split(whereSeparator: \.isNewline).map { "pid " + $0 }
        if p.terminationStatus == 1 && pids.isEmpty { return [] }   // lsof: nobody has it open
        return pids.isEmpty ? ["unknown (lsof exit \(p.terminationStatus))"] : pids
    }

    static func plan(_ s: AgentSession) -> Plan {
        guard s.kind == .codex else { return .claude }
        guard CodexJobs.binary != nil else { return .noCodex }
        if onMainSync({ running.contains(s.id) }) { return .running }
        let held = holders(s.id)
        if !held.isEmpty {
            let app = appProcesses()
            let byApp = held.contains { h in app.contains { h == "pid \($0)" } }
            return .held(byApp ? "the Codex app has it open" : "another program holds it (\(held.joined(separator: ", ")))")
        }
        if CodexJobs.busy(thread: s.id) { return .busy }
        return .go
    }

    /// The tool's answer for the model; a compaction that starts runs in the background and done(text) tells its end.
    @MainActor static func tool(_ args: [String: Any], done: @escaping (String) -> Void) -> String {
        let name = (args["session"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "No session named: ask the owner which Codex session to compact." }
        let found = Executors.named(name)
        guard let s = found.first else {
            return "Nothing compacted: no Claude or Codex session named «\(name)» among this Mac's sessions of the last 30 days (archived ones aside). Ask the owner for its name as the Codex app shows it."
        }
        guard found.count == 1 else {
            return "Nothing compacted yet: \(found.count) sessions fit «\(name)»:\n" + Executors.listed(found)
                + "\nAsk the owner which one, then call compact_session again with its id as session."
        }
        if args["open_chat"] as? Bool == true {
            Executors.show(s)
            Conversation.shared.note("↗ \(s.title)", session: s.id)
            return "Nothing compacted: «\(s.title)» is opened for the owner. Say so in a few words."
        }
        let offer = "Say so in a sentence and offer to open it for him (compact_session again with session \(s.id) and open_chat true)."
        switch plan(s) {
        case .claude:
            return "Not compacted: «\(s.title)» is a Claude session, and Clodex cannot compact Claude sessions from outside (Claude Desktop takes /compact only typed in the session; it also compacts by itself when the context is nearly full). Tell the owner to type /compact in that session. " + offer
        case .held(let why):
            return "Not compacted: \(why), and Clodex does not touch a session open elsewhere. Tell the owner to type /compact in that session in the Codex app. " + offer
        case .busy:
            return "Not compacted: a turn of «\(s.title)» is running. Say so; it can be compacted after that turn ends."
        case .running:
            return "«\(s.title)» is being compacted already; the result comes as a notice."
        case .noCodex:
            return "Not compacted: Codex is not installed (no codex command on this Mac)."
        case .go:
            break
        }
        running.insert(s.id)
        Conversation.shared.note("⇲ \(s.title) · compacting", session: s.id)
        Log.info("compact", "started", ["thread": s.id])
        let title = s.title, thread = s.id, cwd = s.cwd
        Thread.detachNewThread {
            let text: String
            do {
                let r = try run(thread: thread, cwd: cwd) { _ in }
                text = "The Codex session «\(title)» was compacted: \(tokens(r.before)) → \(tokens(r.after)) tokens of context. Its history stays in the Codex app; its next turns carry the summary."
                Log.info("compact", "done", ["thread": thread, "before": r.before ?? -1, "after": r.after ?? -1])
            } catch {
                text = "The Codex session «\(title)» was not compacted: \(error)"
                Log.warn("compact", "failed", ["thread": thread, "error": "\(error)"])
            }
            DispatchQueue.main.async {
                running.remove(thread)
                done(text)
            }
        }
        return "Compacting the Codex session «\(s.title)» started; it takes about two minutes, and the result comes as a notice. Say so in a few words."
    }

    static func tokens(_ n: Int?) -> String { n.map { String($0) } ?? "?" }

    /// The compaction itself, waiting for its end (at most LIMIT): the context's tokens before and after, as Codex
    /// counts them (the last turn's total, then the compaction's). Throws when it did not complete.
    static func run(thread: String, cwd: String, say: @escaping (String) -> Void) throws -> (before: Int?, after: Int?) {
        guard let binary = CodexJobs.binary else { throw CodexTurn.Failure(description: "Codex is not installed") }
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

    private static func onMainSync<T>(_ f: () -> T) -> T { Thread.isMainThread ? f() : DispatchQueue.main.sync(execute: f) }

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
}
