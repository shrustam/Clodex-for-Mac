import AppKit
import CryptoKit
import Foundation

/// An AI agent session on this Mac that can take Clodex's fixes (owner 27.11.2026): a Claude Desktop session or a
/// Codex session (thread). Clodex suggests the newest one with «Clodex» in its title (owner 29.11.2026: the title only,
/// no transcripts read). Only a strong model may change Clodex's code: Opus or stronger (owner: «not to spoil the code
/// on weak models» — Claude's Opus, Fable, Mythos; Codex's Sol and Astra).
struct AgentSession: Identifiable, Hashable {
    enum Kind: String { case claude, codex }
    let kind: Kind
    let id: String          // Claude: the Desktop chat's id (local_…); Codex: the thread's id
    let cli: String         // Claude: the chat's Claude Code session id; Codex: the thread's id
    let title: String
    let cwd: String
    let model: String
    let updated: Date
    let open: Bool          // Claude: the chat's window is open in Claude Desktop (it can take a message now)
    var score = 0
    var reason = ""
    /// Why Clodex can never write into it, in a few words (a scheduled task's session, Bypass permissions, approvals
    /// «never»); empty: it takes messages.
    var blocked = ""

    var strong: Bool { Executors.strong(model) }
    var agent: String { kind == .claude ? "Claude" : "Codex" }
    /// «Codex, GPT 6.2 Sol»
    var about: String { "\(agent), " + (model.isEmpty ? "model unknown" : Executors.short(model)) }
}

enum Executors {
    static let REPO = "Clodex-for-Mac"

    static func strong(_ model: String) -> Bool {
        let m = model.lowercased().replacingOccurrences(of: "[1m]", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if ["opus", "fable", "mythos", "sol", "astra"].contains(m) { return true }
        return m.range(of: #"^(claude-(opus|fable|mythos)-[0-9]+([.-][0-9]+)*|gpt-[0-9]+(\.[0-9]+)*-(sol|astra))$"#,
                       options: .regularExpression) != nil
    }

    /// A model's name as people write it: «claude-opus-5-5» → «Opus 5.5», «gpt-6.2-sol» → «GPT 6.2 Sol».
    static func short(_ model: String) -> String {
        var words: [String] = []
        let base = model.split(separator: "[").first.map(String.init) ?? model   // «[1m]»: the long context
        for part in base.replacingOccurrences(of: "claude-", with: "").split(separator: "-").map(String.init) {
            if part.allSatisfy({ $0.isNumber || $0 == "." }), let last = words.last, last.allSatisfy({ $0.isNumber || $0 == "." }) {
                words[words.count - 1] = last + "." + part
            } else {
                words.append(part.lowercased() == "gpt" ? "GPT" : part.prefix(1).uppercased() + part.dropFirst())
            }
        }
        return words.joined(separator: " ") + (model.lowercased().contains("[1m]") ? " 1M" : "")
    }

    /// A new install, once (owner 29.11.2026: «leave one word, Clodex; the newer session wins»): among the sessions with
    /// «Clodex» in their title that take messages, «Clodex fixes» takes the newest with a strong model and «Your tasks»
    /// the newest with any model; until one is found it looks again at the next launch. The user's own choice, None
    /// included, is never changed.
    static func suggestOnce() {
        guard !UserDefaults.standard.bool(forKey: SUGGESTED) else { return }
        DispatchQueue.global(qos: .utility).async {
            let named = list().filter { $0.score > 0 && $0.blocked.isEmpty }
            guard let best = named.first else { return }
            let fixes = named.first { $0.strong }
            DispatchQueue.main.async {
                guard !UserDefaults.standard.bool(forKey: SUGGESTED) else { return }
                UserDefaults.standard.set(true, forKey: SUGGESTED)
                if Settings.shared.executorId.isEmpty, let fixes {
                    Settings.shared.executorId = fixes.id
                    Settings.shared.executorEnabled = true
                    Log.info("executors", "fixes session chosen by itself", ["session": fixes.id, "why": fixes.reason])
                }
                var map = ExecutorMap.load()
                if !map.contains(where: { $0.key == ExecutorMap.GENERAL }) {
                    map.append(Executor(key: ExecutorMap.GENERAL, title: "Everything else", about: "any task no other executor leads",
                                        paths: ["~"], agent: best.kind.rawValue, session: best.id))
                    ExecutorMap.save(map)
                    Log.info("executors", "tasks session chosen by itself", ["session": best.id])
                }
            }
        }
    }

    /// The user chose the developer session or «Your tasks» (a session or None): suggestOnce leaves them alone from now on.
    static func chosenByUser() { UserDefaults.standard.set(true, forKey: SUGGESTED) }
    static let SUGGESTED = "executor_suggested"

    /// The sessions of the last 30 days, the suggested for Clodex first; kept 60 s (the Developer tab and the watch
    /// window read it).
    static func list() -> [AgentSession] {
        if let (at, list) = fullLock.withLock({ full }), Date().timeIntervalSince(at) < 60 { return list }
        let list = rank(claude() + codex(), clodex: true)
        fullLock.withLock { full = (Date(), list) }
        return list
    }
    private static let fullLock = NSLock()
    nonisolated(unsafe) private static var full: (Date, [AgentSession])?

    /// The order of every session list (owner 29.11.2026: the pickers use Clodex's own choice of the best session).
    /// clodex: the ones with «Clodex» in their title first; folders: the sessions working there first (a project's
    /// executor); prefer: that one first (the chosen); then the newest. A weak model is not moved down: where a strong
    /// one is needed the list shows it grey with why.
    static func rank(_ sessions: [AgentSession], clodex: Bool = false, folders: [String] = [], prefer: String = "") -> [AgentSession] {
        let roots = folders.map(ExecutorMap.expand)
        return sessions.map { s in
            var s = s, score = 0, reason = ""
            if clodex {
                if s.title.localizedCaseInsensitiveContains("clodex") { score += 100; reason = "named after Clodex" }
            }
            if roots.contains(where: { s.cwd == $0 || s.cwd.hasPrefix($0 + "/") }) { score += 200; if reason.isEmpty { reason = "works in this folder" } }
            if !prefer.isEmpty && s.id == prefer { score += 1000 }
            s.score = score
            s.reason = reason
            return s
        }
        .sorted { ($0.score, $0.updated) > ($1.score, $1.updated) }
    }

    /// One session by its id, without reading the transcripts (fast: the executors' hand-over).
    static func find(_ id: String) -> AgentSession? {
        // a Claude chat's record is the file named by its id: read that one, not all ~2000 (28.11.2026: the answers'
        // delivery every 2 minutes read them all on the main thread, macOS reported 56% CPU over 3 minutes)
        if id.hasPrefix("local_") { return claudeOne(id) }
        if let s = CodexApp.thread(id) {
            return AgentSession(kind: .codex, id: s.id, cli: s.id, title: s.title, cwd: s.cwd, model: s.model,
                                updated: s.updated, open: true)
        }
        return codex().first { $0.id == id } ?? codexThread(id)
    }

    /// Only the chat chosen for Clodex itself needs a strong model; ordinary executors accept any model.
    static func requireStrong(_ session: AgentSession) throws {
        let current = session.kind == .codex ? CodexApp.thread(session.cli)?.model ?? "" : session.model
        guard strong(current) else {
            let model = current.isEmpty ? "an unknown model" : short(current)
            throw Failure(description: "«\(session.title)» runs \(model). The developer session and watching need Sol or Astra in Codex, or Opus, Fable or Mythos in Claude. Change the session's model, then choose it again.")
        }
    }

    static func chooseFixes(_ id: String) throws {
        if !id.isEmpty {
            guard let s = find(id) else { throw Failure(description: "This session could not be found. Open the tab again and choose it again.") }
            try requireStrong(s)
        }
        Settings.shared.executorId = id
        Settings.shared.executorEnabled = !id.isEmpty
        chosenByUser()
    }

    /// A Codex thread the session index does not list (one an earlier Clodex started with `codex exec`; the threads
    /// Clodex starts now through app-server are listed), found by its rollout file; its title is its executor's.
    static func codexThread(_ id: String) -> AgentSession? {
        guard id.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: .regularExpression) != nil,
              let file = rollouts([id])[id] else { return nil }
        let (cwd, model) = head(file)
        let title = ExecutorMap.load().first { $0.session == id }?.title ?? "Codex session"
        let updated = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        return AgentSession(kind: .codex, id: id, cli: id, title: title, cwd: cwd, model: model, updated: updated, open: true)
    }

    /// The sessions, the newest first (the Executors tab's choice); kept 30 s, so switching tabs does not read them again.
    static func quickList() -> [AgentSession] {
        if let (at, list) = quickLock.withLock({ quick }), Date().timeIntervalSince(at) < 30 { return list }
        let list = (claude() + codex()).sorted { $0.updated > $1.updated }
        quickLock.withLock { quick = (Date(), list) }
        return list
    }
    private static let quickLock = NSLock()
    nonisolated(unsafe) private static var quick: (Date, [AgentSession])?

    /// The chosen session, found by its id alone (it runs on the main thread when a fix is offered).
    static var chosen: AgentSession? {
        let id = Settings.shared.executorId
        return id.isEmpty ? nil : find(id)
    }

    // MARK: Claude Desktop

    static var claudeHome: URL {
        URL(fileURLWithPath: (ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? "~/.claude" as String)
            .replacingOccurrences(of: "~", with: NSHomeDirectory()))
    }
    static var claudeMeta: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    }

    private static func claude() -> [AgentSession] {
        let fm = FileManager.default
        let open = Set(ClaudeDesktop.live().compactMap { $0["hostSessionId"] as? String })
        var out: [AgentSession] = []
        let since = Date().addingTimeInterval(-30 * 86400)
        guard let accounts = try? fm.contentsOfDirectory(at: claudeMeta, includingPropertiesForKeys: nil) else { return [] }
        for account in accounts {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                for file in (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: nil)) ?? [] where file.lastPathComponent.hasPrefix("local_") {
                    guard let s = claudeRecord(file, open: open), s.updated > since else { continue }
                    out.append(s)
                }
            }
        }
        return out
    }

    /// One Claude chat by its id, from its own record file (any age, as the full scan's 30 days would drop an old one
    /// the owner still answers).
    private static func claudeOne(_ id: String) -> AgentSession? {
        guard id.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil else { return nil }
        let fm = FileManager.default
        let open = Set(ClaudeDesktop.live().compactMap { $0["hostSessionId"] as? String })
        for account in (try? fm.contentsOfDirectory(at: claudeMeta, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                let file = org.appendingPathComponent(id + ".json")
                if fm.fileExists(atPath: file.path), let s = claudeRecord(file, open: open), s.id == id { return s }
            }
        }
        return nil
    }

    /// A Claude Desktop chat record, nil when archived or not one.
    private static func claudeRecord(_ file: URL, open: Set<String>) -> AgentSession? {
        guard let data = try? Data(contentsOf: file), let m = JSON.object(data),
              m["isArchived"] as? Bool != true, let id = m["sessionId"] as? String, let cli = m["cliSessionId"] as? String else { return nil }
        return AgentSession(kind: .claude, id: id, cli: cli, title: m["title"] as? String ?? "Claude session",
                            cwd: m["cwd"] as? String ?? "", model: m["model"] as? String ?? "",
                            updated: Date(timeIntervalSince1970: (m["lastActivityAt"] as? Double ?? 0) / 1000),
                            open: open.contains(id),
                            blocked: ClaudeDesktop.blockedShort(record: m))
    }

    /// The session's conversation file: Claude Code's transcript of the chat, or the Codex thread's rollout.
    static func transcript(_ s: AgentSession) -> URL? {
        switch s.kind {
        case .codex: return rollouts([s.id])[s.id]
        case .claude:
            let projects = claudeHome.appendingPathComponent("projects")
            let dirs = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
            return dirs.map { $0.appendingPathComponent(s.cli + ".jsonl") }.first { FileManager.default.fileExists(atPath: $0.path) }
        }
    }

    /// The last 2 MB of a file as text.
    static func tail(_ file: URL, bytes: Int = 2_000_000) -> String {
        guard let h = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        return String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
    }

    // MARK: Codex

    static var codexHome: URL {
        URL(fileURLWithPath: (ProcessInfo.processInfo.environment["CODEX_HOME"] ?? "~/.codex" as String)
            .replacingOccurrences(of: "~", with: NSHomeDirectory()))
    }

    private static func codex() -> [AgentSession] {
        let index = codexHome.appendingPathComponent("session_index.jsonl")
        guard let text = try? String(contentsOf: index, encoding: .utf8) else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let since = Date().addingTimeInterval(-30 * 86400)
        var latest: [String: (String, Date)] = [:]
        for line in text.split(separator: "\n") {
            guard let row = JSON.object(Data(line.utf8)), let id = row["id"] as? String else { continue }
            let date = (row["updated_at"] as? String).flatMap { iso.date(from: $0) } ?? .distantPast
            if date > since { latest[id] = (row["thread_name"] as? String ?? "Codex session", date) }
        }
        let files = rollouts(Set(latest.keys))
        let never = Set(CodexApp.file("state_").map {
            CodexApp.query($0, "SELECT id FROM threads WHERE approval_mode = 'never'", []).compactMap { $0["id"] as? String }
        } ?? [])
        return latest.compactMap { id, value in
            guard let file = files[id] else { return nil }
            let (cwd, model) = head(file)
            return AgentSession(kind: .codex, id: id, cli: id, title: value.0, cwd: cwd, model: model, updated: value.1,
                                open: true,
                                blocked: never.contains(id) ? "made with approvals «never»" : "")
        }
    }

    /// A rollout's folder and model, from its start only: a rollout can be tens of MB (28.11.2026: reading them whole
    /// slowed the settings).
    private static func head(_ file: URL) -> (cwd: String, model: String) {
        let handle = try? FileHandle(forReadingFrom: file)
        let head = String(decoding: (try? handle?.read(upToCount: 300_000)) ?? Data(), as: UTF8.self)
        try? handle?.close()
        var cwd = "", model = ""
        for line in head.split(separator: "\n") {
            guard let row = JSON.object(Data(line.utf8)), let payload = row["payload"] as? [String: Any] else { continue }
            if cwd.isEmpty, let c = payload["cwd"] as? String { cwd = c }
            if row["type"] as? String == "turn_context", let m = payload["model"] as? String { model = m }
        }
        return (cwd, model)
    }

    /// The rollout files of these threads (sessions/YYYY/MM/DD/rollout-…-<id>.jsonl).
    static func rollouts(_ ids: Set<String>) -> [String: URL] {
        var out: [String: URL] = [:]
        let root = codexHome.appendingPathComponent("sessions")
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return out }
        for case let url as URL in walk where url.pathExtension == "jsonl" {
            let name = url.deletingPathExtension().lastPathComponent
            if let id = ids.first(where: { name.hasSuffix($0) }) { out[id] = url }
        }
        return out
    }

    // MARK: delivery

    struct Failure: Error, CustomStringConvertible { let description: String }

    /// Sends a task: into the open Claude Desktop chat (its local channel), or to the Codex thread as its next turn (a
    /// Codex job through app-server, so it shows in the Codex app and its end is told as a job's). Throws with a reason
    /// the owner can act on.
    /// true: the session was busy and the task waits in its queue (a Codex thread's: it starts when that turn ends).
    @discardableResult
    static func send(_ task: String, to s: AgentSession, strongOnly: Bool = true) throws -> Bool {
        if strongOnly { try requireStrong(s) }
        if s.kind == .claude { Notices.shared.handed(session: s.id) }   // a Codex task is noted by its job (CodexJobs)
        switch s.kind {
        case .claude:
            let mark = DeliveryReceipt.mark(s)   // where the transcript ends before the write: the receipt is looked for after it
            let (queued, uuid) = try ClaudeDesktop.send(cli: s.cli, message: task, from: "Clodex for Mac")
            Log.info("executor", queued ? "task queued: the chat is busy" : "task sent",
                     ["agent": s.kind.rawValue, "session": s.id, "chars": task.count, "uuid": uuid])
            DeliveryReceipt.watch(uuid: uuid, text: task, session: s, from: mark)
            return queued
        case .codex:
            guard CodexJobs.binary != nil else { throw Failure(description: "Codex is not installed: install the Codex app (it brings the codex command), then ask again.") }
            let busy = CodexJobs.busy(thread: s.cli)
            let job = try CodexJobs.shared.follow(task: task, thread: s.cli, folder: s.cwd, title: s.title)
            Log.info("executor", busy ? "task queued: the thread is busy" : "task sent",
                     ["agent": s.kind.rawValue, "session": s.id, "chars": task.count, "job": job])
            return busy
        }
    }

    /// The task a fix is handed over with.
    /// A task from the user for an executor (give_task): what, the details, his last words, how to report.
    static func userTask(task: String, details: String, session: AgentSession? = nil, conversation: [Message] = Conversation.shared.history) -> String {
        let said = conversation.filter { $0.who != .tool }.suffix(6)
            .map { ($0.who == .me ? "User: " : "Clodex: ") + $0.text.replacingOccurrences(of: "\n", with: " ") }
            .joined(separator: "\n")
        var text = "A task from your user, passed on by Clodex (their voice secretary).\n\nTask: \(task)"
        if !details.isEmpty { text += "\nDetails: \(details)" }
        if !said.isEmpty { text += "\n\nThe conversation's last lines, for context only (other requests in them went elsewhere; do not act on them):\n" + said }
        text += "\n\nDo it as your user would want.\n" + clodexLines(session?.id)
        return text
    }

    /// Short (owner 27.11.2026: the first tasks carried 30 log lines of model loads and cache prints): the request,
    /// the user's last words, only the warnings and errors among the recent log lines, and the way to work.
    static func fixTask(problem: String, details: String, session: AgentSession? = nil, conversation: [Message] = Conversation.shared.history) -> String {
        let home = NSHomeDirectory()
        // the user's own words with it (27.11.2026: the model wrote «the details are not in the context» for a
        // request it had just heard): the conversation's last lines, without the tool chips
        let said = conversation.filter { $0.who != .tool }.suffix(6)
            .map { ($0.who == .me ? "User: " : "Clodex: ") + $0.text.replacingOccurrences(of: "\n", with: " ") }
            .joined(separator: "\n")
        // only the last 10 minutes' warnings and errors, each cut to 200 characters
        let iso = ISO8601DateFormatter(), since = Date().addingTimeInterval(-600)
        let warnings = tail(AppLog.url, bytes: 20_000).split(separator: "\n").suffix(200)
            .filter { line in
                guard line.contains("Z W ") || line.contains("Z E "),
                      let when = line.split(separator: " ").first.flatMap({ iso.date(from: String($0)) }) else { return false }
                return when > since
            }
            .suffix(8).map { String($0.prefix(200)).replacingOccurrences(of: home, with: "~") }
        var text = """
            Clodex for Mac: a change its user asked for.

            What: \(problem)
            Details: \(details)
            """
        if !said.isEmpty { text += "\n\nThe conversation's last lines, for context only (other requests in them went elsewhere; do not act on them):\n" + said }
        if !warnings.isEmpty { text += "\n\nRecent warnings and errors in its log:\n" + warnings.joined(separator: "\n") }
        text += "\n\n\(Updater.shown), macOS \(ProcessInfo.processInfo.operatingSystemVersionString).\n" + Self.howToChange()
        return text + "\n" + clodexLines(session?.id)
    }

    /// How a session talks back to Clodex, the same for Claude and Codex (owner 28.11.2026: «I want to work with Clodex
    /// alone, without going into the agents' apps»): its questions go to Clodex too, its reports name the session, so
    /// Clodex can read it for details and send the answers back.
    static func clodexLines(_ session: String?) -> String {
        let app = Bundle.main.bundleURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") + "/Contents/MacOS/Clodex"
        guard let id = session, !id.isEmpty else {
            return "Then tell Clodex in a sentence or two: \(app) --message \"<your session's name>\" \"<what you did>\""
        }
        return """
            Your user talks to you through Clodex, by voice. Your session's id for Clodex: \(id).
            - A question or a decision for the user: send it to Clodex, which reads it to them and sends their answer back \
            into this session: \(app) --ask \(id) --priority <2 the work waits on it, 1 normal, 0 minor> "<the question, \
            with what they need to decide it>" ["<option>" …]. One question per call. The user hears it read out, not \
            on a screen: begin it in plain words with what happened and what changes for them; an id, a hash, a build \
            number or an internal name only with what it is. Then end your turn without a question form: a form holds this \
            session, and the answer waits behind it. A form only when a step needs the \
            user's own click here (a permission a message cannot give); say so in the question to Clodex.
            - When done, tell Clodex in a sentence or two: \(app) --message --session \(id) "<your session's name>" "<what you did>".
            """
    }

    /// How an agent changes this user's Clodex so that it runs (owner 28.11.2026: users improve their own Clodex; an
    /// agent made a change and neither built nor installed it): in the folder this Clodex was built from, committed
    /// to its branch main (updates merge Clodex's main into it), built and installed by ./run.sh, checked in the log.
    static func howToChange() -> String {
        let home = NSHomeDirectory()
        let app = Bundle.main.bundleURL.path.replacingOccurrences(of: home, with: "~") + "/Contents/MacOS/Clodex"
        let log = AppLog.url.path.replacingOccurrences(of: home, with: "~")
        guard let source = Updater.source?.replacingOccurrences(of: home, with: "~") else {
            return """
                This Clodex was not built from a source on this Mac: there is nothing here to build. Tell the user to go \
                through Settings → Developer (the Command Line Tools, Clodex's source, «Run Clodex from its source»; no \
                Xcode needed). Then, in the source folder: commit the change to the branch main, run ./run.sh (it \
                builds, installs and restarts Clodex), check \(log) for a fresh «launched» line. Report back: \
                \(app) --message "<your session's name>" "<what you did>"
                """
        }
        return """
            Make the change where this Clodex is built from: \(source) (git; README «For AI agents» there).
            1. Work on the branch main: Clodex's updates merge GitHub's main into it, so commit every change there; \
            never leave changes uncommitted (an update then stops).
            2. Build, install and restart it: ./run.sh in \(source). It waits for a quiet moment, replaces the app and \
            starts it. A failed build changes nothing: fix it and run again.
            3. Check it runs: \(log) gets a fresh «launched» line after your build, and no «E crash:». Then check what \
            you changed as far as you can without the user (the check runs listed at the top of Clodex/Dictation/Cli.swift).
            4. Tell Clodex in a sentence what you did (below).
            5. Offer the user a pull request to https://github.com/shrustam/Clodex-for-Mac only with their yes: a \
            branch from origin/main with just this change, no personal data; push it and switch back to main at once \
            (an update switches a folder left on another branch back to main).
            """
    }

}

/// Claude Desktop's local message channel (owner 27.11.2026: the same for every user — a task appears in the open
/// chat at once). Each open chat has a row in ~/.claude/sessions/<pid>.json with its socket; the socket's owner must be
/// that process (LOCAL_PEERPID), its key file (<pid>.<sha256 of the socket path>.key, the user's own, not readable by
/// others) gives the token. The chat must be idle and not in Bypass permissions. An undocumented protocol: a change
/// in Claude Desktop shows here as a clear error, never as a fallback to something else.
enum ClaudeDesktop {
    /// The open chats' rows.
    static func live() -> [[String: Any]] {
        let dir = Executors.claudeHome.appendingPathComponent("sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file), let row = JSON.object(data), let pid = row["pid"] as? Int,
                  file.deletingPathExtension().lastPathComponent == String(pid), row["entrypoint"] as? String == "claude-desktop",
                  row["pidDomain"] as? String == "darwin", kill(pid_t(pid), 0) == 0 || errno == EPERM else { return nil }
            return row
        }
    }

    /// How long writing to and reading from a chat's socket may block.
    static let SOCKET_TIMEOUT_S = 2.0

    /// Writes the message into the chat; queued when the chat was busy or waiting for its user: Claude Desktop queues it
    /// and the chat takes it after its turn (owner 28.11.2026: «can it be sent even when the executor is busy?»); uuid —
    /// the message's id, which the chat's transcript shows once it takes it (DeliveryReceipt).
    @discardableResult
    static func send(cli: String, message: String, from: String) throws -> (queued: Bool, uuid: String) {
        let rows = live().filter { $0["sessionId"] as? String == cli }
        guard rows.count == 1, let row = rows.first, let pid = row["pid"] as? Int else {
            throw Executors.Failure(description: "That session is not open in Claude Desktop: open it there (its title in the sidebar), then ask again.")
        }
        let queued = row["status"] as? String != "idle" || !(row["waitingFor"] as? String ?? "").isEmpty
        // some open chats have no message channel at all (28.11.2026: a daily check's chat, a scheduled task's chat):
        // opening them again does not help
        guard row["messagingSocketPath"] as? String != nil else {
            throw Executors.Failure(description: "That session takes no messages from other programs: Claude Desktop gives it no message channel (a scheduled task's session is like that). Type it into the session yourself.")
        }
        guard row["peerProtocol"] as? Int == 1, let path = row["messagingSocketPath"] as? String, path.hasPrefix("/") else {
            throw Executors.Failure(description: "This Claude Desktop's message channel is not supported: update Claude Desktop and Clodex, then ask again.")
        }
        if let host = row["hostSessionId"] as? String, mode(host) == "bypassPermissions" {
            throw Executors.Failure(description: "That session runs in Bypass permissions, and Clodex doesn't write there: switch the permission mode at the bottom of that session, next to the input, to another one (e.g. Auto), then ask again.")
        }
        let token = try self.token(pid: pid, row: row, path: path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Executors.Failure(description: "No socket.") }
        defer { close(fd) }
        // this runs on the main thread: a channel that stops reading must not hang the app (a local socket's buffer
        // is 8 KB, a task can be half of that), so writing and reading give up after SOCKET_TIMEOUT_S
        var limit = timeval(tv_sec: Int(Self.SOCKET_TIMEOUT_S), tv_usec: 0)
        for option in [SO_SNDTIMEO, SO_RCVTIMEO] {
            guard setsockopt(fd, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
                throw Executors.Failure(description: "No socket timeout.")
            }
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Executors.Failure(description: "Socket path too long.") }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (i, b) in bytes.enumerated() { buffer[i] = b }
            buffer[bytes.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw Executors.Failure(description: "That session's channel did not answer: Claude Desktop may be restarting; ask again in a moment.") }
        var peer: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, 0 /* SOL_LOCAL */, 2 /* LOCAL_PEERPID */, &peer, &size) == 0, peer == pid_t(pid) else {
            throw Executors.Failure(description: "The session channel's owner changed: nothing was sent; ask again in a moment.")
        }
        let uuid = UUID().uuidString.lowercased()
        let frame: [String: Any] = ["type": "user", "session_id": cli, "uuid": uuid, "msg_id": uuid, "from": from,
                                    "message": ["role": "user", "content": message], "priority": "next"]
        var packet = Data()
        for item in [["type": "auth", "token": token] as [String: Any], frame] {
            packet.append(try JSONSerialization.data(withJSONObject: item))
            packet.append(0x0A)
        }
        var sent = 0
        while sent < packet.count {
            let n = packet.withUnsafeBytes { write(fd, $0.baseAddress! + sent, packet.count - sent) }
            if n > 0 { sent += n; continue }
            if n < 0 && errno == EINTR { continue }
            let stalled = n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)
            throw Executors.Failure(description: stalled
                ? "That session's channel did not take the message within \(Int(Self.SOCKET_TIMEOUT_S)) s: it may not have arrived whole; check that session, then ask again."
                : "The message was not written.")
        }
        shutdown(fd, SHUT_WR)
        // the reply is only drained: a read that times out loses nothing
        var sink = [UInt8](repeating: 0, count: 4096)
        while read(fd, &sink, sink.count) > 0 {}
        return (queued, uuid)
    }

    /// The chat's permission mode from Claude Desktop's own record of it.
    private static func mode(_ host: String) -> String? { record(host)?["permissionMode"] as? String }

    /// Claude Desktop's own record of the chat (its permission mode, its scheduled task).
    static func record(_ host: String) -> [String: Any]? {
        let fm = FileManager.default
        for account in (try? fm.contentsOfDirectory(at: Executors.claudeMeta, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                let file = org.appendingPathComponent(host + ".json")
                if let data = try? Data(contentsOf: file), let m = JSON.object(data) { return m }
            }
        }
        return nil
    }

    /// The chat waits for its user's answer in its own question form: a message is queued behind it until the user
    /// answers the form there (29.11.2026: the owner's voice yes waited behind a chat's question form, the work stood).
    static func heldByForm(_ host: String) -> Bool {
        guard let row = live().first(where: { $0["hostSessionId"] as? String == host }) else { return false }
        return row["status"] as? String == "waiting" && !(row["waitingFor"] as? String ?? "").isEmpty
    }

    /// Why the chat cannot take Clodex's messages even when open, or nil (owner 29.11.2026: Clodex kept switching
    /// Claude Desktop to the daily checks' chats): a scheduled task's chat gets no message channel, a Bypass chat refuses.
    static func neverTakes(_ host: String) -> String? { record(host).flatMap(neverTakes(record:)) }

    /// neverTakes in a few words, for the session pickers; empty when it takes messages.
    static func blockedShort(record r: [String: Any]) -> String {
        if let task = r["scheduledTaskId"] as? String, !task.isEmpty { return "a scheduled task's session" }
        return r["permissionMode"] as? String == "bypassPermissions" ? "Bypass permissions mode" : ""
    }

    static func neverTakes(record r: [String: Any]) -> String? {
        if let task = r["scheduledTaskId"] as? String, !task.isEmpty {
            return "it is a scheduled task's session, and Claude Desktop gives those no message channel; type it into that session yourself"
        }
        if r["permissionMode"] as? String == "bypassPermissions" {
            return "that session runs in Bypass permissions, and Clodex doesn't write there: switch the permission mode at the bottom of that session, next to the input, to another one (e.g. Auto)"
        }
        return nil
    }

    static func token(pid: Int, row: [String: Any], path: String) throws -> String {
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = Executors.claudeHome.appendingPathComponent("sessions/\(pid).\(digest).key")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0,
              let data = try? Data(contentsOf: file), let key = JSON.object(data), let token = key["peerToken"] as? String,
              token.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
              let started = row["procStart"] as? String, key["procStart"] as? String == started else {
            throw Executors.Failure(description: "The session channel's key does not match its Claude process.")
        }
        return token
    }
}

/// A write into a chat's channel is no proof the message arrived (as a delivery worker has it: done only when
/// its uuid shows in the session's transcript). After each write the transcript is watched off the main thread, from
/// where it ended before the write. Claude Code records the message as soon as it reads it: a queue row (type
/// queue-operation, operation enqueue) with its text, at once when idle or busy. It writes our uuid (origin.msg_id; older
/// versions: the row's own uuid) when the chat takes it: at once when idle; a busy chat takes it at its next tool result
/// (a queued_command attachment) or after its turn, which can be long. So: the uuid seen — received; only the queue row
/// — it arrived and waits, never an alarm however long the turn; neither in RECEIPT_S (the worker's RECEIPT_SEC) — a
/// notice that it may not have arrived. Looks at FIRST_S, then every EVERY_S (the worker's 15 s).
enum DeliveryReceipt {
    static let FIRST_S = 5.0, EVERY_S = 15.0, RECEIPT_S = 600.0
    private static let queue = DispatchQueue(label: "clodex.delivery-receipt", qos: .utility)

    /// What the transcript shows of the message.
    enum Seen: Comparable { case nothing, queued, taken }

    /// The session's transcript and its size now (a stat; the transcript found later is read from its start).
    static func mark(_ s: AgentSession) -> (file: URL?, offset: UInt64) {
        guard let file = Executors.transcript(s) else { return (nil, 0) }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.uint64Value ?? 0
        return (file, size)
    }

    private final class Watch {
        let uuid: String, text: String, session: AgentSession, started = Date()
        var file: URL?, offset: UInt64, seen = Seen.nothing
        init(_ uuid: String, _ text: String, _ session: AgentSession, _ mark: (file: URL?, offset: UInt64)) {
            self.uuid = uuid; self.text = text; self.session = session; file = mark.file; offset = mark.offset
        }
    }

    static func watch(uuid: String, text: String, session s: AgentSession, from mark: (file: URL?, offset: UInt64)) {
        let w = Watch(uuid, text, s, mark)
        queue.asyncAfter(deadline: .now() + FIRST_S) { look(w) }
    }

    private static func look(_ w: Watch) {
        if w.file == nil { w.file = Executors.transcript(w.session); w.offset = 0 }
        if let file = w.file {
            let (seen, next) = scan(file, from: w.offset, uuid: w.uuid, text: w.text)
            w.offset = next
            if seen == .taken {
                Log.info("executor", "task received", ["session": w.session.id, "uuid": w.uuid, "s": Int(Date().timeIntervalSince(w.started))])
                return
            }
            if seen == .queued && w.seen == .nothing {
                w.seen = .queued
                Log.info("executor", "task in the chat's queue", ["session": w.session.id, "uuid": w.uuid])
            }
        }
        guard Date().timeIntervalSince(w.started) >= RECEIPT_S else {
            queue.asyncAfter(deadline: .now() + EVERY_S) { look(w) }
            return
        }
        if w.seen == .queued {   // the chat has it and its turn goes on: no alarm
            Log.info("executor", "task still in the chat's queue", ["session": w.session.id, "uuid": w.uuid])
            return
        }
        Log.warn("executor", "task receipt missing", ["session": w.session.id, "uuid": w.uuid, "transcript": w.file != nil])
        let title = w.session.title
        DispatchQueue.main.async {
            Notices.shared.add("The task sent to «\(title)» may not have arrived: Claude Desktop's channel took it, but that session's transcript has not shown it in \(Int(RECEIPT_S / 60)) minutes. Look in that session and send it again if it is not there.",
                               cause: "A delivery that failed", session: w.session.id, priority: 2)
        }
    }

    /// The transcript from offset on: what its complete lines show of the message, and where the next look starts (the
    /// line still being written is read again). A shorter file (rewritten) is read from its start.
    static func scan(_ file: URL, from offset: UInt64, uuid: String, text: String) -> (seen: Seen, next: UInt64) {
        guard let h = try? FileHandle(forReadingFrom: file) else { return (.nothing, offset) }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size < offset ? 0 : offset
        guard (try? h.seek(toOffset: start)) != nil, let data = try? h.readToEnd(), let end = data.lastIndex(of: 0x0A) else {
            return (.nothing, start)
        }
        let id = Data(uuid.utf8), head = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        var seen = Seen.nothing
        for line in data[data.startIndex..<end].split(separator: 0x0A, omittingEmptySubsequences: true) {
            if line.range(of: id) != nil { return (.taken, start + UInt64(end - data.startIndex + 1)) }
            guard seen == .nothing, !head.isEmpty, line.range(of: Data(#""queue-operation""#.utf8)) != nil,
                  let row = JSON.object(Data(line)), row["operation"] as? String == "enqueue",
                  let content = row["content"] as? String, content.contains(head) else { continue }
            seen = .queued
        }
        return (seen, start + UInt64(end - data.startIndex + 1))
    }
}

// MARK: a session by its name

extension Executors {
    /// The sessions a name the owner said fits (give_task's session; owner 29.11.2026: «write into the session I name,
    /// Claude or Codex»): Claude Desktop chats and the Codex app's threads of the last 30 days, archived ones aside. Its
    /// id gives that one session; a name gives the best-fitting, the newest first: the same title (case, punctuation
    /// and diacritics aside), else a title holding the name as a phrase (or a title cut with «…» the name begins
    /// with), else a title with every word of the name in some form (an ending may differ). Several: the owner chooses.
    static func named(_ name: String) -> [AgentSession] {
        let said = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = claude() + CodexApp.threads().map {
            AgentSession(kind: .codex, id: $0.id, cli: $0.id, title: $0.title, cwd: $0.cwd, model: $0.model,
                         updated: $0.updated, open: true)
        }
        if let s = all.first(where: { $0.id == said }) { return [s] }
        let scored = all.map { ($0, fit(said, $0.title)) }.filter { $0.1 > 0 }
        guard let best = scored.map(\.1).max() else { return [] }
        return scored.filter { $0.1 == best }.map(\.0).sorted { $0.updated > $1.updated }
    }

    /// How a title fits a said name: 3 the same, 2 a phrase of it, 1 every word of the name in some form, 0 not.
    static func fit(_ name: String, _ title: String) -> Int {
        let n = words(name), t = words(title)
        guard !n.isEmpty, !t.isEmpty else { return 0 }
        if n == t { return 3 }
        if (" " + t.joined(separator: " ") + " ").contains(" " + n.joined(separator: " ") + " ") { return 2 }
        // a title cut with «…» (a Codex thread's first words): the name goes on past it, its last word may be cut too
        if title.trimmingCharacters(in: .whitespaces).hasSuffix("…"), n.count >= t.count,
           Array(n.prefix(t.count - 1)) == Array(t.dropLast()), n[t.count - 1].hasPrefix(t[t.count - 1]) { return 2 }
        return n.allSatisfy { w in t.contains { same(w, $0) } } ? 1 : 0
    }

    /// Lowercased words without punctuation and diacritics.
    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// One word in another form: the same, or (4 letters and more) sharing all but at most the last two letters.
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let common = zip(a, b).prefix { $0 == $1 }.count
        return common >= 4 && common >= max(a.count, b.count) - 2
    }

    /// The sessions a name fits, one line each, for the owner's choice: title, agent, folder, last active, id.
    static func listed(_ list: [AgentSession], limit: Int = 8) -> String {
        func ago(_ d: Date) -> String {
            let m = Int(Date().timeIntervalSince(d) / 60)
            return m < 60 ? "\(m) min ago" : m < 2880 ? "\(m / 60) h ago" : "\(m / 1440) days ago"
        }
        let lines = list.prefix(limit).map { s in
            "- «\(s.title)» · \(s.kind == .claude ? "Claude" : "Codex") · \(s.cwd.isEmpty ? "no folder" : ExecutorMap.tilde(s.cwd)) · active \(ago(s.updated)) · id \(s.id)"
        }
        return lines.joined(separator: "\n") + (list.count > limit ? "\n- and \(list.count - limit) more" : "")
    }

    /// Why Clodex does not write into this named session, or nil: a chat that takes no messages from other programs (a
    /// Bypass one, a scheduled task's);
    /// a Codex thread made with approvals «never» (Codex cannot ask there for what a task needs), or one Clodex cannot
    /// write into now (another process holds it: the Codex app shows it read-only).
    static func refusal(_ s: AgentSession, _ probe: RoutingShadow.Probe) -> String? {
        guard s.kind == .codex else { return ClaudeDesktop.neverTakes(s.id) }   // Bypass stays refused (security)
        let approval = CodexApp.file("state_").flatMap {
            CodexApp.query($0, "SELECT approval_mode FROM threads WHERE id = ?", [s.id]).first?["approval_mode"] as? String
        }
        if approval == "never" {
            return "the session was made with approvals «never», so Codex could not ask there for what a task needs: write in it yourself, or name another session"
        }
        let reach = RoutingShadow.reach(s.id, probe)
        guard reach.reachable == "no" else { return nil }
        switch reach.state {
        case "loaded-elsewhere": return reach.why + ": close that program or wait until it ends, then ask again"
        case "no-codex": return "Codex is not installed: install the Codex app (it brings the codex command), then ask again"
        case "archived": return "it is archived: unarchive it in the Codex app (Archived threads), then ask again"
        default: return reach.why
        }
    }
}

extension Executors {
    /// Brings the session up for the owner, nothing sent: the Claude chat in Claude Desktop, the thread in the Codex app.
    static func show(_ s: AgentSession) {
        if s.kind == .codex { CodexApp.show(s.id); return }
        guard s.id.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil,
              let url = URL(string: "claude://code/continue?session=" + s.id) else { return }
        NSWorkspace.shared.open(url)
        Log.info("executor", "session shown", ["session": s.id])
    }
}
