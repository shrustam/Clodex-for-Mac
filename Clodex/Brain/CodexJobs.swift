import Foundation

/// Codex jobs (the brain's ask_codex): `codex exec` on a task in a project folder, its own process, its sandbox
/// workspace-write (it edits the folder, no network). The whole output goes to Application Support/Clodex/codex/
/// job-N.log, Codex's last message to job-N.last.md; when the process ends, done(job, ok, last message) runs.
final class CodexJobs {
    static let CANDIDATES = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                             "/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                             "~/.local/bin/codex"]
    private var next = 1
    private var running: [Int: Process] = [:]

    static var binary: String? {
        CANDIDATES.map { ($0 as NSString).expandingTildeInPath }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var dir: URL { Paths.folder("codex") }

    @discardableResult
    func start(task: String, folder: String, done: @escaping (Int, Bool, String) -> Void) -> Int {
        let job = next
        next += 1
        let path = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
        // a project's folder, not the whole home or the disk (the security audit, 28.11.2026): Codex may write there
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path
        var isDir: ObjCBool = false
        guard path.hasPrefix(home + "/"), !path.hasPrefix(home + "/Library"),
              FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            done(job, false, "Not started: \(folder) is not a project folder inside the home folder (not the home itself, not Library).")
            return job
        }
        guard let binary = Self.binary else {
            done(job, false, "Codex is not installed: no codex command found.")
            return job
        }
        let log = Self.dir.appendingPathComponent("job-\(job).log"), last = Self.dir.appendingPathComponent("job-\(job).last.md")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        try? FileManager.default.removeItem(at: last)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["exec", "--skip-git-repo-check", "-C", path, "-s", "workspace-write", "-o", last.path, "-"]
        p.currentDirectoryURL = URL(fileURLWithPath: path)
        let input = Pipe()
        p.standardInput = input
        if let handle = try? FileHandle(forWritingTo: log) { p.standardOutput = handle; p.standardError = handle }
        let started = Date()
        p.terminationHandler = { [weak self] proc in
            let text = (try? String(contentsOf: last, encoding: .utf8)) ?? ""
            let ok = proc.terminationStatus == 0
            Log.info("codex", "job ended", ["job": job, "status": proc.terminationStatus, "min": Int(Date().timeIntervalSince(started) / 60),
                                            "last_chars": text.count])
            DispatchQueue.main.async {
                self?.running[job] = nil
                done(job, ok, text.isEmpty ? "(no last message; see \(log.path))" : String(text.suffix(4000)))
            }
        }
        do {
            try p.run()
            input.fileHandleForWriting.write(Data(task.utf8))
            try? input.fileHandleForWriting.close()
            running[job] = p
            Log.info("codex", "job started", ["job": job, "folder": path, "task_chars": task.count, "log": log.path])
        } catch {
            Log.warn("codex", "job did not start", ["job": job, "error": "\(error)"])
            done(job, false, "Codex did not start: \(error)")
        }
        return job
    }

    /// The thread a job runs as: its log's «session id:» line, once Codex has written it.
    static func thread(_ job: Int) -> String? {
        let text = Executors.tail(dir.appendingPathComponent("job-\(job).log"), bytes: 20_000)
        guard let r = text.range(of: #"session id: [0-9a-f-]{36}"#, options: .regularExpression) else { return nil }
        return String(text[r].dropFirst(12))
    }

    func stopAll() { running.values.forEach { $0.terminate() } }
}

/// Messages to Clodex from other sessions and tools on this Mac (owner 27.11.2026: other sessions must be able to send
/// Clodex a message): `Clodex.app/Contents/MacOS/Clodex --message "<from>" "<text>"` posts a distributed notification
/// the running app receives; the brain passes the message on to the owner or acts on it.
final class Inbox {
    static let shared = Inbox()
    static let NAME = Notification.Name("com.robrogurus.clodex.message")
    private var observer: NSObjectProtocol?

    static let QUESTION = Notification.Name("com.robrogurus.clodex.question")
    private var questions: NSObjectProtocol?

    func start(_ received: @escaping (String, String, String) -> Void) {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: Self.NAME, object: nil, queue: .main) { note in
            let from = note.userInfo?["from"] as? String ?? "?"
            let text = note.userInfo?["text"] as? String ?? ""
            let session = note.userInfo?["session"] as? String ?? ""
            guard !text.isEmpty else { return }
            Log.info("inbox", "message", ["from": from, "chars": text.count, "session": !session.isEmpty])
            received(from, text, session)
        }
        // an agent's question (Clodex --ask): kept with its session, and told as a notice
        questions = DistributedNotificationCenter.default().addObserver(forName: Self.QUESTION, object: nil, queue: .main) { note in
            let session = note.userInfo?["session"] as? String ?? "", text = note.userInfo?["text"] as? String ?? ""
            let options = (note.userInfo?["options"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] } ?? []
            guard !session.isEmpty, !text.isEmpty else { return }
            let priority = min(2, max(0, Int(note.userInfo?["priority"] as? String ?? "") ?? 1))
            Questions.received(session: session, text: text, options: options, priority: priority)
        }
    }

    /// The sender's side (the CLI).
    static func send(from: String, text: String, session: String = "") {
        DistributedNotificationCenter.default().postNotificationName(NAME, object: nil, userInfo: ["from": from, "text": text, "session": session],
                                                                     deliverImmediately: true)
    }

    static func ask(session: String, text: String, options: [String], priority: Int = 1) {
        let json = (try? JSONSerialization.data(withJSONObject: options)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        DistributedNotificationCenter.default().postNotificationName(QUESTION, object: nil,
                                                                     userInfo: ["session": session, "text": text, "options": json, "priority": String(priority)],
                                                                     deliverImmediately: true)
    }
}
