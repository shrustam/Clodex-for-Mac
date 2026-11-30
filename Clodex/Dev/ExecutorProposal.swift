import Foundation

/// An executor for a folder no executor leads, chosen at its first task (owner 29.11.2026: a list of projects made
/// ahead goes stale, so the sessions are looked at when the task comes, without the model). give_task for «general»
/// naming the task's folder holds the task once and offers the owner a choice: the Claude or Codex session most active
/// in that folder lately (its transcript's lines of the last ACTIVE_DAYS), or a new Codex session started there with
/// the task. Claude Desktop opens a new chat for a folder only as a draft its user sends (claude://code/new?folder=…)
/// and gives Clodex no id for it, so a new executor is a Codex thread (a Codex job: a thread the Codex app lists,
/// its id from the job's .thread file).
/// Only the owner's choice in a later request acts (the offer's request time, as TaskGate); no — the task goes on to
/// «general» and that folder is not offered again.
enum ExecutorProposal {
    static let ACTIVE_DAYS = 7.0
    static let DECLINED = "executor_declined_folders"

    struct Offer { let folder: String; let session: AgentSession?; let activity: Int; let codex: Bool; let at: Int64 }
    enum Decision { case none, ask(String), executor(Executor), codex(String) }

    /// The offer waiting for the owner's choice.
    nonisolated(unsafe) static var pending: Offer?

    /// The task's folder: a path, or a project's name matched to the folders the sessions work in now; the root of
    /// its repository; nil — not a project folder inside the home folder.
    static func folder(_ named: String) -> String? {
        let home = NSHomeDirectory()
        let given = ExecutorMap.expand(named.trimmingCharacters(in: .whitespacesAndNewlines))
        var isDir: ObjCBool = false
        var path: String?
        if given.hasPrefix("/"), FileManager.default.fileExists(atPath: given, isDirectory: &isDir), isDir.boolValue {
            path = given
        } else {
            let want = key((given as NSString).lastPathComponent)
            path = Executors.quickList().map { root($0.cwd) }.first { !want.isEmpty && key(($0 as NSString).lastPathComponent) == want }
        }
        guard let path, path.hasPrefix(home + "/"), !path.hasPrefix(home + "/Library") else { return nil }
        return root(path)
    }

    /// The nearest folder up from this one with .git or .hg in it (not above the home folder); itself when none.
    static func root(_ path: String) -> String {
        let home = NSHomeDirectory()
        var dir = ExecutorMap.expand(path)
        for cut in ["/.claude/worktrees/", "/.codex/worktrees/"] { if let r = dir.range(of: cut) { dir = String(dir[..<r.lowerBound]) } }
        var at = dir
        while at.hasPrefix(home + "/") {
            if [".git", ".hg"].contains(where: { FileManager.default.fileExists(atPath: at + "/" + $0) }) { return at }
            at = (at as NSString).deletingLastPathComponent
        }
        return dir
    }

    private static func key(_ name: String) -> String { name.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The session working in the folder (or below it) with the most lines in the last ACTIVE_DAYS, then the newest;
    /// a scheduled task's or a Bypass chat takes no tasks.
    static func busiest(in folder: String) -> (session: AgentSession, lines: Int)? {
        let since = Int64(Date().addingTimeInterval(-ACTIVE_DAYS * 86400).timeIntervalSince1970 * 1000)
        let candidates = Executors.quickList().filter { s in
            let cwd = ExecutorMap.expand(s.cwd)
            return (cwd == folder || cwd.hasPrefix(folder + "/")) && (s.kind == .codex || SessionState.Blocked.of(claude: s.id) == nil)
        }
        return candidates.map { s -> (AgentSession, Int) in
            let lines = Executors.transcript(s).map { SessionReader.parse(Executors.tail($0, bytes: 3_000_000), kind: s.kind) } ?? []
            return (s, lines.filter { $0.at >= since }.count)
        }.max { ($0.1, $0.0.updated) < ($1.1, $1.0.updated) }
    }

    /// What give_task does with a task for this folder: go on, ask the owner, or act on their choice.
    static func decide(folder named: String, choice: String, list: [Executor], dry: Bool = false) -> Decision {
        guard let folder = folder(named) else { return .none }
        if let owner = ExecutorMap.owner(of: folder, in: list.filter { !$0.session.isEmpty }), owner.key != ExecutorMap.GENERAL { return .none }
        if (UserDefaults.standard.stringArray(forKey: DECLINED) ?? []).contains(folder) { return .none }
        let now = DeleteGate.requestAt
        if !choice.isEmpty, let p = pending, p.folder == folder, p.at < now {
            pending = nil
            switch choice {
            case "session" where p.session != nil:
                let s = p.session!, name = (folder as NSString).lastPathComponent
                let e = Executor(key: ExecutorMap.key(for: name, in: list), title: name, about: "", paths: [ExecutorMap.tilde(folder)],
                                 agent: s.kind.rawValue, session: s.id)
                ExecutorMap.save(list + [e])
                Log.info("executors", "executor made for a folder", ["agent": e.agent, "session": s.id])
                Conversation.shared.note("＋ executor · \(name) · \(s.title)", session: s.id)
                return .executor(e)
            case "codex" where p.codex:
                return .codex(folder)
            default:
                UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: DECLINED) ?? []) + [folder], forKey: DECLINED)
                Log.info("executors", "executor declined for a folder")
                return .none
            }
        }
        let best = busiest(in: folder), codex = CodexJobs.binary != nil
        guard best != nil || codex else { return .none }
        let offer = Offer(folder: folder, session: best?.session, activity: best?.lines ?? 0, codex: codex, at: now)
        if !dry { pending = offer }
        return .ask(text(offer))
    }

    static func text(_ o: Offer) -> String {
        var choices: [String] = []
        if let s = o.session {
            choices.append("make «\(s.title)» (\(s.kind == .claude ? "Claude" : "Codex"), the session that worked most there lately) its executor — session")
        }
        if o.codex { choices.append("start a new Codex session there with this task as its executor — codex") }
        return "Not sent yet: no executor leads \(ExecutorMap.tilde(o.folder)). Offer the owner in a sentence: " + choices.joined(separator: "; or ")
            + ". Then call give_task again with new_executor as they chose; no — new_executor no, and the task goes to general."
    }

    /// A new Codex session in the folder with the task (the thread named after the owner's task, not the long text
    /// it goes with): it becomes the folder's executor once its thread is known.
    @MainActor static func startCodex(task: String, folder: String, name thread: String? = nil) -> String {
        let name = (folder as NSString).lastPathComponent
        let job = Brain.shared.codex.start(task: task, folder: folder, name: thread) { job, ok, last in Brain.shared.codexEnded(job, ok, last) }
        Conversation.shared.note("→ Codex · \(name) · job \(job)")
        func adopt(_ tries: Int) {
            if let thread = CodexJobs.thread(job) {
                var list = ExecutorMap.load()
                guard !list.contains(where: { $0.session == thread }) else { return }
                list.append(Executor(key: ExecutorMap.key(for: name, in: list), title: name, about: "", paths: [ExecutorMap.tilde(folder)],
                                     agent: "codex", session: thread))
                ExecutorMap.save(list)
                Log.info("executors", "new Codex executor", ["session": thread])
                Conversation.shared.note("＋ executor · \(name) · Codex")
            } else if tries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { adopt(tries - 1) }
            } else {
                Log.warn("executors", "new Codex executor: no thread id for the job", ["job": job])
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { adopt(45) }
        return "Started a new Codex session in \(ExecutorMap.tilde(folder)) with the task (job \(job)); it becomes that folder's executor."
    }
}
