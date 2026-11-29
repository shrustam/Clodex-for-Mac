import Foundation
import SQLite3

/// Who writes where (owner 29.11.2026, the one-writer rule: two sessions editing the same code end in conflicts and
/// merges). Recorded, not enforced yet: RoutingShadow notes when a task went to another session than the folder's holder.
/// A Claude session's file edits come from a PostToolUse hook (HookInstaller): the session, the file's path and the time
/// into area_claims of Clodex's database; nothing else of the edit is read or kept. A Codex job Clodex runs claims its
/// folder while it runs. A session holds the folders of the files it edited from its last edit there until those files
/// are committed (git or hg status clean) and it has been idle IDLE_MIN minutes.
enum AreaClaims {
    static let FLAG = "--edit-hook"
    static let MATCHER = "Edit|Write|MultiEdit|NotebookEdit"
    static let IDLE_MIN = 30.0
    static let KEEP_DAYS = 14.0
    static let TABLE = """
        CREATE TABLE IF NOT EXISTS area_claims (
            session TEXT NOT NULL, agent TEXT NOT NULL, path TEXT NOT NULL, at INTEGER NOT NULL, PRIMARY KEY (session, path));
        CREATE INDEX IF NOT EXISTS area_claims_at ON area_claims(at);
        """

    // MARK: the hook

    /// `Clodex --edit-hook claude`: one row per edit, nothing printed; it never fails the agent's tool.
    static func runHook(agent: String) -> Int32 {
        let input = JSON.object(FileHandle.standardInput.readDataToEndOfFile()) ?? [:]
        guard let claim = claim(input: input, env: ProcessInfo.processInfo.environment, agent: agent) else { return 0 }
        let path = Paths.root.appendingPathComponent("database.db").path
        guard FileManager.default.fileExists(atPath: path) else { return 0 }
        record(claim, db: path)
        return 0
    }

    struct Claim: Equatable { let session: String; let agent: String; let path: String; let at: Int64 }

    /// The edit's session and file from the hook's input: Claude Desktop's chat id (local_…) from the environment, else
    /// Claude Code's session id; only an absolute path inside the home folder.
    static func claim(input: [String: Any], env: [String: String], agent: String, now: Date = Date()) -> Claim? {
        let tool = input["tool_input"] as? [String: Any] ?? [:]
        guard let raw = (tool["file_path"] as? String) ?? (tool["notebook_path"] as? String), raw.hasPrefix("/"),
              !raw.contains("\0"), raw.count < 4096 else { return nil }
        let path = URL(fileURLWithPath: raw).standardizedFileURL.path
        guard path.hasPrefix(NSHomeDirectory() + "/") else { return nil }
        let host = env["CLAUDE_CODE_HOST_SESSION_ID"] ?? ""
        let session = host.isEmpty ? (input["session_id"] as? String ?? "") : host
        guard !session.isEmpty, session.count < 200 else { return nil }
        return Claim(session: session, agent: host.isEmpty ? agent + "-cli" : agent, path: path, at: Int64(now.timeIntervalSince1970 * 1000))
    }

    /// One upsert through its own short connection (the hook runs in every edit: no other table is touched).
    static func record(_ c: Claim, db path: String) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); return }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        sqlite3_exec(db, TABLE, nil, nil, nil)
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO area_claims (session, agent, path, at) VALUES (?, ?, ?, ?) "
                                 + "ON CONFLICT(session, path) DO UPDATE SET at = excluded.at, agent = excluded.agent", -1, &st, nil) == SQLITE_OK
        else { return }
        defer { sqlite3_finalize(st) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(st, 1, c.session, -1, transient)
        sqlite3_bind_text(st, 2, c.agent, -1, transient)
        sqlite3_bind_text(st, 3, c.path, -1, transient)
        sqlite3_bind_int64(st, 4, c.at)
        _ = sqlite3_step(st)
    }

    // MARK: holders

    /// Two folders overlap when one is the other or lies inside it.
    static func overlaps(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") }

    /// A folder too wide to be anyone's area (the home folder, the root).
    static func tooWide(_ path: String) -> Bool { path.isEmpty || path == "/" || path == NSHomeDirectory() || path == "/Users" }

    struct Holder: Equatable {
        let session: String
        let agent: String
        let last: Int64        // ms of its last edit in the area (a running Codex job: now)
        let files: [String]
        let dirty: Bool
        let job: Int?
        var why: String {
            if let job { return "Codex job \(job) runs there" }
            return "\(files.count) file\(files.count == 1 ? "" : "s") edited" + (dirty ? ", uncommitted" : ", idle under \(Int(IDLE_MIN)) min")
        }
    }

    /// Whether a session's claim still holds: edited in the last IDLE_MIN minutes, or its files are not committed.
    static func held(last: Int64, now: Date, dirty: () -> Bool) -> Bool {
        Double(Int64(now.timeIntervalSince1970 * 1000) - last) < IDLE_MIN * 60_000 || dirty()
    }

    /// The sessions holding a folder overlapping any of these, the latest edit first. `jobs`: the Codex jobs that may
    /// hold (those running before the task: the task's own job holds nothing); a job holds only while its turn runs
    /// (29.11.2026: a helper outlived its turn by an hour and held the folder).
    static func holders(of area: [String], jobs: Set<Int>? = nil, now: Date = Date()) -> [Holder] {
        let area = area.filter { !tooWide($0) }
        guard !area.isEmpty else { return [] }
        let since = Int64(now.addingTimeInterval(-KEEP_DAYS * 86400).timeIntervalSince1970 * 1000)
        Database.shared.run("DELETE FROM area_claims WHERE at < ?", [since])
        var bySession: [String: (agent: String, rows: [(String, Int64)])] = [:]
        for r in Database.shared.query("SELECT session, agent, path, at FROM area_claims ORDER BY at DESC") {
            guard let s = r["session"] as? String, let p = r["path"] as? String, let at = r["at"] as? Int64 else { continue }
            let dir = (p as NSString).deletingLastPathComponent
            guard area.contains(where: { overlaps($0, dir) }) else { continue }
            bySession[s, default: (r["agent"] as? String ?? "", [])].rows.append((p, at))
        }
        var out: [Holder] = []
        for (session, v) in bySession {
            let files = Array(v.rows.prefix(200).map(\.0)), last = v.rows.map(\.1).max() ?? 0
            var dirty: Bool?
            let check = { () -> Bool in if dirty == nil { dirty = uncommitted(files) }; return dirty! }
            guard held(last: last, now: now, dirty: check) else { continue }
            out.append(Holder(session: session, agent: v.agent, last: last, files: files, dirty: dirty ?? uncommitted(files), job: nil))
        }
        out += codexJobs().filter { j in (jobs?.contains(j.job) ?? true) && area.contains { overlaps($0, j.folder) } && turnRuns(j.thread) }.map {
            Holder(session: $0.thread, agent: "codex", last: Int64(now.timeIntervalSince1970 * 1000), files: [], dirty: false, job: $0.job)
        }
        return out.sorted { $0.last > $1.last }
    }

    /// The Codex jobs running now (CodexJobs keeps them with their helper's pid): job, folder, thread.
    static func codexJobs() -> [(job: Int, folder: String, thread: String)] {
        let kept = UserDefaults.standard.dictionary(forKey: CodexJobs.KEPT) as? [String: Int] ?? [:]
        return kept.compactMap { key, pid in
            guard let job = Int(key), kill(pid_t(pid), 0) == 0 || errno == EPERM else { return nil }
            let meta = (try? Data(contentsOf: CodexJobs.file(job, "json"))).flatMap(JSON.object) ?? [:]
            guard let folder = meta["folder"] as? String else { return nil }
            let thread = CodexJobs.thread(job) ?? meta["thread"] as? String ?? "codex-job-\(job)"
            return (job, URL(fileURLWithPath: folder).standardizedFileURL.path, thread)
        }
    }

    /// The thread's last turn runs (or none is written yet: the job just began).
    static func turnRuns(_ thread: String) -> Bool {
        guard !thread.hasPrefix("codex-job-"), let db = CodexApp.file("thread_history_") else { return true }
        guard let last = CodexApp.query(db, "SELECT status FROM thread_turns WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 1", [thread]).first
        else { return true }
        return last["status"] as? String == "inProgress"
    }

    /// The paths a session edited, as the hook kept them (KEEP_DAYS).
    static func paths(of session: String) -> [String] {
        Database.shared.query("SELECT path FROM area_claims WHERE session = ? ORDER BY at DESC LIMIT 500", [session]).compactMap { $0["path"] as? String }
    }

    // MARK: committed or not

    /// Any of the files has changes its repository has not committed (git, or hg); a file in no repository counts as
    /// committed. git takes no optional locks (another session's git work is never in the way) and runs no fsmonitor.
    static func uncommitted(_ files: [String], within top: String = NSHomeDirectory()) -> Bool {
        var byRoot: [String: (kind: String, files: [String])] = [:]
        for f in files {
            guard let (root, kind) = repository(of: (f as NSString).deletingLastPathComponent, within: top) else { continue }
            byRoot[root, default: (kind, [])].files.append(f)
        }
        for (root, v) in byRoot {
            let out: String?
            if v.kind == "git" {
                out = run("/usr/bin/git", ["-C", root, "-c", "core.fsmonitor=false", "status", "--porcelain", "--untracked-files=all", "--"] + v.files, env: ["GIT_OPTIONAL_LOCKS": "0"])
            } else {
                guard let hg = ["/opt/homebrew/bin/hg", "/usr/local/bin/hg"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { continue }
                out = run(hg, ["-R", root, "status", "--"] + v.files, env: ["HGPLAIN": "1"])
            }
            if let out, !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        }
        return false
    }

    /// The nearest folder up from this one with .git or .hg (not above the home folder).
    static func repository(of dir: String, within top: String = NSHomeDirectory()) -> (String, String)? {
        var at = dir
        while at.hasPrefix(top + "/") {
            if FileManager.default.fileExists(atPath: at + "/.git") { return (at, "git") }
            if FileManager.default.fileExists(atPath: at + "/.hg") { return (at, "hg") }
            at = (at as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// A program's output, its arguments passed as they are (no shell); nil when it failed to start or ended in error.
    static func run(_ exe: String, _ args: [String], env: [String: String]) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
