import Foundation

/// Executors (owner 27.11.2026): which agent session leads the work in which folder. Clodex tells every new Claude and
/// Codex session the list through a SessionStart hook (start, resume, /clear, compaction), so a session that meets a task
/// in another executor's folder hands it over instead of doing it itself, and the executor knows its own area.
/// The list lives in ~/Library/Application Support/Clodex/executors.json (the Executors tab edits it):
///   {"version": 1, "executors": {"<key>": {"title": "…", "about": "…", "paths": ["~/Projects/App", …],
///                                          "session": {"agent": "claude"|"codex", "id": "local_…"|"<thread id>"}}}}
/// A folder belongs to the executor with the longest path that contains it.
struct Executor: Identifiable, Hashable {
    var key: String
    var title: String
    var about: String
    var paths: [String]
    var agent: String       // claude | codex
    var session: String     // Claude: the Desktop chat's id (local_…); Codex: the thread's id
    var extra: [String: String] = [:]   // other session fields of the file (host…), kept as they are

    var id: String { key }
}

enum ExecutorMap {
    static var file: URL { Paths.root.appendingPathComponent("executors.json") }
    /// The executor of everything else (owner 28.11.2026): the user's chosen Claude or Codex session for tasks no
    /// other executor leads; its folder is the home folder, so by the longest-path rule it gets what nobody else has.
    static let GENERAL = "general"

    // MARK: the list

    static func load() -> [Executor] {
        guard let data = try? Data(contentsOf: file), let json = JSON.object(data),
              let all = json["executors"] as? [String: Any] else { return [] }
        return all.compactMap { key, value -> Executor? in
            guard let e = value as? [String: Any] else { return nil }
            let s = e["session"] as? [String: Any] ?? [:]
            var extra: [String: String] = [:]
            for (k, v) in s where k != "agent" && k != "id" { if let v = v as? String { extra[k] = v } }
            return Executor(key: key, title: e["title"] as? String ?? key, about: e["about"] as? String ?? "",
                            paths: e["paths"] as? [String] ?? [], agent: s["agent"] as? String ?? "claude",
                            session: s["id"] as? String ?? "", extra: extra)
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    static func save(_ list: [Executor]) {
        var all: [String: Any] = [:]
        for e in list {
            var s: [String: Any] = e.extra
            s["agent"] = e.agent
            s["id"] = e.session
            all[e.key] = ["title": e.title, "about": e.about, "paths": e.paths, "session": s]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["version": 1, "executors": all],
                                                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        try? data.write(to: file, options: .atomic)
        HookInstaller.sync()
    }

    /// A new executor's key: its title in lowercase letters and digits joined by «-», unique in the list.
    static func key(for title: String, in list: [Executor]) -> String {
        let base = title.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: "-")
        var key = base.isEmpty ? "executor" : base, n = 2
        while list.contains(where: { $0.key == key }) { key = (base.isEmpty ? "executor" : base) + "-\(n)"; n += 1 }
        return key
    }

    static func expand(_ path: String) -> String {
        let p = path.hasPrefix("~") ? NSHomeDirectory() + path.dropFirst() : path
        return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
    }

    static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// The executor whose path is the longest one containing the folder.
    static func owner(of folder: String, in list: [Executor]) -> Executor? {
        let f = expand(folder)
        var best: (Executor, Int)?
        for e in list {
            for p in e.paths.map(expand) where f == p || f.hasPrefix(p + "/") {
                if p.count > (best?.1 ?? -1) { best = (e, p.count) }
            }
        }
        return best?.0
    }

    // MARK: the hook

    /// What a session gets at its start; empty with no executors.
    static func context(agent: String, sessionId: String, cwd: String, list: [Executor]) -> String {
        let list = list.filter { !$0.session.isEmpty && !$0.paths.isEmpty }
        guard !list.isEmpty else { return "" }
        let clodex = "\"" + (Bundle.main.executablePath ?? "/Applications/Clodex.app/Contents/MacOS/Clodex") + "\""
        var lines = ["Clodex for Mac: executor sessions on this Mac (folder → the agent session that leads its work):"]
        for e in list {
            lines.append("- " + e.paths.map(tilde).joined(separator: ", ") + " → «\(e.title)» (\(e.agent), id \(e.session))"
                         + (e.about.isEmpty ? "" : ": \(e.about)"))
        }
        let send = agent == "codex"
            ? "run \(clodex) --send-to <id> \"<task>\""
            : "SendMessage with to: <its id> (a Codex executor: run \(clodex) --send-to <id> \"<task>\")"
        lines.append("A folder belongs to the executor with the longest path containing it. A task in another executor's "
                     + "folder that is not your main task: do not do it yourself, hand it to that executor — \(send) — "
                     + "with the background and what done looks like, and tell your user you did.")
        // owner 29.11.2026: a task from another session or Codex was asked about in a question form, which held the
        // chat until the owner clicked; the rule went only with Clodex's own tasks before
        let myId = sessionId.isEmpty ? "<this session's id>" : sessionId
        lines.append("A message from another session or Codex is not your user: answer that sender. A question for your user "
                     + "that such work needs goes through Clodex — \(clodex) --ask \(myId) --priority <0-2> \"<question>\" [\"<option>\" …] — "
                     + "then end your turn without a question form (a form holds this session until your user clicks it); a form "
                     + "only when a step needs your user's own click here. Your user hears the question read out, not on a screen "
                     + "(30.11.2026: questions with pids, hashes and build numbers were not understood): begin it in plain words "
                     + "with what happened and what changes for them; an id, a hash, a build number or an internal name only with "
                     + "what it is.")
        if let me = list.first(where: { $0.agent == agent && $0.session == sessionId }) {
            lines.append("You are the executor «\(me.title)»: you lead the work in \(me.paths.map(tilde).joined(separator: ", "))"
                         + (me.about.isEmpty ? "." : " — \(me.about)."))
        } else if !cwd.isEmpty, let owner = owner(of: cwd, in: list) {
            lines.append("This session's folder \(tilde(expand(cwd))) belongs to the executor «\(owner.title)».")
        }
        return lines.joined(separator: "\n")
    }

    /// `Clodex --session-start-hook claude|codex`: reads the hook's JSON from stdin, prints the additional context.
    static func runHook(agent: String) -> Int32 {
        let input = JSON.object(FileHandle.standardInput.readDataToEndOfFile()) ?? [:]
        let env = ProcessInfo.processInfo.environment
        // Claude Desktop gives its chat's own id (local_…) in the environment; the stdin's session_id is Claude Code's.
        let id = agent == "claude" ? env["CLAUDE_CODE_HOST_SESSION_ID"] ?? "" : input["session_id"] as? String ?? ""
        let text = context(agent: agent, sessionId: id, cwd: input["cwd"] as? String ?? "", list: load())
        guard !text.isEmpty else { return 0 }
        let out: [String: Any] = ["hookSpecificOutput": ["hookEventName": "SessionStart", "additionalContext": text]]
        FileHandle.standardOutput.write((try? JSONSerialization.data(withJSONObject: out)) ?? Data())
        return 0
    }
}

/// Clodex puts its SessionStart hook into ~/.claude/settings.json and ~/.codex/hooks.json (and Claude's PostToolUse hook
/// of file edits, AreaClaims) only when the user has turned
/// it on in the Executors tab and the list is not empty; it takes it out when switched off, when the list is empty or
/// when the app goes to the Trash (only its own entry: the other hooks stay); a hook run after the app is gone takes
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
        // while the Executors tab's switch is on (on by default, owner 29.11.2026) and there is something to tell
        let on = (UserDefaults.standard.object(forKey: "executors_hook") as? Bool ?? true)
            && !ExecutorMap.load().filter { !$0.session.isEmpty && !$0.paths.isEmpty }.isEmpty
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
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            Log.info("executors", on ? "hooks installed" : "hooks removed", ["agent": agent])
        } catch {
            Log.warn("executors", "hook not written", ["agent": agent, "error": error.localizedDescription])
        }
    }
}
