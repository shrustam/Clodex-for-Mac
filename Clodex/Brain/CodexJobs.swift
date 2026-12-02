import Foundation

/// Codex jobs: the brain's ask_codex (the folder's thread, a new one only when there is none) and the tasks to a Codex
/// executor's thread (Executors.send). Each is a turn the Codex app runs, watched by a detached helper (CodexTurn: the
/// Clodex binary in its own session), so the owner sees the thread in the Codex app and can go on writing in it
/// (owner 29.11.2026), and the job outlives a restart of Clodex. Sandbox workspace-write in the folder, approvals never asked. Its files in Application Support/
/// Clodex/codex/: job-N.log (the helper's lines), job-N.last.md (Codex's last message), job-N.thread (the thread id),
/// job-N.status (how the turn ended), job-N.json (what the job is); when the helper ends, done(job, ok, last message)
/// runs — or, for a job this run did not start (a previous run's, one an agent started with `Clodex --send-to`), the
/// handler adopt() was given.
final class CodexJobs {
    static let shared = CodexJobs()
    static let CANDIDATES = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                             "/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                             "~/.local/bin/codex"]
    /// Job numbers go on across restarts and processes: a new job never takes an earlier one's log.
    static let NEXT = "codex_next_job"
    /// The jobs running, job → the helper's pid, kept across restarts (29.11.2026: a rebuild's restart killed a job
    /// three minutes before its end): Codex goes on when Clodex quits, and the next launch watches it to its end.
    static let KEPT = "codex_jobs"
    private static var kept: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: KEPT) as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: KEPT) }
    }
    /// Quiet jobs of this run whose own done handler is still called at their end (not the model's report).
    nonisolated(unsafe) static var quietDone = Set<Int>()
    /// Jobs whose end is not told (the watching's events, owner 29.11.2026: no «job ended» for each of them), kept
    /// across restarts so an adopted one stays quiet too.
    static let QUIET = "codex_quiet_jobs"
    static var quiet: Set<Int> {
        get { Set(UserDefaults.standard.array(forKey: QUIET) as? [Int] ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: QUIET) }
    }
    /// The job is still running (its helper not yet seen ended).
    static func running(_ job: Int) -> Bool { kept[String(job)] != nil }
    /// A job started in another process (a CLI run): the running app watches it to its end.
    static let STARTED = Notification.Name("com.robrogurus.clodex.codex-job")

    private struct Watched { let pid: pid_t; let child: Bool; let done: (Int, Bool, String) -> Void }
    /// Main thread only.
    private var watched: [Int: Watched] = [:]
    private var watch: Timer?
    private var observer: NSObjectProtocol?
    /// What a job's end does when its starter gave nothing (or is gone): set by adopt() at launch.
    private var report: ((Int, Bool, String) -> Void)?

    /// What every Codex step says when the codex command is not on this Mac.
    static let MISSING = "Codex is not installed: install the Codex app (it brings the codex command), then ask again."

    static var binary: String? {
        CANDIDATES.map { ($0 as NSString).expandingTildeInPath }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var dir: URL { Paths.folder("codex") }
    static func file(_ job: Int, _ ext: String) -> URL { dir.appendingPathComponent("job-\(job).\(ext)") }

    /// A new job: a new visible thread in a project folder, named after the task, with the task as its first turn.
    @discardableResult
    /// quiet: as follow's (a watching thread's first turn).
    /// own: the folder is one of Clodex's own working folders (ownFolder), for a session of Clodex's own (the Codex
    /// dispatcher, the watching); never set from an agent's or the model's choice.
    func start(task: String, folder: String, name: String? = nil, quiet: Bool = false, own: Bool = false,
               done: ((Int, Bool, String) -> Void)? = nil) -> Int {
        // Clodex's own sessions (own) also write in Clodex's inbox (Clodex --message, --ask) without asking
        let job = Self.take()
        if quiet { Self.quiet.insert(job) }
        let done = done ?? { [weak self] in self?.report?($0, $1, $2) }
        guard let path = own ? Self.ownPath(folder) : Self.project(folder) else {
            done(job, false, "Not started: \(folder) is not a project folder inside the home folder (not the home itself, not Library).")
            return job
        }
        if let error = launch(job, task: task, cwd: path, thread: nil, name: name ?? Self.name(task), title: nil,
                              writable: own ? Self.ownWritable : [], done: done) {
            Self.quiet.remove(job)
            done(job, false, error)
        }
        return job
    }

    /// What a new session of Clodex's own may write in besides its folder: Clodex's inbox, where its reports go.
    static var ownWritable: [String] { [Inbox.dir.path] }

    /// Clodex's own working folders, for Codex sessions of Clodex's own (owner 01.12.2026: «don't use my folders, Clodex
    /// works on my Mac as for everyone»): a new session's folder must be one Codex may write in, and the home folder is
    /// not (the whole home would be writable), nor ~/Projects on a Mac without it. Inside Application Support/Clodex,
    /// nothing of the user's around them.
    static let OWN = ["Dispatcher", "Watch"]
    static func ownFolder(_ name: String) -> String {
        let url = Paths.root.appendingPathComponent(name, isDirectory: true)
        // told: a session started in a folder that is not there fails, and the journal should say why
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch {
            Log.warn("codex", "own folder not made", ["folder": name, "error": "\(error)"])
        }
        return url.path
    }
    /// The folder when it is one of OWN, else nil.
    static func ownPath(_ folder: String) -> String? {
        let path = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
        let allowed = OWN.map { Paths.root.appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path }
        var isDir: ObjCBool = false
        guard allowed.contains(path), FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return path
    }

    /// The folder as a project's folder Codex may write in, or nil: inside the home folder, not the home itself, not
    /// Library (the security audit, 28.11.2026), and there.
    static func project(_ folder: String) -> String? {
        let path = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path
        var isDir: ObjCBool = false
        guard path.hasPrefix(home + "/"), !path.hasPrefix(home + "/Library"),
              FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return path
    }

    /// A task to an existing thread (an executor's, a session that asked a question): a new turn of it, shown in the
    /// Codex app as the thread's next turn; it waits while another turn of that thread runs. Throws when it cannot start.
    /// quiet: its end is not told and it is not the owner's latest task (the watching's events).
    @discardableResult
    func follow(task: String, thread: String, folder: String, title: String, quiet: Bool = false, done: ((Int, Bool, String) -> Void)? = nil) throws -> Int {
        let job = Self.take()
        if quiet { Self.quiet.insert(job) }
        if quiet && done != nil { Self.quietDone.insert(job) }
        let done = done ?? { [weak self] in self?.report?($0, $1, $2) }
        let cwd = folder.isEmpty || !FileManager.default.fileExists(atPath: folder) ? NSHomeDirectory() : folder
        if let error = launch(job, task: task, cwd: cwd, thread: thread, name: nil, title: title, done: done) {
            Self.quiet.remove(job)
            throw Executors.Failure(description: error)
        }
        return job
    }

    /// The job's helper started and watched; an error to tell when it did not start.
    private func launch(_ job: Int, task: String, cwd: String, thread: String?, name: String?, title: String?,
                        writable: [String] = [], done: @escaping (Int, Bool, String) -> Void) -> String? {
        guard Self.binary != nil else { return Self.MISSING }
        let prefix = Self.dir.appendingPathComponent("job-\(job)")
        for ext in ["last.md", "thread", "status", "withdrawn"] { try? FileManager.default.removeItem(at: Self.file(job, ext)) }
        var about: [String: Any] = ["folder": cwd]
        if let thread { about["thread"] = thread }
        if let name { about["name"] = name }
        if let title { about["title"] = title }
        // the job's end message names its session from it (about): its loss is told
        do { try JSON.data(about).write(to: Self.file(job, "json")) } catch {
            Log.warn("codex", "job's description not written", ["job": job, "error": "\(error)"])
        }
        let pid: pid_t
        do { pid = try Self.spawn(prefix: prefix.path, task: task, cwd: cwd, thread: thread, name: name, writable: writable) } catch {
            Log.warn("codex", "job did not start", ["job": job, "error": "\(error)"])
            return "Codex did not start: \(error)"
        }
        Self.kept[String(job)] = Int(pid)
        let latest = !Self.quiet.contains(job)
        Log.info("codex", thread == nil ? "job started" : "follow-up started",
                 ["job": job, "folder": cwd, "task_chars": task.count, "log": prefix.path + ".log", "thread": thread ?? ""])
        // the owner's latest task, then watched as this run's child, then told: the running app (when this is a CLI run)
        // watches it too. On the main thread: the brain starts a job from a detached task
        onMain {
            if latest { Notices.shared.handed(session: thread ?? "", job: job) }
            self.watch(job, Watched(pid: pid, child: true, done: done))
            DistributedNotificationCenter.default().postNotificationName(Self.STARTED, object: nil,
                                                                         userInfo: ["job": String(job), "pid": String(pid)], deliverImmediately: true)
        }
        return nil
    }

    /// The helper (CodexTurn) in its own session, its stdin the task, its stdout and stderr <prefix>.log; no other
    /// file of this process goes with it.
    static func spawn(prefix: String, task: String, cwd: String, thread: String?, name: String?, writable: [String] = []) throws -> pid_t {
        guard let exe = Bundle.main.executablePath else { throw Executors.Failure(description: "no executable path") }
        var args = [exe, CodexTurn.FLAG, prefix, "--cwd", cwd]
        if let thread { args += ["--thread", thread] }
        if let name, !name.isEmpty { args += ["--name", name] }
        if thread == nil { for w in writable { args += ["--writable", w] } }
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { throw Executors.Failure(description: "no pipe: \(String(cString: strerror(errno)))") }
        let log = open(prefix + ".log", O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard log >= 0 else {
            close(fds[0]); close(fds[1])
            throw Executors.Failure(description: "cannot open \(prefix).log: \(String(cString: strerror(errno)))")
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_adddup2(&actions, fds[0], 0)
        posix_spawn_file_actions_adddup2(&actions, log, 1)
        posix_spawn_file_actions_adddup2(&actions, log, 2)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var env = ProcessInfo.processInfo.environment
        env["NO_COLOR"] = "1"
        let argv = args.map { strdup($0) } + [nil], envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attr)
        }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, exe, &actions, &attr, argv, envp)
        close(fds[0])
        close(log)
        guard rc == 0 else { close(fds[1]); throw Executors.Failure(description: String(cString: strerror(rc))) }
        _ = fcntl(fds[1], F_SETNOSIGPIPE, 1)
        let data = Array(task.utf8)
        var sent = 0
        while sent < data.count {
            let n = data[sent...].withUnsafeBytes { write(fds[1], $0.baseAddress, $0.count) }
            if n <= 0 { break }
            sent += n
        }
        close(fds[1])
        return pid
    }

    /// The thread's queued quiet messages beginning with head go back (the watching stopped): deleted from the Codex
    /// app's queue, and each quiet job of that thread still running is marked withdrawn, so its helper ends unless
    /// the app took its turn already (it ends then as usual).
    static func withdraw(thread: String, head: String) {
        let gone = CodexApp.unqueue(thread: thread, head: head)
        guard gone > 0 else { return }
        var marked = 0
        for key in kept.keys {
            guard let job = Int(key), quiet.contains(job) else { continue }
            let meta = (try? Data(contentsOf: file(job, "json"))).flatMap(JSON.object) ?? [:]
            guard meta["thread"] as? String == thread else { continue }
            FileManager.default.createFile(atPath: file(job, "withdrawn").path, contents: nil)
            marked += 1
        }
        Log.info("codex", "queued watch lines taken back", ["thread": thread, "messages": gone, "jobs": marked])
    }

    /// The next job number: the kept counter, past any job whose log is there.
    private static func take() -> Int {
        var n = max(1, UserDefaults.standard.integer(forKey: NEXT))
        while FileManager.default.fileExists(atPath: file(n, "log").path) { n += 1 }
        UserDefaults.standard.set(n + 1, forKey: NEXT)
        FileManager.default.createFile(atPath: file(n, "log").path, contents: nil)
        return n
    }

    /// A thread's name from its task: the first line, at most 60 characters, cut at a word.
    static func name(_ task: String) -> String {
        let line = task.split(whereSeparator: \.isNewline).first.map(String.init)?
            .split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        guard line.count > 60 else { return line }
        let cut = String(line.prefix(60))
        return (cut.range(of: " ", options: .backwards).map { String(cut[..<$0.lowerBound]) } ?? cut) + "…"
    }

    /// The thread a job runs as: the id its helper wrote once the turn started (an older job: its log's «session id:»).
    static func thread(_ job: Int) -> String? {
        if let id = try? String(contentsOf: file(job, "thread"), encoding: .utf8), !id.isEmpty {
            return id.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let text = Executors.tail(file(job, "log"), bytes: 20_000)
        guard let r = text.range(of: #"session id: [0-9a-f-]{36}"#, options: .regularExpression) else { return nil }
        return String(text[r].dropFirst(12))
    }

    /// What a job was, for its end's message: « (thread «name», <id>)» or « (a task to «title», thread <id>)».
    static func about(_ job: Int) -> String {
        let meta = (try? Data(contentsOf: file(job, "json"))).flatMap(JSON.object) ?? [:]
        let id = thread(job) ?? meta["thread"] as? String ?? ""
        if let title = meta["title"] as? String { return " (a task to «\(title)», Codex session \(id))" }
        if let name = meta["name"] as? String { return " (Codex session «\(name)»" + (id.isEmpty ? ")" : ", \(id))") }
        return ""
    }

    /// A Codex thread's rollout shows a turn started and not ended, written to in the last 30 minutes (an older one is
    /// a turn left open by a crash). Only the file's last 2 MB are read.
    static func busy(_ rollout: URL) -> Bool {
        let changed = (try? rollout.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        guard Date().timeIntervalSince(changed) < 1800 else { return false }
        var open = false
        for line in Executors.tail(rollout, bytes: 2_000_000).split(separator: "\n") where line.contains("\"event_msg\"") {
            guard let row = JSON.object(Data(line.utf8)), let type = (row["payload"] as? [String: Any])?["type"] as? String else { continue }
            if type == "task_started" { open = true } else if type == "task_complete" || type == "turn_aborted" { open = false }
        }
        return open
    }

    static func busy(thread: String) -> Bool { Executors.rollouts([thread])[thread].map(busy) ?? false }

    // MARK: watching

    private func onMain(_ f: @escaping () -> Void) { Thread.isMainThread ? f() : DispatchQueue.main.async(execute: f) }

    private func watch(_ job: Int, _ w: Watched) {
        guard watched[job] == nil else { return }
        watched[job] = w
        guard watch == nil else { return }
        watch = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.look() }
    }

    /// The watched helpers that ended: a child of this run is reaped (waitpid), another one is gone (kill 0).
    private func look() {
        for (job, w) in watched {
            var status: Int32 = 0
            let reaped = w.child ? waitpid(w.pid, &status, WNOHANG) : 0
            let ended = w.child ? reaped == w.pid || (reaped < 0 && kill(w.pid, 0) != 0) : !(kill(w.pid, 0) == 0 || errno == EPERM)
            guard ended else { continue }
            watched[job] = nil
            Self.kept[String(job)] = nil
            let (ok, text) = Self.outcome(job)
            let quiet = Self.quiet.remove(job) != nil
            // Watch reads this log too: a watching turn's good end is logged in words its NOTABLE does not take, so it
            // starts no other watching turn; a failed one is a job's end like any
            let withdrawn = FileManager.default.fileExists(atPath: Self.file(job, "withdrawn").path) && !ok
            Log.info("codex", quiet && withdrawn ? "watch turn withdrawn" : quiet && ok ? "watch turn ended" : w.child ? "job ended" : "job ended (adopted)",
                     ["job": job, "ok": ok, "last_chars": text.count])
            // not told; failures remain visible in the log. A quiet job with its own handler (the Codex dispatcher's
            // answer, owner 01.12.2026) still gets it
            if quiet && Self.quietDone.remove(job) == nil { continue }
            w.done(job, ok, text)
        }
        if watched.isEmpty { watch?.invalidate(); watch = nil }
    }

    /// How a job ended, from the helper's files: completed or not, and the last message (with the error, if any).
    static func outcome(_ job: Int) -> (Bool, String) {
        let last = (try? String(contentsOf: file(job, "last.md"), encoding: .utf8)) ?? ""
        let status = (try? Data(contentsOf: file(job, "status"))).flatMap(JSON.object) ?? [:]
        let state = status["status"] as? String ?? "", error = status["error"] as? String ?? ""
        var text = String(last.suffix(4000))
        // a job of an earlier Clodex (`codex exec`, no status file): its last message is its success, as before
        if state.isEmpty && !text.isEmpty { return (true, text) }
        if state != "completed" {
            let why = state.isEmpty ? "the job ended without a recorded end" : "the turn \(state)" + (error.isEmpty ? "" : ": \(error)")
            text = why + (text.isEmpty ? "" : "\n\n" + text)
        }
        if text.isEmpty { text = "(no last message; see \(file(job, "log").path))" }
        return (state == "completed", text)
    }

    /// At quit the jobs run on (they are told at the next launch); nothing is stopped.
    func stopAll() { if !watched.isEmpty { Log.info("codex", "jobs left running at quit", ["count": watched.count]) } }

    /// At launch: the jobs a previous run left, and later the ones other processes start (an agent's `--send-to`), are
    /// watched until they end, then done(job, ok, last message); done is also what a job without its own handler does.
    func adopt(done: @escaping (Int, Bool, String) -> Void) {
        report = done
        observer = DistributedNotificationCenter.default().addObserver(forName: Self.STARTED, object: nil, queue: .main) { [weak self] note in
            guard let self, let job = Int(note.userInfo?["job"] as? String ?? ""), let pid = Int32(note.userInfo?["pid"] as? String ?? ""),
                  self.watched[job] == nil else { return }
            Log.info("codex", "job started elsewhere", ["job": job])
            Self.kept[String(job)] = Int(pid)
            self.watch(job, Watched(pid: pid, child: false, done: done))
        }
        guard !Self.kept.isEmpty else { return }
        Log.info("codex", "jobs from before the restart", ["count": Self.kept.count])
        for (key, pid) in Self.kept {
            guard let job = Int(key) else { Self.kept[key] = nil; continue }
            watch(job, Watched(pid: pid_t(pid), child: false, done: done))
        }
    }
}

/// Messages to Clodex from other sessions and tools on this Mac (owner 27.11.2026: other sessions must be able to send
/// Clodex a message): `Clodex --message "<from>" "<text>"` and `Clodex --ask …` write a file into Application
/// Support/Clodex/inbox; the running app sees the folder change and takes the inbox's files at once, a stopped one
/// when it starts (30.11.2026: a question asked while Clodex was not running was lost, the CLI still said «asked»).
/// The folder itself is watched, not a distributed notification (03.12.2026: a Codex session's sandbox drops the
/// notification: the watching session's findings waited in the inbox for minutes, one until Clodex's next start).
/// The brain passes a message on to the owner or acts on it; a question is kept and told as a notice.
final class Inbox {
    static let shared = Inbox()
    private var look: DispatchSourceFileSystemObject?
    private var received: ((String, String, String) -> Void)?
    static var dir: URL { Paths.folder("inbox") }

    func start(_ received: @escaping (String, String, String) -> Void) {
        guard look == nil else { return }
        self.received = received
        // a file added or renamed in the folder (the sender's own rename, and drain's) writes the folder
        let fd = open(Self.dir.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            source.setEventHandler { [weak self] in self?.drain() }
            source.setCancelHandler { close(fd) }
            source.resume()
            look = source
        } else {
            Log.warn("inbox", "the folder is not watched", ["errno": errno])
        }
        drain()   // what came while Clodex was not running
    }

    /// The inbox's files, oldest first, each taken once (renamed before it is read: a second look skips it).
    func drain() {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: Self.dir.path)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted()
        for name in names {
            let file = Self.dir.appendingPathComponent(name), taken = Self.dir.appendingPathComponent(".taken-" + name)
            guard (try? fm.moveItem(at: file, to: taken)) != nil else { continue }
            defer { try? fm.removeItem(at: taken) }   // the app's own spool file, read
            guard let data = try? Data(contentsOf: taken),
                  let item = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                Log.warn("inbox", "unreadable file", ["name": name]); continue
            }
            let text = item["text"] as? String ?? "", session = item["session"] as? String ?? ""
            guard !text.isEmpty else { continue }
            switch item["kind"] as? String {
            case "question":
                guard !session.isEmpty else { continue }
                let options = item["options"] as? [String] ?? []
                let priority = min(2, max(0, item["priority"] as? Int ?? 1))
                Questions.received(session: session, text: text, options: options, priority: priority,
                                   context: item["approval"] as? Bool == true ? Questions.APPROVAL : "")
            case "approval settled":
                Questions.approvalSettled(session: session)
            case "fix":
                let key = item["key"] as? String ?? "", details = item["details"] as? String ?? ""
                Task { @MainActor in Watch.fix(key: key, problem: text, details: details) }
            case "register":
                let key = item["key"] as? String ?? ""
                if item["role"] as? String == "watch" { Task { @MainActor in Watch.register(key: key, session: session) } }
                else { Task { @MainActor in Dispatcher.register(key: key, session: session) } }
            case "forwarded":
                let ref = item["ref"] as? String ?? "", nonce = item["nonce"] as? String ?? ""
                Task { @MainActor in Forward.answered(ref: ref, nonce: nonce, result: text) }
            case "route":
                let id = item["id"] as? String ?? "", nonce = item["nonce"] as? String ?? "", target = item["target"] as? String ?? ""
                let why = text == "-" ? "" : text
                Task { @MainActor in await Dispatcher.routed(id: id, nonce: nonce, target: target, why: why) }
            default:
                let from = item["from"] as? String ?? "?"
                Log.info("inbox", "message", ["from": from, "chars": text.count, "session": !session.isEmpty])
                received?(from, text, session)
            }
        }
    }

    /// The sender's side (the CLI): the item written into the inbox, where the running app sees it; false — not written.
    private static func put(_ item: [String: Any]) -> Bool {
        let data = JSON.data(item, options: [])
        guard !data.isEmpty else {
            try? FileHandle.standardError.write(contentsOf: Data("Clodex's inbox could not be written: the item is not JSON\n".utf8))
            return false
        }
        do {
            let name = String(format: "%013lld-", Int64(Date().timeIntervalSince1970 * 1000)) + UUID().uuidString + ".json"
            let part = dir.appendingPathComponent("." + name)
            try data.write(to: part)
            try FileManager.default.moveItem(at: part, to: dir.appendingPathComponent(name))
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("Clodex's inbox could not be written: \(error)\n".utf8))
            return false
        }
        return true
    }

    @discardableResult
    static func send(from: String, text: String, session: String = "") -> Bool {
        put(["kind": "message", "from": from, "text": text, "session": session])
    }

    /// approval: an approval waiting in the Codex app (CodexTurn), answered there, not by a message to the session.
    @discardableResult
    static func ask(session: String, text: String, options: [String], priority: Int = 1, approval: Bool = false) -> Bool {
        put(["kind": "question", "session": session, "text": text, "options": options, "priority": priority, "approval": approval])
    }

    /// The watching session's fix of a fault it found (`Clodex --fix <key> …`): checked against the watching's key.
    @discardableResult
    static func fix(key: String, problem: String, details: String) -> Bool {
        put(["kind": "fix", "key": key, "text": problem, "details": details])
    }

    /// A new dispatcher or watching chat registering itself (`Clodex --dispatcher-register|--watch-register <key>`): its
    /// id from its environment; role: "dispatcher" or "watch".
    @discardableResult
    static func register(key: String, session: String, role: String) -> Bool {
        put(["kind": "register", "key": key, "session": session, "role": role, "text": "-"])
    }

    /// The dispatcher's answer (`Clodex --route`): checked by the running app against the request it keeps pending.
    @discardableResult
    static func route(id: String, nonce: String, target: String, why: String) -> Bool {
        put(["kind": "route", "id": id, "nonce": nonce, "target": target, "text": why.isEmpty ? "-" : why])
    }

    /// The dispatcher's answer to a forward (`Clodex --forwarded`): checked by the running app against the item's key.
    @discardableResult
    static func forwarded(ref: String, nonce: String, result: String) -> Bool {
        put(["kind": "forwarded", "ref": ref, "nonce": nonce, "text": result.isEmpty ? "-" : result])
    }

    /// The Codex turn went on after its approval question: the question is settled.
    @discardableResult
    static func approvalSettled(session: String) -> Bool {
        put(["kind": "approval settled", "session": session, "text": "-"])
    }
}
