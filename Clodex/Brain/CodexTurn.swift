import Foundation

/// One Codex turn the owner can follow in the Codex app (owner 29.11.2026: «I want to see these sessions in my Codex
/// app», then: «use the existing sessions; I cannot write in the ones Clodex makes»). The turn is queued in the thread
/// and the Codex app runs it (CodexApp): the thread stays the app's, listed and open to the owner's next message. A new
/// thread is made empty first through `codex app-server` with the client «Codex Desktop» and the thread source «user»
/// (as the app makes its own; a `codex exec` thread stays out of its list). Only when the queue refuses (a Codex
/// without `codex queue`) the turn runs through this helper's own app-server, which must live until the turn ends.
/// This helper is the Clodex binary run detached (CodexJobs.spawn, its own session), so a job outlives a restart of
/// Clodex.
///
///   Clodex --codex-turn <prefix> --cwd <folder> [--thread <id>] [--name <thread name>]   the task on stdin
///
/// Without --thread: a new thread in the folder, named, with the task as its first turn. With --thread: the task as a
/// new turn of that thread (it waits while another turn of that thread runs). A queued turn runs with the thread's own
/// settings in the app; a new thread gets the app's defaults. Only the fallback turn here runs sandboxed in the folder
/// with approvals never asked: nobody is there to answer them. It writes <prefix>.thread (the thread id),
/// <prefix>.last.md (the turn's last agent message) and <prefix>.status (JSON: status, error, thread); its stdout (the
/// job's log) gets a line per step and message. Exit 0: the turn completed.
enum CodexTurn {
    static let FLAG = "--codex-turn"
    /// A thread busy with another turn: waited for this long, then the task fails.
    static let QUEUE_LIMIT: TimeInterval = 2 * 3600
    static let TURN_LIMIT: TimeInterval = 24 * 3600
    /// A turn whose journal has not grown this long, standing on a command call, likely waits for an approval (or runs
    /// a long command: the notice says «likely»).
    static let APPROVAL_S: TimeInterval = 120
    /// A call asking to run outside the sandbox, standing still this long: the app's reviewer or a saved rule did not let it by.
    static let ESCALATION_S: TimeInterval = 20

    struct Failure: Error, CustomStringConvertible { let description: String }

    static func run(prefix: String, cwd: String, thread given: String?, name: String?) -> Int32 {
        let task = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        var thread = given ?? "", last = ""
        func finish(_ status: String, _ error: String) -> Int32 {
            try? last.write(toFile: prefix + ".last.md", atomically: true, encoding: .utf8)
            let row: [String: Any] = ["status": status, "error": error, "thread": thread]
            try? JSON.data(row).write(to: URL(fileURLWithPath: prefix + ".status"))
            say("turn \(status)" + (error.isEmpty ? "" : ": \(error)"))
            return status == "completed" ? 0 : 1
        }
        guard !task.isEmpty else { return finish("failed", "no task") }
        guard let binary = CodexJobs.binary else { return finish("failed", "Codex is not installed: no codex command found.") }
        let server = Server(binary: binary, cwd: FileManager.default.fileExists(atPath: cwd) ? cwd : NSHomeDirectory())
        defer { server.stop() }
        do {
            let policy: [String: Any] = ["sandbox": "workspace-write", "approvalPolicy": "never"]
            func connect() throws {
                guard !server.process.isRunning else { return }
                try server.start()
                _ = try server.request("initialize", ["clientInfo": ["name": "Codex Desktop", "title": "Codex", "version": "1"]])
                server.notify("initialized")
            }
            if thread.isEmpty {
                // a new thread, made empty: its first turn goes through the Codex app like any other
                try connect()
                // the app's own defaults, as a thread the owner starts there: approvals «on request», answered by the app
                // (29.11.2026: a thread made with approvals «never» kept it for the app's turns too, and Codex could not
                // run ps to check for parallel sessions before publishing)
                let started = try server.request("thread/start", ["cwd": cwd, "threadSource": "user"])
                thread = (started["thread"] as? [String: Any])?["id"] as? String ?? ""
                guard !thread.isEmpty else { throw Failure(description: "thread/start gave no thread id") }
                if let name, !name.isEmpty { _ = try server.request("thread/name/set", ["threadId": thread, "name": name]) }
                server.stop()
            }
            try? thread.write(toFile: prefix + ".thread", atomically: true, encoding: .utf8)
            // the Codex app runs the turn (CodexApp): the thread stays the app's and open to the owner
            do {
                // the job's number from its files' prefix (…/job-8): the approval notice names it
                let job = Int((prefix as NSString).lastPathComponent.replacingOccurrences(of: "job-", with: ""))
                let end = try viaApp(thread: thread, task: task, job: job) { last = $0 }
                return finish(end.status, end.error)
            } catch {
                say("the Codex app's queue refused it (\(error)): the turn runs here")
            }
            if let file = Executors.rollouts([thread])[thread], CodexJobs.busy(file) {
                say("thread \(thread) is busy with another turn: waiting")
                let end = Date().addingTimeInterval(QUEUE_LIMIT)
                while CodexJobs.busy(file) && Date() < end { Thread.sleep(forTimeInterval: 10) }
                if CodexJobs.busy(file) { return finish("failed", "the thread was still busy with another turn after \(Int(QUEUE_LIMIT / 3600)) h") }
            }
            try connect()
            _ = try server.request("thread/resume", policy.merging(["threadId": thread, "excludeTurns": true]) { $1 }, timeout: 180)
            let turn = try server.request("turn/start", ["threadId": thread, "input": [["type": "text", "text": task]]])
            let turnId = (turn["turn"] as? [String: Any])?["id"] as? String ?? ""
            say("thread \(thread) turn \(turnId)")
            let end = try server.turnEnd(thread: thread, turn: turnId) { last = $0 }
            if !end.last.isEmpty { last = end.last }
            return finish(end.status, end.error)
        } catch {
            return finish("failed", "\(error)")
        }
    }

    /// The task queued in the thread and the Codex app woken to take it; its turn watched in the app's history to the
    /// end (the agent's messages go to the job's log as they come). Throws only when the queue refuses the task.
    static func viaApp(thread: String, task: String, job: Int? = nil, message: (String) -> Void) throws -> (status: String, error: String) {
        let since = Int64(Date().timeIntervalSince1970 * 1000)
        try CodexApp.queue(thread: thread, message: task)
        CodexApp.wake(thread)
        say("queued in thread \(thread); the Codex app takes it")
        var turnId = "", seen = 0, woken = Date()
        // a turn standing still on a command call: Codex waits for the owner's approval in the app, which Clodex
        // would not know (29.11.2026: a publication stood 12 minutes at «preparing permission request»)
        // owner 30.11.2026: it is told as an open question, settled by itself once the turn goes on
        var size: UInt64 = 0, grew = Date(), told = false, asked = false
        defer { if asked { Inbox.approvalSettled(session: thread) } }
        let taken = Date().addingTimeInterval(QUEUE_LIMIT)
        var ends = Date.distantFuture
        while true {
            Thread.sleep(forTimeInterval: 3)
            guard let t = CodexApp.turn(thread: thread, message: task, since: since) else {
                if Date() > taken { return ("failed", "the Codex app did not take the task in \(Int(QUEUE_LIMIT / 3600)) h: is it open and signed in?") }
                // woken again while the app is open (a turn of the thread may hold the queue); a closed app is not reopened
                if Date().timeIntervalSince(woken) > 60, CodexApp.running { CodexApp.wake(thread); woken = Date() }
                continue
            }
            if turnId.isEmpty {
                turnId = t.id
                ends = Date().addingTimeInterval(TURN_LIMIT)
                say("the Codex app took it: turn \(t.id)")
            }
            let said = CodexApp.messages(thread: thread, turn: t.id)
            for m in said.dropFirst(seen) { say("codex: " + m.replacingOccurrences(of: "\n", with: " ").prefix(300)) }
            seen = max(seen, said.count)
            if let l = said.last { message(l) }
            if t.status != "inProgress" {
                if !t.last.isEmpty { message(t.last) }
                let error = JSON.object(Data(t.error.utf8))?["message"] as? String ?? t.error
                return (t.status, error)
            }
            if Date() > ends { return ("failed", "the turn ran over \(Int(TURN_LIMIT / 3600)) h") }
            if let file = Executors.rollouts([thread])[thread] {
                let now = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64) ?? 0
                if now != size {
                    size = now; grew = Date(); told = false
                    if asked { asked = false; Inbox.approvalSettled(session: thread) }
                }
                else if !told {
                    let still = Date().timeIntervalSince(grew)
                    // an escalated call says what it asks: told soon; another call standing still, after 2 minutes
                    let escalation = still > ESCALATION_S ? CodexApp.escalation(file) : nil
                    if escalation != nil || still > APPROVAL_S && CodexApp.awaitsApproval(file) {
                        told = true; asked = true
                        say("waits for the owner's approval in the Codex app: told as an open question")
                        Inbox.ask(session: thread, text: approvalQuestion(escalation, job: job), options: [], priority: 2, approval: true)
                    }
                }
            }
        }
    }

    /// The open question an approval waiting in the Codex app is told as: Codex's own reason when it gave one.
    static func approvalQuestion(_ e: (reason: String, command: String)?, job: Int?) -> String {
        let who = job.map { "Codex (Clodex's task, job \($0))" } ?? "Codex"
        guard let e else {
            return "\(who) has stood still for 2 minutes on a command: it likely waits for your approval (Allow or Deny) in the Codex app, unless the command just runs long."
        }
        return "\(who) asks your permission in the Codex app (Allow or Deny there)" + (e.reason.isEmpty ? "." : ": \(e.reason)")
            + (e.command.isEmpty ? "" : " Command: \(e.command)")
    }

    static func say(_ text: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        FileHandle.standardOutput.write(Data("\(stamp) \(text)\n".utf8))
    }

    /// `codex app-server` over stdio: JSON-RPC, one message a line.
    final class Server {
        let process = Process()
        private let input = Pipe(), output = Pipe()
        private var lines: [String] = []
        private var buffer = Data()
        private var closed = false
        private let lock = NSLock(), ready = DispatchSemaphore(value: 0)
        private var nextId = 1
        /// The notifications a request passes by on the way to its answer (CodexCompact reads the token counts in them).
        var passed: (([String: Any]) -> Void)?

        init(binary: String, cwd: String) {
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = ["app-server"]
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
            var env = ProcessInfo.processInfo.environment
            env["NO_COLOR"] = "1"
            process.environment = env
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
        }

        func start() throws {
            try process.run()
            let reader = output.fileHandleForReading
            Thread.detachNewThread { [self] in
                while true {
                    let chunk = reader.availableData
                    lock.lock()
                    if chunk.isEmpty { closed = true } else { buffer.append(chunk) }
                    while let nl = buffer.firstIndex(of: 0x0A) {
                        lines.append(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
                        buffer.removeSubrange(buffer.startIndex...nl)
                    }
                    lock.unlock()
                    ready.signal()
                    if chunk.isEmpty { return }
                }
            }
        }

        func stop() {
            try? input.fileHandleForWriting.close()
            guard process.isRunning else { return }
            process.terminate()
            let end = Date().addingTimeInterval(10)
            while process.isRunning && Date() < end { Thread.sleep(forTimeInterval: 0.1) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }

        private func send(_ message: [String: Any]) {
            var m = message
            m["jsonrpc"] = "2.0"
            var data = JSON.data(m)
            data.append(0x0A)
            try? input.fileHandleForWriting.write(contentsOf: data)
        }

        func notify(_ method: String) { send(["method": method]) }

        /// The next message, or nil at the limit; throws once the server is gone.
        private func next(until end: Date) throws -> [String: Any]? {
            while true {
                lock.lock()
                if !lines.isEmpty {
                    let line = lines.removeFirst()
                    lock.unlock()
                    if let m = JSON.object(Data(line.utf8)) { return m }
                    continue
                }
                let gone = closed
                lock.unlock()
                if gone { throw Failure(description: "Codex app-server closed") }
                if ready.wait(timeout: .now() + max(0, end.timeIntervalSinceNow)) == .timedOut, Date() >= end { return nil }
            }
        }

        /// A request's result; notifications on the way go to note(), the server's requests are declined.
        func request(_ method: String, _ params: [String: Any], timeout: TimeInterval = 60) throws -> [String: Any] {
            let id = nextId
            nextId += 1
            send(["id": id, "method": method, "params": params])
            let end = Date().addingTimeInterval(timeout)
            while let m = try next(until: end) {
                if handled(m) { continue }
                guard (m["id"] as? Int) == id else {
                    if m["method"] != nil { passed?(m) }
                    continue
                }
                if let error = m["error"] as? [String: Any] {
                    throw Failure(description: "\(method): \(error["message"] as? String ?? "error")")
                }
                return m["result"] as? [String: Any] ?? [:]
            }
            throw Failure(description: "\(method): Codex app-server did not answer in \(Int(timeout)) s")
        }

        /// The server's notifications to `seen` until it says the end (true) or the limit passes (false).
        func watch(for seconds: TimeInterval, _ seen: ([String: Any]) -> Bool) throws -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while let m = try next(until: end) {
                if handled(m) { continue }
                if m["method"] != nil, seen(m) { return true }
            }
            return false
        }

        /// Until turn/completed of this turn: its status, error and last agent message; message(text) at each one.
        func turnEnd(thread: String, turn: String, message: (String) -> Void) throws -> (status: String, error: String, last: String) {
            let end = Date().addingTimeInterval(TURN_LIMIT)
            while let m = try next(until: end) {
                if handled(m) { continue }
                let params = m["params"] as? [String: Any] ?? [:]
                switch m["method"] as? String {
                case "item/completed":
                    guard let item = params["item"] as? [String: Any] else { break }
                    if let text = Self.describe(item) { say(text) }
                    if item["type"] as? String == "agentMessage", let text = item["text"] as? String, !text.isEmpty { message(text) }
                case "error":
                    let error = params["error"] as? [String: Any] ?? [:]
                    say("error: \(error["message"] as? String ?? "?")" + (params["willRetry"] as? Bool == true ? " (retrying)" : ""))
                case "turn/completed":
                    guard params["threadId"] as? String == thread, let t = params["turn"] as? [String: Any],
                          turn.isEmpty || t["id"] as? String == turn else { break }
                    let items = t["items"] as? [[String: Any]] ?? []
                    let last = items.last { $0["type"] as? String == "agentMessage" }?["text"] as? String ?? ""
                    let error = (t["error"] as? [String: Any])?["message"] as? String ?? ""
                    return (t["status"] as? String ?? "failed", error, last)
                default: break
                }
            }
            throw Failure(description: "the turn did not end in \(Int(TURN_LIMIT / 3600)) h")
        }

        /// A request from the server (an approval, a question): nobody is there to answer, so it is declined.
        private func handled(_ m: [String: Any]) -> Bool {
            guard let method = m["method"] as? String, let id = m["id"] else { return false }
            let result: [String: Any]?
            switch method {
            case "item/commandExecution/requestApproval", "item/fileChange/requestApproval": result = ["decision": "decline"]
            case "execCommandApproval", "applyPatchApproval": result = ["decision": "denied"]
            case "mcpServer/elicitation/request": result = ["action": "decline"]
            case "item/tool/requestUserInput": result = ["answers": [String: Any]()]
            case "item/permissions/requestApproval": result = ["permissions": [String: Any]()]
            default: result = nil
            }
            if let result { send(["id": id, "result": result]) } else {
                send(["id": id, "error": ["code": -32601, "message": "Clodex runs this turn unattended: \(method) is not supported"]])
            }
            say("declined \(method)")
            return true
        }

        /// A finished item as a log line: commands, file changes, tool calls, messages.
        static func describe(_ item: [String: Any]) -> String? {
            switch item["type"] as? String {
            case "commandExecution":
                let code = (item["exitCode"] as? Int).map { " → \($0)" } ?? ""
                return "$ \(item["command"] as? String ?? "")\(code)"
            case "fileChange":
                let paths = (item["changes"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
                return "files: " + paths.joined(separator: ", ")
            case "mcpToolCall":
                return "tool \(item["server"] as? String ?? "")/\(item["tool"] as? String ?? "") \(item["status"] as? String ?? "")"
            case "webSearch": return "web search: \(item["query"] as? String ?? "")"
            case "agentMessage": return "codex: \(item["text"] as? String ?? "")"
            default: return nil
            }
        }
    }
}
