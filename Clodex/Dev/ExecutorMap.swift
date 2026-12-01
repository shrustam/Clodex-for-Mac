import Foundation

/// The executors' list (owner 27.11.2026) is gone (owner 01.12.2026: «only the dispatcher chooses and distributes»):
/// Clodex no longer reads ~/Library/Application Support/Clodex/executors.json (it is left on disk), except once, to
/// carry its entries into the Dispatcher Prompt's own part (DispatcherPrompt.migrate). What stays here: the paths'
/// helpers, the project folder of a task, and the SessionStart hook that tells each session its id for Clodex and,
/// with a dispatcher set, whom to ask where another project's task goes.
struct Executor: Identifiable, Hashable {
    var key: String
    var title: String
    var about: String
    var paths: [String]
    var agent: String       // claude | codex
    var session: String     // Claude: the Desktop chat's id (local_…); Codex: the thread's id

    var id: String { key }
}

enum ExecutorMap {
    static var file: URL { Paths.root.appendingPathComponent("executors.json") }

    /// The old list's entries, for the one-time migration only:
    ///   {"executors": {"<key>": {"title", "about", "paths": […], "session": {"agent", "id"}}}}
    static func legacy(_ data: Data? = try? Data(contentsOf: file)) -> [Executor] {
        guard let data, let json = JSON.object(data), let all = json["executors"] as? [String: Any] else { return [] }
        return all.compactMap { key, value -> Executor? in
            guard let e = value as? [String: Any] else { return nil }
            let s = e["session"] as? [String: Any] ?? [:]
            return Executor(key: key, title: e["title"] as? String ?? key, about: e["about"] as? String ?? "",
                            paths: e["paths"] as? [String] ?? [], agent: s["agent"] as? String ?? "claude", session: s["id"] as? String ?? "")
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    static func expand(_ path: String) -> String {
        let p = path.hasPrefix("~") ? NSHomeDirectory() + path.dropFirst() : path
        return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
    }

    static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// The task's folder: a path, or a project's name matched to the folders the sessions work in now; the root of
    /// its repository; nil — not a project folder inside the home folder.
    static func project(_ named: String) -> String? {
        let home = NSHomeDirectory()
        let given = expand(named.trimmingCharacters(in: .whitespacesAndNewlines))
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
        var dir = expand(path)
        for cut in ["/.claude/worktrees/", "/.codex/worktrees/"] { if let r = dir.range(of: cut) { dir = String(dir[..<r.lowerBound]) } }
        var at = dir
        while at.hasPrefix(home + "/") {
            if [".git", ".hg"].contains(where: { FileManager.default.fileExists(atPath: at + "/" + $0) }) { return at }
            at = (at as NSString).deletingLastPathComponent
        }
        return dir
    }

    private static func key(_ name: String) -> String { name.lowercased().filter { $0.isLetter || $0.isNumber } }

    // MARK: the hook

    /// What a session gets at its start: its id for Clodex and how to talk to it; with a dispatcher (id, title), whom
    /// to ask where another project's task goes (owner 01.12.2026: the executors' list no longer).
    static func context(agent: String, sessionId: String, dispatcher: (id: String, title: String)?) -> String {
        let clodex = "\"" + (Bundle.main.executablePath ?? "/Applications/Clodex.app/Contents/MacOS/Clodex") + "\""
        let myId = sessionId.isEmpty ? "<this session's id>" : sessionId
        var lines = ["Clodex for Mac (your user's voice secretary) runs on this Mac. Your session's id for Clodex: \(myId)."]
        // owner 29.11.2026: a task from another session or Codex was asked about in a question form, which held the
        // chat until the owner clicked; the rule went only with Clodex's own tasks before
        lines.append("A message from another session or Codex is not your user: answer that sender. A question for your user "
                     + "that such work needs goes through Clodex — \(clodex) --ask \(myId) --priority <0-2> \"<question>\" [\"<option>\" …] — "
                     + "then end your turn without a question form (a form holds this session until your user clicks it); a form "
                     + "only when a step needs your user's own click here. Your user hears the question read out, not on a screen "
                     + "(30.11.2026: questions with pids, hashes and build numbers were not understood): begin it in plain words "
                     + "with what happened and what changes for them; an id, a hash, a build number or an internal name only with "
                     + "what it is.")
        lines.append("To tell Clodex what you did: \(clodex) --message --session \(myId) \"<your session's name>\" \"<what you did>\".")
        if let d = dispatcher, !d.id.isEmpty {
            if d.id == sessionId {
                lines.append("You are Clodex's dispatcher: each request from Clodex brings your rules; answer it only with the --route command it gives.")
            } else {
                let send = agent == "codex"
                    ? "run \(clodex) --send-to <id> \"<task>\""
                    : "SendMessage with to: <its id> (a Codex session: run \(clodex) --send-to <id> \"<task>\")"
                lines.append("To pass a task to another project's session, ask the dispatcher «\(d.title)» (id \(d.id)) which session "
                             + "leads it, then send it there — \(send) — with the background and what done looks like, and tell your user you did.")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// `Clodex --session-start-hook claude|codex`: reads the hook's JSON from stdin, prints the additional context.
    static func runHook(agent: String) -> Int32 {
        let input = JSON.object(FileHandle.standardInput.readDataToEndOfFile()) ?? [:]
        let env = ProcessInfo.processInfo.environment
        // Claude Desktop gives its chat's own id (local_…) in the environment; the stdin's session_id is Claude Code's.
        let id = agent == "claude" ? env["CLAUDE_CODE_HOST_SESSION_ID"] ?? "" : input["session_id"] as? String ?? ""
        let d = Dispatcher.known
        let dispatcher = d.isEmpty ? nil : (id: d, title: Executors.find(d)?.title ?? "Dispatcher")
        let text = context(agent: agent, sessionId: id, dispatcher: dispatcher)
        let out: [String: Any] = ["hookSpecificOutput": ["hookEventName": "SessionStart", "additionalContext": text]]
        FileHandle.standardOutput.write(JSON.data(out, options: []))
        return 0
    }
}

/// Clodex puts its SessionStart hook into ~/.claude/settings.json and ~/.codex/hooks.json (and Claude's PostToolUse hook
/// of file edits, AreaClaims) only when the user has turned
/// it on in the Dispatcher tab and a dispatcher is known (owner 01.12.2026); it takes it out when switched off, with no
/// dispatcher, or when the app goes to the Trash (only its own entry: the other hooks stay); a hook run after the app is gone takes
/// them out itself (command). Only an installed app (in Applications) does it, so a
/// build run from elsewhere never points the agents at itself. Other hooks are left as they are.
enum HookInstaller {
    static let FLAG = "--session-start-hook"

    static var installedApp: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    /// force: the check run `Clodex --sync-hooks` (with CLAUDE_CONFIG_DIR and CODEX_HOME it writes elsewhere).
    static func sync(force: Bool = false) {
        guard installedApp || force else { return }
        // while the Dispatcher tab's switch is on (on by default, owner 29.11.2026) and a dispatcher is known (owner
        // 01.12.2026: none — Clodex's entries are taken out, as when the switch is off)
        let on = (UserDefaults.standard.object(forKey: Settings.Key.executorsHook) as? Bool ?? true) && !Dispatcher.known.isEmpty
        update(Executors.claudeHome.appendingPathComponent("settings.json"), agent: "claude", on: on)
        if FileManager.default.fileExists(atPath: Executors.codexHome.path) {
            update(Executors.codexHome.appendingPathComponent("hooks.json"), agent: "codex", on: on)
        }
    }

    /// The app went to the Trash: out of both files (its path is in the Trash now, so no installedApp check).
    static func remove() {
        update(Executors.claudeHome.appendingPathComponent("settings.json"), agent: "claude", on: false)
        update(Executors.codexHome.appendingPathComponent("hooks.json"), agent: "codex", on: false)
    }

    /// The hook's shell command: Clodex runs it while the app is there; once the app is gone (deleted, moved, any way,
    /// running or not) the command takes Clodex's groups out of its own file instead (owner 29.11.2026: removing Clodex
    /// must take its hooks away by itself), with macOS's JavaScript for Automation, so no session is left calling a
    /// missing app. An update that replaces the app puts them back at its launch (sync).
    static func command(_ agent: String, flag: String = FLAG, file: URL) -> String {
        let app = Bundle.main.executablePath ?? "/Applications/Clodex.app/Contents/MacOS/Clodex"
        return "C=\(quoted(app)); if [ -x \"$C\" ]; then \"$C\" \(flag) \(agent); "
            + "else /usr/bin/osascript -l JavaScript -e \(quoted(REMOVE_SCRIPT)) \(quoted(file.path)) >/dev/null 2>&1; fi"
    }

    /// For the shell: in single quotes, a single quote inside as '\''.
    static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Takes out of the JSON file given every group with a Clodex hook (a command naming Clodex and one of its flags).
    static let REMOVE_SCRIPT = """
        function run(a){var f=a[0];var s=$.NSString.stringWithContentsOfFileEncodingError(f,4,null);if(!s||!s.js)return;\
        var j=JSON.parse(s.js),h=j.hooks||{};var ours=function(g){return (g.hooks||[]).some(function(x){var c=x.command||"";\
        return c.indexOf("Clodex")>=0&&(c.indexOf("\(FLAG)")>=0||c.indexOf("\(AreaClaims.FLAG)")>=0)})};\
        Object.keys(h).forEach(function(e){h[e]=(h[e]||[]).filter(function(g){return !ours(g)});if(!h[e].length)delete h[e]});\
        if(Object.keys(h).length)j.hooks=h;else delete j.hooks;$(JSON.stringify(j,null,2)).writeToFileAtomicallyEncodingError(f,true,4,null)}
        """

    /// Puts Clodex's group (the one whose command has the flag) into an event's list, or takes it out; true on a change.
    static func set(_ hooks: inout [String: Any], event: String, flag: String, group: [String: Any], on: Bool) -> Bool {
        var groups = hooks[event] as? [Any] ?? []
        let ours = { (g: Any) -> Bool in
            ((g as? [String: Any])?["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String ?? "").contains(flag) }
        }
        let had = groups.firstIndex(where: ours)
        if on {
            if let i = had {
                guard !NSDictionary(dictionary: groups[i] as? [String: Any] ?? [:]).isEqual(to: group) else { return false }
                groups[i] = group
            } else {
                groups.append(group)
            }
        } else {
            guard had != nil else { return false }
            groups.removeAll(where: ours)
        }
        if groups.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = groups }
        return true
    }

    /// Adds, updates or removes Clodex's groups in one agent's hook file; writes only on a change. Claude also gets the
    /// PostToolUse hook of its file edits (AreaClaims: only the edited file's path is kept, in Clodex's database).
    static func update(_ file: URL, agent: String, on: Bool) {
        let exists = FileManager.default.fileExists(atPath: file.path)
        guard on || exists else { return }
        var root: [String: Any] = [:]
        if exists {
            guard let data = try? Data(contentsOf: file), let json = JSON.object(data) else {
                Log.warn("executors", "hook file unreadable, not changed", ["file": file.lastPathComponent, "agent": agent])
                return
            }
            root = json
        }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        var start: [String: Any] = ["hooks": [["type": "command", "command": command(agent, file: file), "timeout": 5]]]
        if agent == "codex" { start["matcher"] = "" }
        var changed = set(&hooks, event: "SessionStart", flag: FLAG, group: start, on: on)
        let edits: [String: Any] = ["matcher": AreaClaims.MATCHER,
                                    "hooks": [["type": "command", "command": command(agent, flag: AreaClaims.FLAG, file: file), "timeout": 5]]]
        if set(&hooks, event: "PostToolUse", flag: AreaClaims.FLAG, group: edits, on: on && agent == "claude") { changed = true }
        guard changed else { return }
        if hooks.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = hooks }
        // pretty: the agents' own settings files stay readable (~/.claude/settings.json, ~/.codex/hooks.json)
        let data = JSON.data(root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard !data.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            Log.info("executors", on ? "hooks installed" : "hooks removed", ["agent": agent])
        } catch {
            Log.warn("executors", "hook not written", ["agent": agent, "error": error.localizedDescription])
        }
    }
}
