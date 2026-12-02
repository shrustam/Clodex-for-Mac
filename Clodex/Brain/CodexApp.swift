import AppKit
import Foundation
import SQLite3

/// The Codex app's own way into its threads (owner 29.11.2026: «use the existing sessions; the ones Clodex makes do not
/// show until Codex restarts, and then they cannot be written in: "This is open in another app"»). A thread has one
/// writer: the app-server that has it loaded. A turn Clodex ran through its own app-server made Clodex's process the
/// writer, and the Codex app showed the thread read-only while it lived. `codex queue --thread <id> --message <text>`
/// puts a message in the thread's queue (queue_*.sqlite) and `codex://threads/wake/<id>` tells the Codex app to take
/// it: the app runs the turn itself, so the thread stays the app's — listed at once, shown live, open to the owner's
/// next message. Checked 29.11.2026 on Codex 0.171: a queued message to an old thread and the first message of a
/// thread just made (thread/start, no turn) both ran in the app within 5 s, and the new one was in its list.
/// Turns are read from the app's thread history (thread_history_*.sqlite), threads from its state (state_*.sqlite).
enum CodexApp {
    static let BUNDLE = "com.openai.codex"

    static var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: BUNDLE).isEmpty }

    /// Queues the message for the thread; throws with Codex's own words when it refuses, and when it does not answer
    /// within QUEUE_S (review 02.12.2026: it was waited for without a limit, so a stuck `codex queue` held the job).
    static let QUEUE_S = 60.0
    static func queue(thread: String, message: String) throws {
        guard let binary = CodexJobs.binary else { throw CodexTurn.Failure(description: CodexJobs.MISSING) }
        let r = Shell.run(binary, ["queue", "--thread", thread, "--message", message], errors: true, timeout: QUEUE_S,
                          what: "codex queue", log: "codex")
        guard r.status == 0 else {
            throw CodexTurn.Failure(description: "codex queue: " + r.out.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))
        }
    }

    /// Tells the Codex app to take the thread's queued messages, in the background (it starts the app if it is closed).
    static func wake(_ thread: String) {
        guard let url = URL(string: "codex://threads/wake/\(thread)") else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.open(url, configuration: config)
    }

    /// Brings the thread up in the Codex app (owner 29.11.2026: «open the chat so I just click the permission»).
    static func show(_ thread: String) {
        guard let url = URL(string: "codex://threads/\(thread)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Takes back the thread's queued messages that begin with head (Clodex's own, not yet taken by the app): their
    /// count. The queue has no command for it; a row deleted is what the app does when it takes one (its triggers
    /// tell the app). A message is one of the strings of its row's payload.
    static func unqueue(thread: String, head: String) -> Int {
        guard let path = file("queue_") else { return 0 }
        let ids = query(path, "SELECT id, payload_json FROM queued_items WHERE thread_id = ?", [thread]).compactMap { r -> String? in
            guard let id = r["id"] as? String, let payload = r["payload_json"] as? String,
                  let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8), options: [.fragmentsAllowed]) else { return nil }
            return strings(json).contains { $0.hasPrefix(head) } ? id : nil
        }
        guard !ids.isEmpty else { return 0 }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); return 0 }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)
        var gone = 0
        for id in ids {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM queued_items WHERE id = ?", -1, &statement, nil) == SQLITE_OK else { continue }
            sqlite3_bind_text(statement, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            if sqlite3_step(statement) == SQLITE_DONE { gone += Int(sqlite3_changes(db)) }
            sqlite3_finalize(statement)
        }
        return gone
    }

    /// Every string in a JSON value.
    static func strings(_ json: Any) -> [String] {
        switch json {
        case let s as String: return [s]
        case let a as [Any]: return a.flatMap(strings)
        case let o as [String: Any]: return o.values.flatMap(strings)
        default: return []
        }
    }

    /// Messages of the thread still waiting in the queue.
    static func queued(_ thread: String) -> Int {
        guard let db = file("queue_") else { return 0 }
        return Int(query(db, "SELECT COUNT(*) AS n FROM queued_items WHERE thread_id = ?", [thread]).first?["n"] as? Int64 ?? 0)
    }

    /// The turn that began with this message, sent at or after `since` (ms): its id, status (inProgress, completed,
    /// interrupted, failed), error and last agent message; nil until it began. The text is compared here, not in SQL:
    /// Swift's == takes a letter written precomposed or as a base and a combining mark as equal, SQLite compares bytes (29.11.2026: a
    /// task the app had taken was not recognized).
    static func turn(thread: String, message: String, since: Int64) -> (id: String, status: String, error: String, last: String)? {
        guard let db = file("thread_history_") else { return nil }
        let rows = query(db, """
            SELECT t.turn_id, t.status, COALESCE(t.error_json, '') AS error,
                   COALESCE(json_extract(u.item_json, '$.content[0].text'), '') AS text,
                   COALESCE((SELECT json_extract(a.item_json, '$.text') FROM thread_items a
                             WHERE a.thread_id = t.thread_id AND a.item_id = t.final_agent_item_id), '') AS last
            FROM thread_items u JOIN thread_turns t ON t.thread_id = u.thread_id AND t.turn_id = u.turn_id
            WHERE u.thread_id = ? AND u.item_type = 'userMessage' AND u.created_at_ms >= ?
            ORDER BY u.created_at_ms
            """, [thread, String(since - 5000)])
        let wanted = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let r = rows.first(where: { ($0["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == wanted }),
              let id = r["turn_id"] as? String else { return nil }
        return (id, r["status"] as? String ?? "", r["error"] as? String ?? "", r["last"] as? String ?? "")
    }

    /// The agent messages of a turn so far, in order (the job's log shows the work as it goes).
    static func messages(thread: String, turn: String) -> [String] {
        guard let db = file("thread_history_") else { return [] }
        return query(db, """
            SELECT json_extract(item_json, '$.text') AS text FROM thread_items
            WHERE thread_id = ? AND turn_id = ? AND item_type = 'agentMessage' ORDER BY rollout_ordinal
            """, [thread, turn]).compactMap { $0["text"] as? String }
    }

    /// The journal's last model step is a tool call with no output after it: the turn waits on that call — when it
    /// stands still, for the owner's approval in the app.
    static func awaitsApproval(_ rollout: URL) -> Bool {
        ((lastStep(rollout)?["type"] as? String) ?? "").hasSuffix("_call")
    }

    /// The journal's last model step (a response item's payload), read from its end; nil when the turn ended after it
    /// (stopped, or complete): a call the owner stopped waits for nothing.
    private static func lastStep(_ rollout: URL) -> [String: Any]? {
        guard let handle = try? FileHandle(forReadingFrom: rollout) else { return nil }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: end > 64_000 ? end - 64_000 : 0)
        let tail = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        for o in tail.split(separator: "\n").reversed().lazy.compactMap({ JSON.object(Data($0.utf8)) }) {
            let payload = o["payload"] as? [String: Any]
            if o["type"] as? String == "response_item" { return payload }
            if o["type"] as? String == "event_msg", ["turn_aborted", "task_complete"].contains(payload?["type"] as? String ?? "") { return nil }
        }
        return nil
    }

    /// The standing call asks to run outside the sandbox, which the app puts to the owner (owner 30.11.2026: «Codex's
    /// permission request is told as an open question, and I am sent to its session»): the reason Codex gives for it,
    /// written as a question to the owner in their language, and the command; nil when the last step is no such call.
    static func escalation(_ rollout: URL) -> (reason: String, command: String)? {
        guard let step = lastStep(rollout), (step["type"] as? String ?? "").hasSuffix("_call") else { return nil }
        return escalation(in: step["arguments"] as? String ?? step["input"] as? String ?? "")
    }

    /// The reason and command of an escalated call: a function call's JSON arguments, or the JavaScript of the exec
    /// tool calling tools.exec_command({cmd: …, sandbox_permissions: "require_escalated", justification: "…"}).
    static func escalation(in call: String) -> (reason: String, command: String)? {
        guard call.contains("require_escalated") else { return nil }
        if let o = JSON.object(Data(call.utf8)) {
            let command = (o["cmd"] as? String) ?? (o["command"] as? [String])?.joined(separator: " ") ?? (o["command"] as? String) ?? ""
            return ((o["justification"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), short(command))
        }
        func field(_ name: String) -> String {
            let pattern = "\\b\(name)\\s*:\\s*(?:\"((?:[^\"\\\\]|\\\\.)*)\"|'((?:[^'\\\\]|\\\\.)*)'|`([^`]*)`)"
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: call, range: NSRange(call.startIndex..., in: call)) else { return "" }
            for i in 1...3 { if let r = Range(m.range(at: i), in: call) { return String(call[r]) } }
            return ""
        }
        let reason = field("justification").replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: " ")
        return (reason.trimmingCharacters(in: .whitespacesAndNewlines), short(field("cmd")))
    }

    private static func short(_ command: String) -> String {
        let one = command.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return one.count > 200 ? String(one.prefix(200)) + "…" : one
    }

    struct Thread {
        let id: String; let title: String; let cwd: String
        var model = ""; var updated = Date.distantPast
    }

    /// The current model in the app's thread record, rather than an old turn at the start of its rollout.
    static func thread(_ id: String) -> Thread? {
        guard let db = file("state_"), let r = query(db, """
            SELECT id, COALESCE(NULLIF(name, ''), title) AS title, cwd, COALESCE(model, '') AS model, updated_at
            FROM threads WHERE id = ? AND archived = 0
            """, [id]).first else { return nil }
        return Thread(id: id, title: r["title"] as? String ?? "Codex session", cwd: r["cwd"] as? String ?? "",
                      model: r["model"] as? String ?? "",
                      updated: Date(timeIntervalSince1970: Double(r["updated_at"] as? Int64 ?? 0)))
    }

    /// The Codex app's threads used in the last `days`, not archived, the newest first: the ones a session the owner
    /// names is looked up among (Executors.named; the app's own threads, so codex queue and the wake link take them).
    static func threads(days: Double = 30) -> [Thread] {
        guard let db = file("state_") else { return [] }
        let since = Int64(Date().addingTimeInterval(-days * 86400).timeIntervalSince1970)
        return query(db, """
            SELECT id, COALESCE(NULLIF(name, ''), title) AS title, cwd, COALESCE(model, '') AS model, updated_at FROM threads
            WHERE archived = 0 AND source = 'vscode' AND attached_thread_parent_id IS NULL AND updated_at >= ?
            ORDER BY updated_at DESC
            """, [String(since)]).compactMap { r in
            guard let id = r["id"] as? String else { return nil }
            return Thread(id: id, title: r["title"] as? String ?? "Codex session", cwd: r["cwd"] as? String ?? "",
                          model: r["model"] as? String ?? "",
                          updated: Date(timeIntervalSince1970: Double(r["updated_at"] as? Int64 ?? 0)))
        }
    }

    /// The thread a task for this folder goes on in (owner 29.11.2026: a suitable session, not a new one), the way a
    /// Claude task goes to its folder's executor: the Codex
    /// app's latest thread started by the owner in exactly this folder, not archived, used in the last 14 days, and not
    /// one made with approvals «never» (Clodex's before 29.11.2026: Codex could not ask for what a task needed there).
    static func thread(for folder: String) -> Thread? {
        let path = ExecutorMap.expand(folder)
        guard let db = file("state_") else { return nil }
        let since = Int64(Date().addingTimeInterval(-14 * 86400).timeIntervalSince1970)
        let row = query(db, """
            SELECT id, COALESCE(NULLIF(name, ''), title) AS title, cwd FROM threads
            WHERE archived = 0 AND source = 'vscode' AND thread_source = 'user' AND cwd = ? AND updated_at >= ?
              AND approval_mode != 'never'
            ORDER BY updated_at DESC LIMIT 1
            """, [path, String(since)]).first
        guard let id = row?["id"] as? String else { return nil }
        return Thread(id: id, title: row?["title"] as? String ?? "Codex session", cwd: row?["cwd"] as? String ?? path)
    }

    /// The model a thread Clodex makes runs: config.toml's top-level «model», else Codex's own default (its catalog's,
    /// app-server model/list isDefault). Checked 03.12.2026: thread/start's «model» and thread/settings/update are not
    /// kept for a thread with no turn yet, and a queued item carries no model — the Codex app runs the first turn with
    /// config.toml's. A «model» left there since October (GPT-6.1-Sol) gave the watching session 6.1 while the app's
    /// own chats offered 6.2; the owner had it removed, so Codex's default is taken and follows its new models.
    /// «» when neither is known.
    static func defaultModel() -> String {
        let pinned = configModel()
        if !pinned.isEmpty {
            if let own = catalogDefault(), own != pinned {
                Log.warn("codex", "config.toml pins a model other than Codex's default: Clodex's sessions run it", ["pinned": pinned, "default": own])
            }
            return pinned
        }
        return catalogDefault() ?? ""
    }

    /// Codex's own default model, from an app-server started for the question (about 0.3 s); nil when not read.
    static func catalogDefault() -> String? {
        guard let binary = CodexJobs.binary else { return nil }
        let server = CodexTurn.Server(binary: binary, cwd: NSHomeDirectory())
        defer { server.stop() }
        guard (try? server.start()) != nil,
              (try? server.request("initialize", ["clientInfo": ["name": "Codex Desktop", "title": "Codex", "version": "1"]], timeout: 5)) != nil else { return nil }
        server.notify("initialized")
        return catalogDefault(server)
    }

    /// The catalog's default model, nil when the server does not say.
    private static func catalogDefault(_ server: CodexTurn.Server) -> String? {
        var cursor: Any = NSNull()
        for _ in 0..<5 {
            guard let page = try? server.request("model/list", ["includeHidden": false, "cursor": cursor, "limit": 100], timeout: 5) else { return nil }
            let rows = page["data"] as? [[String: Any]] ?? []
            if let m = rows.first(where: { $0["isDefault"] as? Bool == true })?["model"] as? String, !m.isEmpty { return m }
            guard let next = page["nextCursor"] as? String, !next.isEmpty else { return nil }
            cursor = next
        }
        return nil
    }

    /// config.toml's top-level «model», «» when not set.
    static func configModel() -> String {
        let text = (try? String(contentsOf: Executors.codexHome.appendingPathComponent("config.toml"), encoding: .utf8)) ?? ""
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("[") { break }
            if l.hasPrefix("model"), let eq = l.firstIndex(of: "="), l[..<eq].trimmingCharacters(in: .whitespaces) == "model" {
                return l[l.index(after: eq)...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        return ""
    }

    /// The newest of the Codex app's databases with this prefix (their names carry a schema version: state_5.sqlite).
    static func file(_ prefix: String) -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Executors.codexHome.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".sqlite") }
            .max { (Int($0.dropFirst(prefix.count).dropLast(7)) ?? 0) < (Int($1.dropFirst(prefix.count).dropLast(7)) ?? 0) }
            .map { Executors.codexHome.appendingPathComponent($0).path }
    }

    private static func readable(_ db: OpaquePointer?) -> Bool {
        sqlite3_exec(db, "SELECT 1 FROM sqlite_master LIMIT 1", nil, nil, nil) == SQLITE_OK
    }

    /// Rows of a read-only query, column name to Int64 or String; the app's writes go on beside it (WAL).
    static func query(_ path: String, _ sql: String, _ args: [String]) -> [[String: Any]] {
        var db: OpaquePointer?
        // read-only first; when the app has closed its WAL files a read-only connection cannot make them (SQLite error
        // 14, 29.11.2026), so then an ordinary one — only SELECTs run on it either way
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) != SQLITE_OK || !readable(db) {
            sqlite3_close(db)
            db = nil
            guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); return [] }
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() { sqlite3_bind_text(statement, Int32(i + 1), arg, -1, transient) }
        var rows: [[String: Any]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String: Any] = [:]
            for i in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, i))
                switch sqlite3_column_type(statement, i) {
                case SQLITE_INTEGER: row[name] = sqlite3_column_int64(statement, i)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(statement, i))
                default: break
                }
            }
            rows.append(row)
        }
        return rows
    }
}
