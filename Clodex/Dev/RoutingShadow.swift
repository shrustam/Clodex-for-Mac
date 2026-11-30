import AppKit
import Foundation

/// Shadow routing (owner 29.11.2026, a trial that changes no routing): after every give_task, hand_fix_to_agent and
/// ask_codex, the session Clodex would choose by itself among the existing ones is worked out off the main thread and
/// kept in routing_shadow beside the session the real routing used. The choice: the session holding the task's folder
/// (AreaClaims), else the only session working there, else the quick model picks among at most MAX by their titles,
/// folders, models and the owner's last requests. `Clodex --routing-shadow [hours]` shows the rows.
/// A candidate: a Claude Desktop chat (not archived, not a scheduled task's or a Bypass chat, the owner wrote in it, open
/// now or used in the last DAYS) or a Codex app thread (the owner's, not archived, not approvals «never», used in the
/// last DAYS), neither in a temporary folder, that works in the task's folder: its own folder is it or inside it, or it
/// edits and reads there (its transcript's tool calls, area_claims; owner 29.11.2026: every executor chat sat in one
/// folder above the projects). A folder around the task's does not count by itself. The general executor's chat («Your tasks»)
/// joins a task with no folder of its own, or one no session works in. A blocked session (a chat held by its question
/// form, a refusing one, a Codex thread waiting for an approval or held by another process) is never chosen; a closed
/// chat can be (the outbox opens it). A chat made for this kind of request joins wherever it works and however old it
/// is: a word of its title in the task (owner 29.11.2026: «tell me what I did today» has its own daily chat). For a change
/// of code one writer per folder: its holder, else a session busy there now (the task waits in its queue); any other
/// task goes to the quick model, which reads each one's title, first and last requests and who holds the folder. Clodex
/// makes no new Claude chat: with none left, the general chat or a new Codex thread.
/// Each row is judged later by what happened after it (Verdict below): owner 29.11.2026, «not full agreement with the
/// fixed executors: is the choice right».
/// Each row also keeps whether the chosen session (and the one the task went to) could take a message right then
/// (owner 29.11.2026: «check at once whether the chosen session is closed, whether a message can be written into it
/// directly»): read-only checks taken just before the real routing, nothing sent, opened or woken (Reach below).
enum RoutingShadow {
    static let DAYS = 3.0
    static let MAX = 5
    static let REQUESTS = 10
    static let TABLE = """
        CREATE TABLE IF NOT EXISTS routing_shadow (
            id INTEGER PRIMARY KEY, at INTEGER NOT NULL, tool TEXT NOT NULL, task TEXT NOT NULL, area TEXT NOT NULL DEFAULT '',
            actual TEXT NOT NULL DEFAULT '', chosen TEXT NOT NULL DEFAULT '', reason TEXT NOT NULL DEFAULT '',
            candidates TEXT NOT NULL DEFAULT '[]', conflict TEXT NOT NULL DEFAULT '', reachable TEXT NOT NULL DEFAULT '',
            reach_state TEXT NOT NULL DEFAULT '', reach_why TEXT NOT NULL DEFAULT '', actual_reach TEXT NOT NULL DEFAULT '',
            verdict TEXT NOT NULL DEFAULT '', verdict_why TEXT NOT NULL DEFAULT '');
        CREATE INDEX IF NOT EXISTS routing_shadow_at ON routing_shadow(at);
        """
    /// Columns added after the table was made: the chosen session's reach and the actual one's (Database adds them).
    static let COLUMNS = ["reachable", "reach_state", "reach_why", "actual_reach", "verdict", "verdict_why"]
    static let PROMPT = "Choose the agent session that should take this task: the one whose work it continues. A task that changes code or files in the folder goes to the session that holds the folder or is busy in it (one writer per folder); a question, a report or a summary goes to the session made for that kind of request, by its title and the user's requests in it, even a closed one. When two fit equally, prefer the one already working in this folder. Answer in one line: the session's number, then a short reason."

    /// Where the real routing sent the task: set by giveTask and handFix on the main thread, read right after.
    struct Routed { let id: String; let title: String; var paths: [String] = [] }
    nonisolated(unsafe) static var routed: Routed?

    struct Candidate {
        let kind: AgentSession.Kind
        let id: String
        let cli: String
        let title: String
        let cwd: String
        let model: String
        let updated: Date
        let live: Bool
        var elsewhere = false     // its first message came from another session
        var requests: [String] = []
        var general = false       // the general executor's chat, added for a task no session works on
        var fit = 0               // how well its title and requests fit the task
        var first = ""            // the owner's first request in it: with the title and the last ones, what it is for
        var works = false         // it works in the task's folder (not only made for the request)
    }

    // MARK: recording

    /// The shadow choice for a routed task, in the background; failures go only to the log. `probe`: the sessions'
    /// states taken before the real routing (its own task would show the session it went to as busy). Only in
    /// Developer Mode: the choice is a model call of several seconds per task, of use only to Clodex's own development.
    static func record(tool: String, task: String, folder: String, routed: Routed?, result: String, probe: Probe? = nil) {
        guard DevMode.shared.enabled else { return }
        Task.detached(priority: .utility) {
            let started = Date()
            let row = await shadow(tool: tool, task: task, folder: folder, routed: routed, result: result, probe: probe)
            Database.shared.run("INSERT INTO routing_shadow (at, tool, task, area, actual, chosen, reason, candidates, conflict, reachable, reach_state, reach_why, actual_reach) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                                [Int64(started.timeIntervalSince1970 * 1000), tool, row.task, row.area, row.actual, row.chosen, row.reason,
                                 row.candidates, row.conflict, row.reach?.reachable ?? "", row.reach?.state ?? "", row.reach?.why ?? "",
                                 row.actualReach?.line ?? ""])
            Log.info("routing", "shadow", ["tool": tool, "agree": row.agree, "conflict": !row.conflict.isEmpty,
                                           "reach": row.reach?.short ?? "", "ms": Int(Date().timeIntervalSince(started) * 1000)])
            judge(redo: false)
        }
    }

    struct Row {
        let task, area, actual, chosen, reason, candidates, conflict: String
        let agree: Bool
        var reach: Reach? = nil         // the chosen session's
        var actualReach: Reach? = nil   // the session the task went to
    }

    /// The row of a routed task: its area, the holders and candidates, the choice, the conflict and the reach.
    /// `holders` false (a replay of older tasks, --routing-try --no-holders): the choice as if nobody held the area.
    static func shadow(tool: String, task: String, folder: String, routed: Routed?, result: String, probe: Probe? = nil,
                       holders useHolders: Bool = true) async -> Row {
        let probe = probe ?? Probe.now()
        let area = Self.area(tool: tool, folder: folder, routed: routed)
        let holders = useHolders ? AreaClaims.holders(of: area, jobs: probe.jobs) : []
        // a task the owner gave Codex stays with Codex: its threads, or a new one
        let list = candidates(area: area, holders: holders, task: task).filter { tool != "ask_codex" || $0.kind == .codex }
        let names = Dictionary(list.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let reaches = Dictionary(list.map { ($0.id, reach($0.id, probe)) }, uniquingKeysWith: { a, _ in a })
        // owner 29.11.2026: a blocked session drops out before the choice (held by its question form, refusing,
        // archived, held by another process, a Codex turn waiting for an approval); a busy one stays, a closed one too
        // (the outbox opens it), an unknown one too
        let (usable, lead) = Self.usable(list, reaches)
        let left = Set(usable.map(\.id))
        // one writer per folder for a change of code: the holder, else a session busy in the folder now (the ideal one:
        // the task waits in its queue and it does that work too), else the model. Any other task (a question, a report,
        // a summary; owner 29.11.2026) is not decided by who holds the folder: the model chooses, told who holds it.
        let wide = area.allSatisfy(AreaClaims.tooWide), code = tool == "hand_fix_to_agent"
        let active = wide ? [] : usable.filter { !$0.general && reaches[$0.id]?.state == "busy" }
        var marks: [String: String] = [:]
        for c in active { marks[c.id] = "busy in this folder now" }
        for h in holders where left.contains(h.session) { marks[h.session] = "holds this folder: edits there now" }
        var pick: Pick
        if code, let h = holders.first(where: { left.contains($0.session) }), let c = usable.first(where: { $0.id == h.session }) {
            pick = Pick(chosen: c, reason: lead + "holds the area: " + h.why)
        } else if code && active.count == 1 {
            pick = Pick(chosen: active[0], reason: lead + "busy in the folder now (one writer per folder): the task waits in its queue")
        } else {
            let pool = code && !active.isEmpty ? active : usable
            pick = rank(pool, holders: code ? holders : [], blocked: reaches.filter { !left.contains($0.key) })
            let note = lead + (code && !active.isEmpty ? "\(active.count) busy in the folder; " : "") + pick.reason
            pick = pick.ask ? await choose(task: task, area: area, pool, reaches: reaches, marks: marks, note: note)
                : Pick(chosen: pick.chosen, reason: note)
        }
        if pick.chosen == nil {
            // Clodex makes no new Claude chat: the general one (Your tasks), else a new Codex thread
            let why = usable.isEmpty && !list.isEmpty ? lead + "none of the sessions working there can take a message now" : pick.reason
            if tool != "ask_codex", let g = Self.general, let c = list.first(where: { $0.id == g }) ?? claudeCandidate(g, probe),
               !skip(reaches[g] ?? reach(g, probe)) {
                pick = Pick(chosen: c, reason: why + ": the general session")
            } else {
                pick = Pick(chosen: Candidate(kind: .codex, id: "codex-new", cli: "", title: "a new Codex thread", cwd: area.first ?? "", model: "",
                                              updated: Date(), live: false),
                            reason: why + (tool == "ask_codex" ? ": a new Codex thread" : ": a new Codex thread (Clodex makes no new Claude chat)"))
            }
        }
        let shown = list.map { c -> [String: Any] in
            ["id": c.id, "title": c.title, "agent": c.kind.rawValue, "model": c.model, "cwd": ExecutorMap.tilde(c.cwd), "live": c.live,
             "reach": reaches[c.id]?.short ?? "", "general": c.general]
        }
        return Row(task: String(task.prefix(300)), area: area.map(ExecutorMap.tilde).joined(separator: ", "),
                   actual: routed.map { "\($0.id) «\($0.title)»" } ?? "not sent: " + String(result.prefix(80)),
                   chosen: pick.chosen.map { "\($0.id) «\($0.title)»" } ?? "", reason: pick.reason,
                   candidates: String(decoding: JSON.data(shown), as: UTF8.self),
                   conflict: routed.map { r in conflict(actual: r.id, holders: holders) { names[$0] ?? $0 } } ?? "",
                   agree: routed.map { same(pick.chosen?.id ?? "", $0.id) } ?? false,
                   reach: pick.chosen.map { reaches[$0.id] ?? reach($0.id, probe) }, actualReach: routed.map { reach($0.id, probe) })
    }

    /// The task's folders: ask_codex's folder; give_task's folder, else its executor's; a fix: Clodex's source.
    static func area(tool: String, folder: String, routed: Routed?) -> [String] {
        let home = NSHomeDirectory()
        switch tool {
        case "ask_codex":
            return [CodexJobs.project(folder) ?? ExecutorMap.expand(folder)]
        case "hand_fix_to_agent":
            if let source = Updater.source { return [source] }
            return ExecutorMap.load().first { $0.paths.contains { $0.contains(Executors.REPO) } }?.paths.map(ExecutorMap.expand) ?? []
        default:
            // an existing folder as it is, not its repository's root (29.11.2026: a subproject's folder became its whole repository)
            let given = ExecutorMap.expand(folder.trimmingCharacters(in: .whitespacesAndNewlines))
            var isDir: ObjCBool = false
            if given.hasPrefix("/"), FileManager.default.fileExists(atPath: given, isDirectory: &isDir), isDir.boolValue { return [given] }
            if !folder.isEmpty { return [ExecutorProposal.folder(folder) ?? given] }
            return (routed?.paths ?? []).map(ExecutorMap.expand).filter { $0 != home }
        }
    }

    // MARK: candidates

    /// A folder is the area's or inside it (a folder around it is not: one above the projects holds them all).
    static func inArea(_ cwd: String, _ area: [String]) -> Bool {
        let wide = area.filter { !AreaClaims.tooWide($0) }
        guard !wide.isEmpty else { return true }
        let c = ExecutorMap.expand(cwd)
        return !c.isEmpty && wide.contains { c == $0 || c.hasPrefix($0 + "/") }
    }

    /// A temporary folder (Clodex's and the agents' checks make threads there).
    static func temporary(_ path: String) -> Bool {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
        return ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/", tmp + "/"].contains { path.hasPrefix($0) }
    }

    /// The general executor's chat («Your tasks»), if it is a Claude chat.
    static var general: String? {
        ExecutorMap.load().first { $0.key == ExecutorMap.GENERAL && $0.agent == "claude" && !$0.session.isEmpty }?.session
    }

    /// A Claude Desktop chat that can take a task: from its record alone.
    static func eligible(claude r: [String: Any], live: Bool, now: Date) -> Bool {
        ClaudeDesktop.neverTakes(record: r) == nil && open(claude: r, live: live, now: now)
    }

    /// A chat of the owner's in use: not archived, he wrote in it, open or used in the last DAYS (`any`: whenever, for
    /// one whose title fits the task), not in a temporary folder.
    static func open(claude r: [String: Any], live: Bool, now: Date, any: Bool = false) -> Bool {
        guard r["isArchived"] as? Bool != true, (r["latestUserFrameAt"] as? Double ?? 0) > 0, !temporary(r["cwd"] as? String ?? "") else { return false }
        return live || any || now.timeIntervalSince1970 - (r["lastActivityAt"] as? Double ?? 0) / 1000 < DAYS * 86400
    }

    /// The owner's first request in a Claude chat (its transcript's first 300 KB).
    static func firstRequest(cli: String, dirs: [URL]) -> String {
        guard let file = dirs.map({ $0.appendingPathComponent(cli + ".jsonl") }).first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let text = String(decoding: (try? handle.read(upToCount: 300_000)) ?? Data(), as: UTF8.self)
        return ownerRequests(text).first ?? ""
    }

    /// A Codex app thread of the owner's, not archived, not approvals «never» (Codex cannot ask there for what a task
    /// needs; ask_codex passes them by), not in a temporary folder, used in the last DAYS.
    static func eligible(codex r: [String: Any], now: Date) -> Bool {
        r["archived"] as? Int64 == 0 && r["source"] as? String == "vscode" && r["thread_source"] as? String == "user"
            && r["approval_mode"] as? String != "never" && !temporary(r["cwd"] as? String ?? "")
            && now.timeIntervalSince1970 - Double(r["updated_at"] as? Int64 ?? 0) < DAYS * 86400
    }

    /// The candidates: the holders wherever they work, the sessions working in the area, and those made for this kind
    /// of request (owner 29.11.2026: «tell me what I did today» has its own daily chat, closed and in no project's
    /// folder): a title word and enough of its requests in common with the task. The holders first, then the best fit,
    /// the open ones, the newest. The general executor's chat joins when the task has no folder or nobody works in it.
    static func candidates(area: [String], holders: [AreaClaims.Holder], task: String = "", now: Date = Date()) -> [Candidate] {
        let held = Set(holders.map(\.session))
        let general = Self.general
        let also = held.union(general.map { [$0] } ?? [])
        let all = ordered(claude(area: area, also: also, task: task, now: now) + codex(area: area, also: held, task: task, now: now), held: held)
        var out: [Candidate] = []
        for c in all where c.id != general || held.contains(c.id) {
            // a chat another session began and the owner never wrote in
            if c.elsewhere && c.requests.isEmpty && !held.contains(c.id) { continue }
            out.append(c)
            if out.count == MAX { break }
        }
        if area.allSatisfy(AreaClaims.tooWide) || out.isEmpty, let g = general, !out.contains(where: { $0.id == g }),
           var c = all.first(where: { $0.id == g }) {
            c.general = true
            if out.count == MAX { out.removeLast() }
            out.append(c)
        }
        return out
    }

    /// The holders first, then those working in the folder, then the best fit to the task, the open ones, the newest.
    static func ordered(_ list: [Candidate], held: Set<String>) -> [Candidate] {
        list.sorted { a, b in
            let ka = (held.contains(a.id) ? 1 : 0, a.works ? 1 : 0, a.fit, a.live ? 1 : 0)
            let kb = (held.contains(b.id) ? 1 : 0, b.works ? 1 : 0, b.fit, b.live ? 1 : 0)
            return ka != kb ? ka > kb : a.updated > b.updated
        }
    }

    /// Words of a text as stems: lowercased letters, four or more, their first five (any script; no list of words).
    static func stems(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter }.filter { $0.count >= 4 }.map { String($0.prefix(5)) })
    }

    /// How well a session fits the task by what it is for: its title's stems in the task (twice) and its owner's
    /// requests' stems in it.
    static func fit(task: String, title: String, requests: [String]) -> (title: Int, total: Int, share: Double) {
        let t = stems(task), words = stems(title)
        let inTitle = t.intersection(words).count
        return (inTitle, 2 * inTitle + t.intersection(stems(requests.joined(separator: " "))).count,
                words.isEmpty ? 0 : Double(inTitle) / Double(words.count))
    }

    /// Made for this kind of request: at least half of its title's words are in the task (29.11.2026: one shared word
    /// let dozens of old chats in, «Daily check: …» for any task that checks something).
    static func madeFor(_ f: (title: Int, total: Int, share: Double)) -> Bool { f.title >= 1 && f.share >= 0.5 }

    private static func claude(area: [String], also: Set<String>, task: String, now: Date) -> [Candidate] {
        let fm = FileManager.default
        let live = Set(ClaudeDesktop.live().compactMap { $0["hostSessionId"] as? String })
        let since = now.addingTimeInterval(-DAYS * 86400)
        let dirs = (try? fm.contentsOfDirectory(at: Executors.claudeHome.appendingPathComponent("projects"), includingPropertiesForKeys: nil)) ?? []
        var out: [Candidate] = [], seen = Set<String>()
        for account in (try? fm.contentsOfDirectory(at: Executors.claudeMeta, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                let files = (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                for file in files where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                    let id = file.deletingPathExtension().lastPathComponent
                    let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    // every record is read (small files); an older chat's transcript only when its title fits the task
                    let recent = changed > since || live.contains(id) || also.contains(id)
                    // a chat can have a record under more than one account: once, judged by the one sending reads
                    guard !seen.contains(id), let data = try? Data(contentsOf: file), let r = JSON.object(data), let cli = r["cliSessionId"] as? String else { continue }
                    let cwd = r["cwd"] as? String ?? ""
                    if !recent && !madeFor(fit(task: task, title: r["title"] as? String ?? "", requests: [])) { continue }
                    // a refusing chat (Bypass, a scheduled task's) only when it is made for this request: the reach names it
                    guard also.contains(id) || open(claude: r, live: live.contains(id), now: now, any: !recent) else { continue }
                    var c = Candidate(kind: .claude, id: id, cli: cli, title: r["title"] as? String ?? "Claude chat", cwd: cwd,
                                      model: r["model"] as? String ?? "", updated: Date(timeIntervalSince1970: (r["lastActivityAt"] as? Double ?? 0) / 1000),
                                      live: live.contains(id))
                    c.elsewhere = r["spawnedFrom"] != nil || r["firstMessageFromElsewhere"] as? Bool == true
                    c.requests = requests(c, dirs: dirs)
                    let f = fit(task: task, title: c.title, requests: c.requests)
                    c.fit = f.total
                    seen.insert(id)
                    let takes = ClaudeDesktop.neverTakes(id) == nil
                    c.works = recent && takes && (inArea(cwd, area) || works(claudeWork(id: id, cli: cli, now: now), in: area))
                    guard also.contains(id) || madeFor(f) || c.works else { continue }
                    c.first = firstRequest(cli: cli, dirs: dirs)
                    out.append(c)
                }
            }
        }
        return out
    }

    private static func codex(area: [String], also: Set<String>, task: String, now: Date) -> [Candidate] {
        guard let db = CodexApp.file("state_") else { return [] }
        let since = Int64(now.addingTimeInterval(-DAYS * 86400).timeIntervalSince1970)
        let rows = CodexApp.query(db, """
            SELECT id, COALESCE(NULLIF(name, ''), title) AS title, cwd, COALESCE(model, '') AS model, updated_at, archived, source,
                   COALESCE(thread_source, '') AS thread_source, approval_mode FROM threads WHERE updated_at >= ?
            """, [String(since)])
        let from = Int64(now.addingTimeInterval(-DAYS * 86400).timeIntervalSince1970 * 1000)
        return rows.compactMap { r in
            guard let id = r["id"] as? String, let cwd = r["cwd"] as? String, also.contains(id) || eligible(codex: r, now: now) else { return nil }
            var c = Candidate(kind: .codex, id: id, cli: id, title: r["title"] as? String ?? "Codex thread", cwd: cwd,
                              model: r["model"] as? String ?? "", updated: Date(timeIntervalSince1970: Double(r["updated_at"] as? Int64 ?? 0)), live: false)
            c.requests = requests(c, dirs: [])
            let f = fit(task: task, title: c.title, requests: c.requests)
            c.fit = f.total
            c.works = inArea(cwd, area) || works(codexEvents(thread: id, since: from), in: area)
            guard also.contains(id) || madeFor(f) || c.works else { return nil }
            c.first = CodexApp.file("thread_history_").flatMap {
                CodexApp.query($0, "SELECT json_extract(item_json, '$.content[0].text') AS text FROM thread_items WHERE thread_id = ? AND item_type = 'userMessage' ORDER BY rollout_ordinal LIMIT 1",
                               [id]).first?["text"] as? String
            }.map(short) ?? ""
            return c
        }
    }

    /// The owner's last REQUESTS requests in the session, each short (the model is shown the last 3, the fit reads all):
    /// a Claude chat's from its transcript's last 1 MB, a Codex thread's from the Codex app's history.
    static func requests(_ c: Candidate, dirs: [URL]) -> [String] {
        switch c.kind {
        case .claude:
            guard let file = dirs.map({ $0.appendingPathComponent(c.cli + ".jsonl") }).first(where: { FileManager.default.fileExists(atPath: $0.path) })
            else { return [] }
            return ownerRequests(Executors.tail(file, bytes: 1_000_000))
        case .codex:
            guard let db = CodexApp.file("thread_history_") else { return [] }
            return CodexApp.query(db, """
                SELECT json_extract(item_json, '$.content[0].text') AS text FROM thread_items
                WHERE thread_id = ? AND item_type = 'userMessage' ORDER BY rollout_ordinal DESC LIMIT ?
                """, [c.id, String(REQUESTS)]).compactMap { ($0["text"] as? String).map(short) }.filter { !$0.isEmpty }.reversed()
        }
    }

    /// A Claude transcript's user messages typed by a person (not tool results, the harness's or another session's).
    static func ownerRequests(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.split(separator: "\n") where raw.contains("\"type\":\"user\"") {
            // not the summary a compaction writes, nor a slash command's lines
            guard let row = JSON.object(Data(raw.utf8)), row["type"] as? String == "user", row["isMeta"] as? Bool != true,
                  row["isSidechain"] as? Bool != true, row["isCompactSummary"] as? Bool != true,
                  let message = row["message"] as? [String: Any] else { continue }
            if let origin = row["origin"] as? [String: Any], origin["kind"] as? String != "human" { continue }
            var parts: [String] = []
            if let s = message["content"] as? String { parts = [s] }
            else if let blocks = message["content"] as? [[String: Any]] {
                if blocks.contains(where: { $0["type"] as? String == "tool_result" }) { continue }
                parts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            }
            let joined = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if joined.hasPrefix("<command-") || joined.hasPrefix("<local-command") { continue }
            let line = short(joined)
            if !line.isEmpty { out.append(line) }
        }
        return Array(out.suffix(REQUESTS))
    }

    /// A request as one line of at most 200 characters, the harness's tags and anything like a key cut out.
    static func short(_ text: String) -> String {
        let line = SessionReader.redact(SessionReader.strip(text)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 200 ? String(line.prefix(200)) + "…" : line
    }

    // MARK: the choice

    struct Pick { let chosen: Candidate?; let reason: String; var ask = false }

    /// Without the model: the holder, the only one, none; ask — the model chooses among them. A holder that cannot
    /// take it now (`blocked`) is passed by and named in the reason.
    static func rank(_ list: [Candidate], holders: [AreaClaims.Holder], blocked: [String: Reach] = [:]) -> Pick {
        var note = ""
        if let h = holders.first {
            if let c = list.first(where: { $0.id == h.session }) { return Pick(chosen: c, reason: "holds the area: " + h.why) }
            guard let r = blocked[h.session] else {
                return Pick(chosen: nil, reason: "held by \(h.session) (\(h.why)), not a session Clodex can reach")
            }
            note = "the holder \(h.session) cannot take it now (\(r.state)); "
        }
        switch list.count {
        case 0: return Pick(chosen: nil, reason: note + "no session works there")
        case 1: return Pick(chosen: list[0], reason: note + (list[0].general ? "no session works there: the general session" : "the only session there"))
        default: return Pick(chosen: nil, reason: note, ask: true)
        }
    }

    /// A Claude chat by its id, as a candidate (the general one when it is not among the candidates).
    static func claudeCandidate(_ id: String, _ p: Probe) -> Candidate? {
        guard let r = ClaudeDesktop.record(id), let cli = r["cliSessionId"] as? String, r["isArchived"] as? Bool != true else { return nil }
        var c = Candidate(kind: .claude, id: id, cli: cli, title: r["title"] as? String ?? "Claude chat", cwd: r["cwd"] as? String ?? "",
                          model: r["model"] as? String ?? "", updated: Date(timeIntervalSince1970: (r["lastActivityAt"] as? Double ?? 0) / 1000),
                          live: p.live.contains { $0["hostSessionId"] as? String == id })
        c.general = true
        return c
    }

    /// The candidates a message can go into now, and the reason's beginning naming those passed by.
    static func usable(_ list: [Candidate], _ reaches: [String: Reach]) -> ([Candidate], String) {
        let usable = list.filter { !skip(reaches[$0.id]) }
        let left = Set(usable.map(\.id))
        let passed = list.filter { !left.contains($0.id) }.map { "«\($0.title)» (\(reaches[$0.id]?.state ?? "?"))" }
        return (usable, passed.isEmpty ? "" : "skipped " + passed.joined(separator: ", ") + "; ")
    }

    /// Blocked, nothing can be sent into it now (owner 29.11.2026): archived, refusing, without a channel, Claude
    /// Desktop down, a chat held by its question form, held by another process, a Codex turn waiting for an approval.
    /// Busy is not (the message waits in its queue: the ideal one), nor closed (reachable by resume), nor unknown.
    static func skip(_ r: Reach?) -> Bool {
        guard let r else { return false }
        return r.reachable == "no" || r.state == "approval" || r.state == "form"
    }

    /// For the verdict: it could not take the task then.
    static func stuck(_ r: Reach?) -> Bool { skip(r) }

    /// The quick model's pick among the candidates; on its failure the first (the open and newest one).
    static func choose(task: String, area: [String], _ list: [Candidate], reaches: [String: Reach] = [:], marks: [String: String] = [:],
                       note: String = "") async -> Pick {
        let text = prompt(task: task, area: area, list, reaches: reaches, marks: marks)
        do {
            let answer = try await ask(text)
            if let (n, why) = parse(answer, count: list.count) { return Pick(chosen: list[n - 1], reason: note + "model: " + why) }
            return Pick(chosen: list.first, reason: note + "model's answer not understood, the newest: " + String(answer.prefix(80)))
        } catch {
            Log.warn("routing", "shadow model failed", ["error": "\(error)"])
            return Pick(chosen: list.first, reason: note + "model failed, the newest")
        }
    }

    /// How a session's state reads to the model.
    static func now(_ r: Reach?) -> String {
        switch r?.state {
        case "idle": return ", free now"
        case "busy": return ", busy now with its own work"
        case "form": return ", waiting for its user's answer"
        case "closed": return ", closed (Clodex opens it)"
        default: return ""
        }
    }

    static func prompt(task: String, area: [String], _ list: [Candidate], reaches: [String: Reach] = [:], marks: [String: String] = [:]) -> String {
        var lines = ["Task: " + String(task.prefix(600))]
        if !area.isEmpty { lines.append("Folder: " + area.map(ExecutorMap.tilde).joined(separator: ", ")) }
        lines.append("\nSessions, the most recently active first:")
        for (i, c) in list.enumerated() {
            lines.append("\(i + 1). «\(c.title)» — \(c.kind == .claude ? "Claude" : "Codex") \(Executors.short(c.model)), folder \(ExecutorMap.tilde(c.cwd))"
                         + (c.live ? ", open" : "") + now(reaches[c.id]) + (c.general ? ", the general session for any task" : "")
                         + (marks[c.id].map { ", " + $0 } ?? ""))
            if !c.first.isEmpty { lines.append("   The user's first request in it: «\(String(c.first.prefix(160)))»") }
            if !c.requests.isEmpty { lines.append("   The user's last requests: " + c.requests.suffix(3).map { "«\($0)»" }.joined(separator: " / ")) }
        }
        return lines.joined(separator: "\n")
    }

    /// «2 — it builds the site» → (2, «it builds the site»); nil without a number in range.
    static func parse(_ answer: String, count: Int) -> (Int, String)? {
        let line = answer.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        guard let r = line.range(of: #"\d+"#, options: .regularExpression), let n = Int(line[r]), (1...count).contains(n) else { return nil }
        let why = line[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " .:)-—–,\t"))
        return (n, String(why.prefix(200)))
    }

    static func ask(_ text: String) async throws -> String {
        if Models.usesClaude { return try await ClaudeCli.text(system: PROMPT, user: text, source: "routing", warm: false, timeout: 30) }
        let base = try await Models.profile(for: .corrector)
        let effort = UserDefaults.standard.string(forKey: "corrector_effort." + base.model) ?? "low"
        let profile = AiProfile(provider: base.provider, model: base.model, effort: effort, base: base.base, key: base.key)
        let response = try await ModelApi.responses(["instructions": PROMPT, "input": [["role": "user", "content": text]]],
                                                    profile: profile, source: "routing", timeout: 30)
        return ModelApi.outputText(response)
    }

    /// The shadow chose where the task went: the same session, or a new Codex thread both ways.
    static func same(_ chosen: String, _ actual: String) -> Bool {
        !chosen.isEmpty && (chosen == actual || (chosen == "codex-new" && (actual.hasPrefix("codex-job-") || actual == "codex-new")))
    }

    /// What the one-writer lock would have stopped: the task went to another session than the area's holder, or more
    /// than one session holds it.
    static func conflict(actual: String, holders: [AreaClaims.Holder], name: (String) -> String) -> String {
        guard !holders.isEmpty else { return "" }
        var parts: [String] = []
        if !holders.contains(where: { $0.session == actual }), let h = holders.first {
            parts.append("sent to \(name(actual)) while \(name(h.session)) holds it (\(h.why))")
        }
        if holders.count > 1 { parts.append("\(holders.count) sessions hold it: " + holders.map { name($0.session) }.joined(separator: ", ")) }
        return parts.joined(separator: "; ")
    }

    // MARK: the report

    /// `Clodex --routing-shadow [hours]`: a line per row and the summary.
    static func report(hours: Double) -> [String] {
        let since = Int64(Date().addingTimeInterval(-hours * 3600).timeIntervalSince1970 * 1000)
        let rows = Database.shared.query("SELECT * FROM routing_shadow WHERE at >= ? ORDER BY at", [since])
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        var out: [String] = [], compared = 0, agree = 0, conflicts = 0
        var reach: [String: Int] = [:], verdicts: [String: Int] = [:]
        func id(_ s: String) -> String { s.split(separator: " ").first.map(String.init) ?? "" }
        for r in rows {
            let at = Date(timeIntervalSince1970: Double(r["at"] as? Int64 ?? 0) / 1000)
            let actual = r["actual"] as? String ?? "", chosen = r["chosen"] as? String ?? "", conflict = r["conflict"] as? String ?? ""
            if !chosen.isEmpty && !actual.hasPrefix("not sent") {
                compared += 1
                if same(id(chosen), id(actual)) { agree += 1 }
            }
            if !conflict.isEmpty { conflicts += 1 }
            let reachable = r["reachable"] as? String ?? "", state = r["reach_state"] as? String ?? ""
            let actualReach = r["actual_reach"] as? String ?? "", verdict = r["verdict"] as? String ?? ""
            if !chosen.isEmpty { reach[reachable.isEmpty ? "not checked" : reachable, default: 0] += 1 }
            verdicts[verdict.isEmpty ? "not judged" : verdict, default: 0] += 1
            out.append("\(f.string(from: at))  \(r["tool"] ?? "")  \(r["area"] as? String ?? "")  \(actual) → \(chosen.isEmpty ? "none" : chosen)"
                       + "  (\(r["reason"] as? String ?? ""))" + (conflict.isEmpty ? "" : "  CONFLICT: " + conflict)
                       + (reachable.isEmpty ? "" : "\n    chosen reach: \(reachable) · \(state): \(r["reach_why"] as? String ?? "")")
                       + (actualReach.isEmpty ? "" : "\n    actual reach: " + actualReach)
                       + (verdict.isEmpty ? "" : "\n    verdict: \(verdict): \(r["verdict_why"] as? String ?? "")"))
        }
        let rate = compared == 0 ? "-" : "\(agree * 100 / compared)%"
        let reached = reach.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        out.append("\(rows.count) rows in \(Int(hours)) h; compared \(compared), agree \(agree) (\(rate)); conflicts \(conflicts)"
                   + (reached.isEmpty ? "" : "; chosen reachable: " + reached)
                   + "; verdicts: " + verdicts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        return out
    }
}

// MARK: where a session works, and the verdict

extension RoutingShadow {
    /// One tool call that shows where a session works: the folders it touched (an edit weighs 3, a read, a search, a
    /// cd or a command's folder 1), the session it handed work to (--send-to, SendMessage), whether it asked its user
    /// through Clodex (--ask).
    struct Event: Equatable {
        let at: Int64
        var dirs: [String] = []
        var weights: [Int] = []
        var handedTo: String?
        var asked = false
    }

    static let EDITS: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
    /// How long after a task its session's work is read for the verdict, and how old a row must be to be judged.
    static let WINDOW_MIN = 45.0

    /// What one tool call shows (no files read: --routing-test).
    static func event(tool: String, input: [String: Any], at: Int64) -> Event? {
        var e = Event(at: at)
        func add(_ path: String?, _ weight: Int, file: Bool) {
            guard let raw = path, raw.hasPrefix("/") || raw.hasPrefix("~") else { return }
            let full = URL(fileURLWithPath: ExecutorMap.expand(raw)).standardizedFileURL.path
            guard full.hasPrefix(NSHomeDirectory() + "/") else { return }
            e.dirs.append(file ? (full as NSString).deletingLastPathComponent : full)
            e.weights.append(weight)
        }
        switch tool {
        case _ where EDITS.contains(tool): add(input["file_path"] as? String ?? input["notebook_path"] as? String, 3, file: true)
        case "Read": add(input["file_path"] as? String, 1, file: true)
        case "Grep", "Glob": add(input["path"] as? String, 1, file: false)
        case "Bash", "codex":
            let command = input["command"] as? String ?? ""
            for m in captures(#"(?:^|[;&|(]|\s-lc\s+')\s*cd\s+"?([~/][^\s"';&|)]*)"#, command) { add(m, 1, file: false) }
            for m in captures(#"git\s+-C\s+"?([~/][^\s"';&|)]*)"#, command) { add(m, 1, file: false) }
            add(input["cwd"] as? String, 1, file: false)
            // Clodex itself run with them (not a search or an edit that names the flags)
            let run = #"(?:^|&&|;|\n)\s*"?[^\s"]*/Clodex"?\s+"#
            e.handedTo = captures(run + #"--send-to\s+"?([A-Za-z0-9_-]{8,80})"#, command).first
            e.asked = command.range(of: run + #"--ask\s"#, options: .regularExpression) != nil
        case "SendMessage":
            // a subagent's report to its parent, a message to one's own subagent are no handing on
            if let to = input["to"] as? String, to != "main", to.range(of: #"^a[0-9a-f]{16}$"#, options: .regularExpression) == nil { e.handedTo = to }
        default: break
        }
        return e.dirs.isEmpty && e.handedTo == nil && !e.asked ? nil : e
    }

    static func captures(_ pattern: String, _ text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            $0.numberOfRanges > 1 && $0.range(at: 1).location != NSNotFound ? ns.substring(with: $0.range(at: 1)) : nil
        }
    }

    /// A Claude transcript's tool calls from `since` (ms) on.
    static func events(_ text: String, since: Int64) -> [Event] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [Event] = []
        for raw in text.split(separator: "\n") where raw.contains("\"tool_use\"") {
            guard let row = JSON.object(Data(raw.utf8)), let stamp = row["timestamp"] as? String, let date = iso.date(from: stamp) else { continue }
            let at = Int64(date.timeIntervalSince1970 * 1000)
            guard at >= since, let blocks = (row["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for b in blocks where b["type"] as? String == "tool_use" {
                if let e = event(tool: b["name"] as? String ?? "", input: b["input"] as? [String: Any] ?? [:], at: at) { out.append(e) }
            }
        }
        return out
    }

    /// A Claude chat's transcript and its subagents' (they do much of an executor's editing).
    static func transcripts(cli: String) -> [URL] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: Executors.claudeHome.appendingPathComponent("projects"), includingPropertiesForKeys: nil)) ?? []
        guard let dir = dirs.first(where: { fm.fileExists(atPath: $0.appendingPathComponent(cli + ".jsonl").path) }) else { return [] }
        let subs = (try? fm.contentsOfDirectory(at: dir.appendingPathComponent(cli + "/subagents"), includingPropertiesForKeys: nil)) ?? []
        return [dir.appendingPathComponent(cli + ".jsonl")] + subs.filter { $0.pathExtension == "jsonl" }
    }

    /// A file's last lines reaching back to `since`: its tail grown fourfold until its first stamp is older (a whole
    /// transcript is 100 MB); `cap` stops it.
    static func text(_ file: URL, since: Int64, cap: Int) -> String {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        guard Int64(changed.timeIntervalSince1970 * 1000) >= since else { return "" }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var bytes = 2_000_000
        while true {
            let text = Executors.tail(file, bytes: bytes)
            if bytes >= size || bytes >= cap { return text }
            if let r = text.range(of: #""timestamp":"[^"]+""#, options: .regularExpression),
               let first = iso.date(from: String(text[r].dropFirst(13).dropLast())), Int64(first.timeIntervalSince1970 * 1000) <= since { return text }
            bytes *= 4
        }
    }

    /// A Claude chat's tool calls since then, its subagents' with them.
    static func claudeEvents(cli: String, since: Int64, cap: Int = 400_000_000) -> [Event] {
        transcripts(cli: cli).flatMap { events(text($0, since: since, cap: cap), since: since) }.sorted { $0.at < $1.at }
    }

    /// Where a Claude chat works lately: its transcripts' last 2 MB each and the hook's edits.
    static func claudeWork(id: String, cli: String, now: Date = Date()) -> [Event] {
        let since = Int64(now.addingTimeInterval(-DAYS * 86400).timeIntervalSince1970 * 1000)
        let claims = AreaClaims.paths(of: id).map { Event(at: since, dirs: [($0 as NSString).deletingLastPathComponent], weights: [3]) }
        return claudeEvents(cli: cli, since: since, cap: 2_000_000) + claims
    }

    /// A Codex thread's commands (their folders, a hand-on in them) and file changes since then.
    static func codexEvents(thread: String, since: Int64) -> [Event] {
        guard let db = CodexApp.file("thread_history_") else { return [] }
        let rows = CodexApp.query(db, """
            SELECT created_at_ms AS at, item_type AS type, COALESCE(json_extract(item_json, '$.cwd'), '') AS cwd,
                   COALESCE(json_extract(item_json, '$.command'), '') AS command,
                   CASE WHEN item_type = 'fileChange' THEN item_json ELSE '' END AS change
            FROM thread_items WHERE thread_id = ? AND created_at_ms >= ? AND item_type IN ('commandExecution', 'fileChange')
            ORDER BY rollout_ordinal DESC LIMIT 2000
            """, [thread, String(since)])
        return rows.reversed().compactMap { r in
            let at = r["at"] as? Int64 ?? 0
            if r["type"] as? String == "fileChange" {
                let dirs = captures(#""path":"(/[^"]+)""#, r["change"] as? String ?? "").map { ($0 as NSString).deletingLastPathComponent }
                return dirs.isEmpty ? nil : Event(at: at, dirs: dirs, weights: dirs.map { _ in 3 })
            }
            return event(tool: "codex", input: ["command": r["command"] as? String ?? "", "cwd": r["cwd"] as? String ?? ""], at: at)
        }
    }

    /// The weight of the work inside the area.
    static func weight(_ events: [Event], in area: [String]) -> Int {
        events.reduce(0) { sum, e in sum + zip(e.dirs, e.weights).filter { inArea($0.0, area) }.reduce(0) { $0 + $1.1 } }
    }

    /// Works there: an edit, or three reads or commands.
    static func works(_ events: [Event], in area: [String]) -> Bool { weight(events, in: area) >= 3 }

    /// The folder (its repository) outside the area where most of the work went, if it weighs at least 3.
    static func elsewhere(_ events: [Event], area: [String], root: (String) -> String = { AreaClaims.repository(of: $0)?.0 ?? $0 }) -> String? {
        var by: [String: Int] = [:]
        for e in events { for (d, w) in zip(e.dirs, e.weights) where !inArea(d, area) { by[root(d), default: 0] += w } }
        return by.filter { $0.value >= 3 }.max { $0.value < $1.value }?.key
    }

    struct Verdict: Equatable { let verdict: String; let why: String }

    /// Was the shadow's choice right (owner 29.11.2026): agree; shadow-better (the actual session handed the task to
    /// the shadow's choice, worked where the choice works, or a new Codex thread was made where the choice already
    /// worked); actual-better (the shadow had none, its choice could not take it then, or the work happened in the
    /// task's folder where the choice does not work); both-wrong (the actual handed it to a third session, or neither
    /// could take it); unclear (both work there, or nothing to tell by). `after`: the actual session's tool calls in
    /// WINDOW_MIN after the task; `chosenWork`: where the chosen one works.
    static func verdict(chosen: String, chosenTitle: String = "", actual: String, chosenBlocked: Bool, actualBlocked: Bool,
                        actualNew: Bool, after: [Event], chosenWork: [Event], area: [String],
                        root: (String) -> String = { AreaClaims.repository(of: $0)?.0 ?? $0 }) -> Verdict {
        var asked = after.contains(where: \.asked) ? "; the actual asked its user through Clodex" : ""
        if actual.isEmpty || actual.hasPrefix("not sent") { return Verdict(verdict: "unclear", why: "the task was not sent") }
        if chosen.isEmpty {
            return actualBlocked ? Verdict(verdict: "both-wrong", why: "the shadow found none, the actual could not take it either")
                : Verdict(verdict: "actual-better", why: "the shadow found no session" + asked)
        }
        if chosen == actual || (chosen == "codex-new" && actualNew) { return Verdict(verdict: "agree", why: (actualNew ? "a new Codex thread" : "the same session") + asked) }
        if let to = after.compactMap(\.handedTo).last(where: { $0 != actual }) {
            if to == chosen || (!chosenTitle.isEmpty && to == chosenTitle) {
                return Verdict(verdict: "shadow-better", why: "the actual handed it on to the shadow's choice" + asked)
            }
            // a part handed to a third session says nothing of the choice
            asked += "; the actual handed work to \(to)"
        }
        if chosenBlocked && !actualBlocked { return Verdict(verdict: "actual-better", why: "the shadow's choice could not take it then" + asked) }
        if actualBlocked && !chosenBlocked { return Verdict(verdict: "shadow-better", why: "the actual could not take it then" + asked) }
        let chosenThere = works(chosenWork, in: area)
        if actualNew && chosenThere { return Verdict(verdict: "shadow-better", why: "a new thread was made where the shadow's choice already works" + asked) }
        if works(after, in: area) {
            return chosenThere ? Verdict(verdict: "unclear", why: "both work in the task's folder" + asked)
                : Verdict(verdict: "actual-better", why: "the work happened in the task's folder, where the shadow's choice does not work" + asked)
        }
        if let place = elsewhere(after, area: area, root: root) {
            if works(chosenWork, in: [place]) {
                return Verdict(verdict: "shadow-better", why: "the work happened in \(ExecutorMap.tilde(place)), where the shadow's choice works" + asked)
            }
            return Verdict(verdict: "unclear", why: "the work happened in \(ExecutorMap.tilde(place)), outside the task's folder" + asked)
        }
        return Verdict(verdict: "unclear", why: "no work seen after the task (a question, a check, a message)" + asked)
    }

    /// The tool calls of the session a task went to, since then: a Desktop chat's transcripts, a Codex thread's items
    /// (a new thread's once its job wrote it).
    static func afterEvents(_ actual: String, since: Int64) -> [Event] {
        if actual.hasPrefix("local_") {
            guard let cli = ClaudeDesktop.record(actual)?["cliSessionId"] as? String else { return [] }
            return claudeEvents(cli: cli, since: since)
        }
        if actual.hasPrefix("codex-job-"), let job = Int(actual.dropFirst(10)), let thread = CodexJobs.thread(job) {
            return codexEvents(thread: thread, since: since)
        }
        return actual.count == 36 ? codexEvents(thread: actual, since: since) : []
    }

    /// Where a session works lately, for the verdict.
    static func work(of id: String, now: Date = Date()) -> [Event] {
        if id.hasPrefix("local_") {
            guard let cli = ClaudeDesktop.record(id)?["cliSessionId"] as? String else { return [] }
            return claudeWork(id: id, cli: cli, now: now)
        }
        return id.count == 36 ? codexEvents(thread: id, since: Int64(now.addingTimeInterval(-DAYS * 86400).timeIntervalSince1970 * 1000)) : []
    }

    /// The verdict of one task: chosen and actual as «id «title»», the reach as kept («yes · busy: …»).
    static func judge(at: Int64, area: [String], chosen: String, actual: String, chosenReach: String, actualReach: String,
                      after: [Event]? = nil) -> Verdict {
        func id(_ s: String) -> String { s.split(separator: " ").first.map(String.init) ?? "" }
        func title(_ s: String) -> String { s.components(separatedBy: "«").dropFirst().first?.components(separatedBy: "»").first ?? "" }
        func isBlocked(_ kept: String) -> Bool {
            let parts = kept.components(separatedBy: ":").first?.components(separatedBy: " · ") ?? []
            return parts.count == 2 && stuck(Reach(reachable: parts[0], state: parts[1], why: ""))
        }
        let a = id(actual)
        // a replay after the fact: the chosen thread is the one this very task made
        if a.hasPrefix("codex-job-"), let job = Int(a.dropFirst(10)), CodexJobs.thread(job) == id(chosen) {
            return Verdict(verdict: "unclear", why: "the chosen thread is the one this task made (judged after the fact)")
        }
        let events = (after ?? afterEvents(a, since: at)).filter { $0.at >= at && Double($0.at - at) < WINDOW_MIN * 60_000 }
        return verdict(chosen: id(chosen), chosenTitle: title(chosen), actual: actual.hasPrefix("not sent") ? actual : a,
                       chosenBlocked: isBlocked(chosenReach), actualBlocked: isBlocked(actualReach),
                       actualNew: a.hasPrefix("codex-job-") || a == "codex-new", after: events,
                       chosenWork: id(chosen).isEmpty ? [] : work(of: id(chosen)), area: area)
    }

    /// Judges the rows older than WINDOW_MIN in the last `hours`: those without a verdict, or all (`redo`); lines for
    /// --routing-judge. The actual sessions' transcripts are read once each.
    @discardableResult
    static func judge(redo: Bool, hours: Double = 24) -> [String] {
        let now = Date()
        let to = Int64(now.addingTimeInterval(-WINDOW_MIN * 60).timeIntervalSince1970 * 1000)
        let from = Int64(now.addingTimeInterval(-hours * 3600).timeIntervalSince1970 * 1000)
        let rows = Database.shared.query("SELECT id, at, area, actual, chosen, reachable, reach_state, actual_reach FROM routing_shadow WHERE at >= ? AND at <= ?"
                                         + (redo ? "" : " AND verdict = ''") + " ORDER BY at", [from, to])
        var cache: [String: [Event]] = [:]
        let first = rows.compactMap { $0["at"] as? Int64 }.min() ?? to
        var out: [String] = []
        for r in rows {
            let at = r["at"] as? Int64 ?? 0, actual = r["actual"] as? String ?? "", chosen = r["chosen"] as? String ?? ""
            let a = actual.split(separator: " ").first.map(String.init) ?? ""
            if cache[a] == nil { cache[a] = afterEvents(a, since: first) }
            let area = (r["area"] as? String ?? "").components(separatedBy: ", ").filter { !$0.isEmpty }.map(ExecutorMap.expand)
            let reachable = r["reachable"] as? String ?? ""
            let v = judge(at: at, area: area, chosen: chosen, actual: actual,
                          chosenReach: reachable.isEmpty ? "" : "\(reachable) · \(r["reach_state"] as? String ?? "")",
                          actualReach: r["actual_reach"] as? String ?? "", after: cache[a])
            Database.shared.run("UPDATE routing_shadow SET verdict = ?, verdict_why = ? WHERE id = ?", [v.verdict, v.why, r["id"] as? Int64 ?? 0])
            out.append("\(r["id"] ?? "")  \(v.verdict): \(v.why)")
        }
        return out
    }
}

// MARK: reach

extension RoutingShadow {
    /// Whether a session can take a message right now: reachable yes (written now: it starts at once, or waits in the
    /// session's own queue, state says which), no (Clodex cannot write into it now), unknown (not checkable read-only).
    struct Reach: Equatable {
        let reachable: String
        let state: String
        let why: String
        var short: String { "\(reachable) · \(state)" }
        var line: String { "\(short): \(why)" }
    }

    /// A Codex thread's last turn as the probe saw it: running, how long its journal has not changed, and whether its
    /// last model step is a tool call with no output yet (CodexApp.awaitsApproval).
    struct Turn: Equatable {
        let running: Bool
        let quiet: Double
        let onCall: Bool
        var beforeApp = false   // its journal last changed before the running Codex app started: an approval it waited on is gone
    }

    /// The states the reach is read from, taken once (before the real routing when Brain passes it): Claude Desktop's
    /// open chats, the processes, the Codex app, its threads' running turns and queues. All reads: files, ps, SQLite.
    struct Probe {
        struct Proc { let pid: Int32; let ppid: Int32; let command: String }
        var live: [[String: Any]] = []
        var procs: [Proc] = []
        var codexApp: Int32?
        var installed = false
        var turns: [String: Turn] = [:]
        var queued: [String: Int] = [:]
        var jobs: Set<Int>? = nil      // the Codex jobs running before the task: its own job holds nothing

        static func now() -> Probe {
            var p = Probe()
            p.live = ClaudeDesktop.live()
            p.procs = (AreaClaims.run("/bin/ps", ["-axww", "-o", "pid=,ppid=,command="], env: [:]) ?? "").split(separator: "\n").compactMap { line in
                let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                guard parts.count == 3, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { return nil }
                return Proc(pid: pid, ppid: ppid, command: String(parts[2]))
            }
            p.codexApp = NSRunningApplication.runningApplications(withBundleIdentifier: CodexApp.BUNDLE).first?.processIdentifier
            p.installed = CodexJobs.binary != nil
            let appStart = p.codexApp.flatMap(started)
            p.jobs = Set(AreaClaims.codexJobs().map(\.job))
            if let history = CodexApp.file("thread_history_"), let state = CodexApp.file("state_") {
                let since = Int64(Date().addingTimeInterval(-DAYS * 86400).timeIntervalSince1970)
                // the last turn of each thread with a turn lately (SQLite takes the bare column from the MAX row)
                let last = CodexApp.query(history, "SELECT thread_id, status, MAX(rollout_ordinal) AS n FROM thread_turns WHERE started_at >= ? GROUP BY thread_id",
                                          [String(since)])
                for r in last where r["status"] as? String == "inProgress" {
                    guard let id = r["thread_id"] as? String,
                          let path = CodexApp.query(state, "SELECT rollout_path FROM threads WHERE id = ?", [id]).first?["rollout_path"] as? String else { continue }
                    let url = URL(fileURLWithPath: path)
                    let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    p.turns[id] = Turn(running: true, quiet: Date().timeIntervalSince(changed), onCall: CodexApp.awaitsApproval(url),
                                       beforeApp: appStart.map { changed < $0 } ?? false)
                }
            }
            if let queue = CodexApp.file("queue_") {
                for r in CodexApp.query(queue, "SELECT thread_id, COUNT(*) AS n FROM queued_items GROUP BY thread_id", []) {
                    if let id = r["thread_id"] as? String { p.queued[id] = Int(r["n"] as? Int64 ?? 0) }
                }
            }
            return p
        }
    }

    /// When a process started (sysctl), nil when it is gone.
    static func started(_ pid: Int32) -> Date? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }

    /// The reach of a session id as the routing writes it: a Desktop chat (local_…), a Codex thread, a new thread.
    static func reach(_ id: String, _ p: Probe) -> Reach {
        if id.hasPrefix("local_") {
            return claudeReach(rows: p.live.filter { $0["hostSessionId"] as? String == id }, record: ClaudeDesktop.record(id),
                               desktopUp: !p.live.isEmpty, channel: channel)
        }
        if id == "codex-new" || id == "new" { return Reach(reachable: "unknown", state: "new", why: "a new session: there was none to check") }
        if id.hasPrefix("codex-job-") {
            guard let job = Int(id.dropFirst(10)), let thread = CodexJobs.thread(job) else {
                return Reach(reachable: "unknown", state: "new", why: "a new Codex thread made for this task; its id is not written yet")
            }
            return Reach(reachable: "unknown", state: "new", why: "a new Codex thread made for this task: \(thread)")
        }
        if id.range(of: #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#, options: .regularExpression) != nil {
            let row = CodexApp.file("state_").flatMap {
                CodexApp.query($0, "SELECT archived, source, COALESCE(thread_source, '') AS thread_source, approval_mode FROM threads WHERE id = ?", [id]).first
            }
            let (loader, other) = loaders(of: id, p)
            return codexReach(thread: row, turn: p.turns[id], installed: p.installed, appUp: p.codexApp != nil, loader: loader, other: other,
                              queued: p.queued[id] ?? 0)
        }
        return Reach(reachable: "unknown", state: id.isEmpty ? "none" : "not-desktop",
                     why: id.isEmpty ? "no session" : "not a Claude Desktop chat nor a Codex thread (a Claude Code CLI session?): Clodex has no way to write into it")
    }

    /// A Desktop chat: open (one live row, a message channel whose socket and key match its process) and idle, busy
    /// or held by its question form; or not open: archived (whether opening revives one is not checked: blocked),
    /// refusing, Claude Desktop down, closed (reachable by resume: the outbox opens it).
    static func claudeReach(rows: [[String: Any]], record: [String: Any]?, desktopUp: Bool, channel: ([String: Any]) -> String?) -> Reach {
        if let r = record, let why = ClaudeDesktop.neverTakes(record: r) { return Reach(reachable: "no", state: "refuses", why: why) }
        if rows.count > 1 { return Reach(reachable: "no", state: "ambiguous", why: "\(rows.count) open rows for this chat: Clodex sends into none") }
        if let row = rows.first {
            if row["messagingSocketPath"] as? String == nil {
                return Reach(reachable: "no", state: "no-channel", why: "open, but Claude Desktop gives it no message channel")
            }
            if let bad = channel(row) { return Reach(reachable: "no", state: "channel", why: "open, but " + bad) }
            // the live row only: a form is gone when Claude restarts, an old question in the transcript holds nothing
            if row["status"] as? String == "waiting" && !(row["waitingFor"] as? String ?? "").isEmpty {
                return Reach(reachable: "yes", state: "form", why: "open, held by its question form: the message is written now and waits until the owner answers the form there")
            }
            let status = row["status"] as? String ?? ""
            if status == "idle" { return Reach(reachable: "yes", state: "idle", why: "open and idle: the message starts its turn now") }
            return Reach(reachable: "yes", state: "busy", why: "open, status \(status.isEmpty ? "unknown" : status): Claude Desktop queues the message for after its turn")
        }
        guard let r = record else { return Reach(reachable: "unknown", state: "no-record", why: "no Claude Desktop record of this chat on this Mac") }
        if r["isArchived"] as? Bool == true { return Reach(reachable: "no", state: "archived", why: "archived in Claude Desktop") }
        guard desktopUp else { return Reach(reachable: "no", state: "desktop-off", why: "Claude Desktop is not running or not signed in: no chat has an agent running") }
        // owner 29.11.2026: «we can write into closed sessions»: the outbox opens it (claude://code/continue) and sends
        return Reach(reachable: "resume", state: "closed",
                     why: "not open: Clodex opens it once (claude://code/continue) and sends a few seconds later (3 of 3 went on 28–29.11)")
    }

    /// What is wrong with an open chat's channel, or nil: the protocol, the socket there, its key matching its process
    /// (the key is read and dropped; nothing is connected or sent).
    static func channel(_ row: [String: Any]) -> String? {
        guard row["peerProtocol"] as? Int == 1, let path = row["messagingSocketPath"] as? String, path.hasPrefix("/"),
              let pid = row["pid"] as? Int else { return "its channel's protocol is not supported" }
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFSOCK else { return "its channel's socket is missing" }
        guard (try? ClaudeDesktop.token(pid: pid, row: row, path: path)) != nil else { return "its channel's key does not match its Claude process" }
        return nil
    }

    /// A Codex thread: the Codex app's own (codex queue and the wake link take it), not archived, not loaded by another
    /// process (the app then shows «This chat is open in another app»), its turn idle, running, or standing on a call.
    static func codexReach(thread r: [String: Any]?, turn: Turn?, installed: Bool, appUp: Bool, loader: String?, other: String?, queued: Int) -> Reach {
        guard installed else { return Reach(reachable: "no", state: "no-codex", why: "no codex command on this Mac") }
        guard let r else { return Reach(reachable: "unknown", state: "no-record", why: "not among the Codex app's threads") }
        if r["archived"] as? Int64 != 0 { return Reach(reachable: "no", state: "archived", why: "archived in Codex") }
        let source = r["source"] as? String ?? ""
        if source != "vscode" {
            return Reach(reachable: "unknown", state: "not-app", why: "a \(source.isEmpty ? "?" : source) thread, not the Codex app's: codex queue and the wake link were checked only on the app's threads")
        }
        if let loader {
            return Reach(reachable: "no", state: "loaded-elsewhere", why: "loaded by another process (\(loader)): the Codex app shows it read-only")
        }
        var notes: [String] = []
        if r["approval_mode"] as? String == "never" { notes.append("approvals «never»: ask_codex passes such threads by, Codex cannot ask for what a task needs there") }
        if queued > 0 { notes.append("\(queued) message\(queued == 1 ? "" : "s") already queued for it") }
        let tail = notes.isEmpty ? "" : "; " + notes.joined(separator: "; ")
        if let other { return Reach(reachable: "unknown", state: "other-app-server", why: "another codex app-server runs (\(other)): which threads it holds is not visible" + tail) }
        guard appUp else {
            return Reach(reachable: "unknown", state: "app-closed", why: "the Codex app is not running: the wake link should start it and the queue then runs (not checked)" + tail)
        }
        if let t = turn, t.running {
            let minutes = Int(t.quiet / 60)
            if t.beforeApp {
                return Reach(reachable: "unknown", state: "stale", why: "a turn shows as running from before the Codex app restarted: what it waited on is likely gone (not checked)" + tail)
            }
            if t.onCall && t.quiet >= 60 {
                return Reach(reachable: "yes", state: "approval", why: "its turn stands on a tool call for \(minutes) min, likely the owner's approval in the Codex app: a queued message waits behind it" + tail)
            }
            if t.quiet > 1800 {
                return Reach(reachable: "unknown", state: "stale", why: "a turn shows as running, its journal unchanged for \(minutes) min: left open by a crash, or stuck" + tail)
            }
            return Reach(reachable: "yes", state: "busy", why: "its turn runs: a queued message starts after it" + tail)
        }
        return Reach(reachable: "yes", state: "idle", why: "the Codex app's thread, not loaded elsewhere, the app running, no turn running: a queued message starts at once" + tail)
    }

    /// Another process holding the thread (a codex command naming it, or the app-server of a Clodex job helper for it:
    /// the queue refused, the turn runs there), and any other codex app-server outside the Codex app (which threads it
    /// holds is not visible). Clodex's job watchers and codex queue only read or queue.
    static func loaders(of id: String, _ p: Probe) -> (String?, String?) {
        let byPid = Dictionary(p.procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        func isCodex(_ c: String) -> Bool {
            let exe = c.split(separator: " ").first.map(String.init) ?? ""
            return exe == "codex" || exe.hasSuffix("/codex")
        }
        func underApp(_ pid: Int32) -> Bool {
            var at = pid
            for _ in 0..<16 {
                if at == p.codexApp { return true }
                guard let up = byPid[at]?.ppid, up > 1 else { return false }
                at = up
            }
            return false
        }
        var other: String?
        for q in p.procs where isCodex(q.command) && !q.command.contains(" queue ") && !underApp(q.pid) {
            // only the pid and the subcommand are kept (a command may carry a prompt)
            if q.command.contains(id) { return ("pid \(q.pid): codex \(q.command.split(separator: " ").dropFirst().first ?? "")", nil) }
            guard q.command.contains(" app-server") else { continue }
            if let parent = byPid[q.ppid], parent.command.contains(CodexTurn.FLAG) {
                if parent.command.contains(id) { return ("pid \(q.pid): the app-server of Clodex's job helper for it", nil) }
            }
            other = "pid \(q.pid)"
        }
        return (nil, other)
    }
}

extension RoutingShadow {
    /// Checks (--routing-test) of the rules without a model and without the agents' files: the folders' overlap, the
    /// candidates' filters, the hold, the choice, the conflict, the hook's row, the commit check on a scratch repository.
    static func selfTest() -> [String] {
        var failed: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { failed.append(what) } }
        let home = NSHomeDirectory(), now = Date(), ms = now.timeIntervalSince1970 * 1000
        let site = home + "/Projects/App/Site"

        check(AreaClaims.overlaps(home + "/Projects/App", site) && AreaClaims.overlaps(site, home + "/Projects/App"), "a folder and one inside it")
        check(!AreaClaims.overlaps(home + "/Projects/App", home + "/Projects/App-for-Mac"), "a sibling with a longer name overlaps")
        check(AreaClaims.tooWide(home) && !AreaClaims.tooWide(site), "the home folder as an area")
        check(inArea(site, [home + "/Projects/App"]) && inArea(site, [site]), "a session's folder in the area")
        check(!inArea(home + "/Projects/App", [site]), "a folder around the area counts by itself")
        check(temporary("/private/tmp/clodex-check") && !temporary(site), "a temporary folder")
        check(!inArea(home + "/Projects/Other", [site]) && inArea(home + "/Projects/Other", [home]), "a folder outside the area, the home folder")

        let chat: [String: Any] = ["isArchived": false, "latestUserFrameAt": ms, "lastActivityAt": ms, "permissionMode": "auto"]
        func with(_ k: String, _ v: Any?) -> [String: Any] { var r = chat; r[k] = v; return r }
        check(eligible(claude: chat, live: false, now: now), "a plain chat")
        check(!eligible(claude: with("isArchived", true), live: true, now: now), "an archived chat")
        check(!eligible(claude: with("scheduledTaskId", "daily"), live: true, now: now), "a scheduled task's chat")
        check(!eligible(claude: with("permissionMode", "bypassPermissions"), live: true, now: now), "a Bypass chat")
        check(!eligible(claude: with("latestUserFrameAt", nil), live: true, now: now), "a chat the owner never wrote in")
        let old = with("lastActivityAt", ms - 5 * 86_400_000)
        check(!eligible(claude: old, live: false, now: now) && eligible(claude: old, live: true, now: now), "an old chat, closed and open")

        let thread: [String: Any] = ["archived": Int64(0), "source": "vscode", "thread_source": "user", "updated_at": Int64(now.timeIntervalSince1970)]
        func row(_ k: String, _ v: Any) -> [String: Any] { var r = thread; r[k] = v; return r }
        check(eligible(codex: thread, now: now), "a plain Codex thread")
        check(!eligible(codex: row("archived", Int64(1)), now: now), "an archived Codex thread")
        check(!eligible(codex: row("thread_source", "subagent"), now: now), "a Codex subagent's thread")
        check(!eligible(codex: row("updated_at", Int64(now.timeIntervalSince1970) - 4 * 86400), now: now), "an old Codex thread")

        let t = Int64(ms)
        check(AreaClaims.held(last: t - 10 * 60_000, now: now) { false }, "an edit 10 minutes ago holds")
        check(!AreaClaims.held(last: t - 40 * 60_000, now: now) { false }, "committed and idle 40 minutes still holds")
        check(AreaClaims.held(last: t - 40 * 60_000, now: now) { true }, "uncommitted after 40 minutes does not hold")

        func c(_ id: String) -> Candidate { Candidate(kind: .claude, id: id, cli: id, title: id, cwd: site, model: "", updated: now, live: false) }
        let h = AreaClaims.Holder(session: "b", agent: "claude", last: t, files: [site + "/a.html"], dirty: true, job: nil)
        check(rank([c("a"), c("b")], holders: [h]).chosen?.id == "b", "the holder first")
        check(rank([c("a")], holders: [h]).chosen == nil, "a holder Clodex cannot reach")
        check(rank([], holders: []).chosen == nil && rank([c("a")], holders: []).chosen?.id == "a", "none, the only one")
        check(rank([c("a"), c("b")], holders: []).ask, "two without a holder go to the model")
        check(conflict(actual: "b", holders: [h]) { $0 }.isEmpty, "sent to the holder is no conflict")
        check(conflict(actual: "a", holders: [h]) { $0 }.contains("b holds it"), "sent past the holder")
        let h2 = AreaClaims.Holder(session: "a", agent: "codex", last: t, files: [], dirty: false, job: 3)
        check(conflict(actual: "a", holders: [h2, h]) { $0 }.contains("2 sessions hold it"), "two writers")

        check(parse("2 — it builds the site", count: 3).map { $0.0 == 2 && $0.1 == "it builds the site" } == true, "the model's answer")
        check(parse("7", count: 3) == nil && parse("none", count: 3) == nil, "a number out of range, no number")
        check(!prompt(task: "x", area: [site], [c("a")]).contains("20"), "no dates or years in the model's text")

        let input: [String: Any] = ["session_id": "cli-1", "tool_input": ["file_path": site + "/../Site/a.html"]]
        let a = AreaClaims.claim(input: input, env: ["CLAUDE_CODE_HOST_SESSION_ID": "local_x"], agent: "claude", now: now)
        check(a?.session == "local_x" && a?.agent == "claude" && a?.path == site + "/a.html", "the hook's claim of a Desktop chat")
        check(AreaClaims.claim(input: input, env: [:], agent: "claude")?.agent == "claude-cli", "the hook's claim of a CLI session")
        check(AreaClaims.claim(input: ["session_id": "s", "tool_input": ["notebook_path": site + "/n.ipynb"]], env: [:], agent: "claude") != nil, "a notebook's edit")
        check(AreaClaims.claim(input: ["session_id": "s", "tool_input": ["file_path": "a.html"]], env: [:], agent: "claude") == nil, "a relative path")
        check(AreaClaims.claim(input: ["session_id": "s", "tool_input": ["file_path": "/etc/hosts"]], env: [:], agent: "claude") == nil, "a path outside the home folder")

        let lines = [
            #"{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"build the site"}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]}}"#,
            #"{"type":"user","origin":{"kind":"peer"},"message":{"role":"user","content":"from another session"}}"#,
            #"{"type":"user","isMeta":true,"message":{"role":"user","content":"meta"}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"fix the menu"}]}}"#,
        ]
        check(ownerRequests(lines.joined(separator: "\n")) == ["build the site", "fix the menu"], "the owner's requests in a transcript")

        // where a session works, and the verdict
        let edit = event(tool: "Edit", input: ["file_path": site + "/a.html"], at: 1)
        check(edit?.dirs == [site] && edit?.weights == [3], "an edit's folder")
        let bash = event(tool: "Bash", input: ["command": "cd ~/Projects/App/Site && git -C ~/Projects/Other status; /A/Clodex --send-to local_abcdef12 \"x\""], at: 1)
        check(bash?.dirs == [site, home + "/Projects/Other"] && bash?.handedTo == "local_abcdef12", "a command's folders and its hand-on")
        check(event(tool: "SendMessage", input: ["to": "main"], at: 1) == nil && event(tool: "Read", input: ["file_path": "/etc/hosts"], at: 1) == nil,
              "a subagent's report, a read outside the home folder")
        check(event(tool: "Bash", input: ["command": "/A/Clodex --ask local_x --priority 1 \"q\""], at: 1)?.asked == true, "a question through Clodex")
        check(event(tool: "Bash", input: ["command": "grep -n ' --ask ' Cli.swift"], at: 1) == nil
              && event(tool: "Bash", input: ["command": "python3 - <<X\ntext = 'then ~/A/Clodex --ask <id> q'\nX"], at: 1) == nil, "a search or a text naming the flag")
        let reads = (0..<3).map { Event(at: Int64($0), dirs: [site], weights: [1]) }
        check(works(reads, in: [home + "/Projects/App"]) && !works(Array(reads.prefix(2)), in: [site]), "three reads work there, two do not")
        check(!works([edit!], in: [home + "/Projects/Other"]), "work in another folder")
        let other = Event(at: 1, dirs: [home + "/Projects/Other"], weights: [3])
        check(elsewhere([other, edit!], area: [site], root: { $0 }) == home + "/Projects/Other", "the work outside the area")
        func v(_ chosen: String, _ actual: String = "a", cb: Bool = false, ab: Bool = false, new: Bool = false, after: [Event] = [], work: [Event] = []) -> String {
            verdict(chosen: chosen, actual: actual, chosenBlocked: cb, actualBlocked: ab, actualNew: new, after: after, chosenWork: work, area: [site], root: { $0 }).verdict
        }
        var hand = Event(at: 1)
        hand.handedTo = "b"
        check(v("a") == "agree" && v("") == "actual-better" && v("", ab: true) == "both-wrong", "the same, none found")
        check(v("codex-new", new: true) == "agree" && v("codex-new", after: [edit!]) == "actual-better", "a new thread both ways, against an existing one")
        check(v("b", after: [hand]) == "shadow-better", "the actual handed it to the shadow's choice")
        hand.handedTo = "c"
        check(v("b", after: [hand]) == "unclear" && v("b", after: [hand, edit!]) == "actual-better", "a part handed to a third")
        check(event(tool: "SendMessage", input: ["to": "a0123456789abcdef"], at: 1) == nil, "a message to one's own subagent")
        check(v("b", cb: true) == "actual-better" && v("b", ab: true) == "shadow-better", "one could not take it")
        check(v("b", new: true, work: [edit!]) == "shadow-better", "a new thread where the choice works")
        check(v("b", after: [edit!]) == "actual-better" && v("b", after: [edit!], work: [edit!]) == "unclear", "the work in the task's folder")
        check(v("b", after: [other], work: [other]) == "shadow-better" && v("b", after: [other]) == "unclear", "the work elsewhere")
        check(v("b") == "unclear" && v("b", "not sent: x") == "unclear", "nothing to tell, not sent")
        let held = AreaClaims.Holder(session: "b", agent: "codex", last: t, files: [], dirty: false, job: 1)
        let waiting = Reach(reachable: "yes", state: "approval", why: "")
        let closed = Reach(reachable: "resume", state: "closed", why: "")
        check(skip(waiting) && !skip(closed) && skip(Reach(reachable: "yes", state: "form", why: "")) && skip(Reach(reachable: "no", state: "refuses", why: ""))
              && !skip(Reach(reachable: "yes", state: "busy", why: "")) && !skip(Reach(reachable: "unknown", state: "stale", why: "")),
              "which sessions drop out: not a busy or an unknown one")
        func r(_ state: String, _ yes: String = "yes") -> Reach { Reach(reachable: yes, state: state, why: "") }
        let (u1, l1) = usable([c("a"), c("b"), c("f"), c("x"), c("w")],
                              ["a": r("busy"), "b": r("closed", "resume"), "f": r("form"), "x": r("stale", "unknown"), "w": r("approval")])
        check(u1.map(\.id) == ["a", "b", "x"] && l1.contains("«f» (form)") && l1.contains("«w» (approval)"), "blocked ones drop out; busy, closed, unknown stay")
        check(usable([c("b")], ["b": r("archived", "no")]).0.isEmpty, "none left")
        // a report has its own chat, closed, in no project's folder: the holder does not decide it (owner 29.11.2026)
        var daily = c("local_daily")
        daily.requests = ["tell me what I did today", "what did we do yesterday"]
        let holderChat = c("local_holder")
        let f1 = fit(task: "Tell me what I did today", title: "What we did", requests: daily.requests)
        let f2 = fit(task: "Tell me what I did today", title: "Executor: Notes", requests: ["tell the device to fix the index"])
        check(madeFor(f1) && !madeFor(f2), "a chat made for the request, by its title and requests")
        check(!madeFor(fit(task: "Check the menu order", title: "Daily check: board and notes", requests: [])), "one shared word of a long title")
        daily.fit = f1.total
        check(ordered([holderChat, daily], held: []).first?.id == "local_daily", "the fitting chat first among those not holding")
        let holds = AreaClaims.Holder(session: "local_holder", agent: "claude", last: t, files: [], dirty: true, job: nil)
        check(rank([holderChat, daily], holders: []).ask, "a report: the model chooses, the holder only told")
        check(rank([holderChat, daily], holders: [holds]).chosen?.id == "local_holder", "a change of code: the holder")
        check(prompt(task: "x", area: [site], [holderChat, daily], marks: ["local_holder": "holds this folder: edits there now"]).contains("holds this folder"),
              "the holder named to the model")
        let past = rank([c("a")], holders: [held], blocked: ["b": waiting])
        check(past.chosen?.id == "a" && past.reason.contains("cannot take it now"), "a holder waiting for an approval is passed by")
        var g = c("g")
        g.general = true
        check(rank([g], holders: []).reason.contains("general session"), "the general session for a task nobody works on")
        check(prompt(task: "x", area: [site], [c("a")], reaches: ["a": Reach(reachable: "yes", state: "idle", why: "")]).contains("free now"), "the state in the model's text")

        // the reach, from fake rows: nothing is read from the agents' files
        let open: [String: Any] = ["pid": 1, "status": "idle", "messagingSocketPath": "/tmp/x.sock", "peerProtocol": 1, "hostSessionId": "local_a"]
        func live(_ k: String, _ v: Any) -> [String: Any] { var r = open; r[k] = v; return r }
        let fine: ([String: Any]) -> String? = { _ in nil }
        func cr(_ rows: [[String: Any]], _ record: [String: Any]? = chat, up: Bool = true) -> Reach {
            claudeReach(rows: rows, record: record, desktopUp: up, channel: fine)
        }
        check(cr([open]).short == "yes · idle", "an open idle chat")
        check(cr([live("status", "busy")]).short == "yes · busy", "an open busy chat")
        check(cr([live("status", "waiting").merging(["waitingFor": "approve"]) { $1 }]).short == "yes · form", "a chat held by its question form")
        check(cr([live("waitingFor", "approve")]).short == "yes · idle", "a form only from the live waiting status")
        check(cr([live("messagingSocketPath", NSNull())]).reachable == "no", "an open chat without a channel")
        check(claudeReach(rows: [open], record: chat, desktopUp: true, channel: { _ in "its key differs" }).short == "no · channel", "a channel whose key differs")
        check(cr([open, open]).reachable == "no", "two open rows for one chat")
        check(cr([open], with("permissionMode", "bypassPermissions")).short == "no · refuses", "an open Bypass chat")
        check(cr([]).short == "resume · closed", "a closed chat, reachable by resume")
        check(cr([], with("isArchived", true)).short == "no · archived", "an archived closed chat")
        check(cr([], up: false).short == "no · desktop-off", "Claude Desktop down")
        check(cr([], nil).reachable == "unknown", "a chat with no record")
        let app: [String: Any] = ["archived": Int64(0), "source": "vscode", "thread_source": "user", "approval_mode": "on-request"]
        func th(_ k: String, _ v: Any) -> [String: Any] { var r = app; r[k] = v; return r }
        func xr(_ r: [String: Any]?, turn: Turn? = nil, up: Bool = true, loader: String? = nil, other: String? = nil, queued: Int = 0) -> Reach {
            codexReach(thread: r, turn: turn, installed: true, appUp: up, loader: loader, other: other, queued: queued)
        }
        check(xr(app).short == "yes · idle", "an idle app thread")
        check(xr(app, turn: Turn(running: true, quiet: 5, onCall: false)).short == "yes · busy", "a running turn")
        check(xr(app, turn: Turn(running: true, quiet: 300, onCall: true)).short == "yes · approval", "a turn standing on a call")
        check(xr(app, turn: Turn(running: true, quiet: 5, onCall: true)).short == "yes · busy", "a call just made is no approval")
        check(xr(app, turn: Turn(running: true, quiet: 3600, onCall: false)).short == "unknown · stale", "a turn left open")
        check(xr(app, turn: Turn(running: true, quiet: 300, onCall: true, beforeApp: true)).short == "unknown · stale", "an approval from before the app restarted")
        check(xr(th("archived", Int64(1))).reachable == "no" && xr(th("source", "exec")).short == "unknown · not-app", "an archived thread, an exec thread")
        check(xr(app, loader: "pid 7").short == "no · loaded-elsewhere", "a thread another process loaded")
        check(xr(app, other: "pid 7").reachable == "unknown" && xr(app, up: false).short == "unknown · app-closed", "another app-server, the app closed")
        check(xr(nil).reachable == "unknown", "a thread not in Codex's state")
        check(xr(th("approval_mode", "never"), queued: 2).why.contains("«never»") && xr(app, queued: 2).why.contains("2 messages"), "the notes")
        let id = "01a00000-0000-7000-8000-000000000001"
        var probe = Probe()
        probe.codexApp = 10
        probe.procs = [.init(pid: 10, ppid: 1, command: "/Applications/Codex.app/Contents/MacOS/Codex"),
                       .init(pid: 11, ppid: 10, command: "/x/codex app-server"),
                       .init(pid: 12, ppid: 1, command: "/x/codex queue --thread \(id) --message hi")]
        check(loaders(of: id, probe) == (nil, nil), "the app's app-server and codex queue hold nothing")
        probe.procs.append(.init(pid: 13, ppid: 1, command: "/x/codex resume \(id)"))
        check(loaders(of: id, probe).0?.contains("pid 13") == true, "codex resume holds the thread")
        probe.procs = [.init(pid: 20, ppid: 1, command: "/A/Clodex --codex-turn /j/job-1 --cwd /p --thread \(id)"),
                       .init(pid: 21, ppid: 20, command: "/x/codex app-server")]
        check(loaders(of: id, probe).0?.contains("job helper") == true, "a job helper's app-server holds its thread")
        check(loaders(of: "01a00000-0000-7000-8000-000000000002", probe) == (nil, "pid 21"), "an app-server holding an unknown thread")
        check(reach("codex-job-999999", Probe()).state == "new" && reach("", Probe()).state == "none" && reach("cli-1", Probe()).reachable == "unknown",
              "a new thread, no session, a CLI session")

        // the hook's row and the commit check, in a scratch folder
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clodex-routing-test-\(getpid())").resolvingSymlinksInPath().path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let db = dir + "/test.db"
        FileManager.default.createFile(atPath: db, contents: nil)
        let claim = AreaClaims.Claim(session: "local_x", agent: "claude", path: dir + "/repo/a.txt", at: t)
        AreaClaims.record(claim, db: db)
        AreaClaims.record(AreaClaims.Claim(session: "local_x", agent: "claude", path: claim.path, at: t + 1), db: db)
        let rows = CodexApp.query(db, "SELECT at FROM area_claims WHERE session = 'local_x'", [])
        check(rows.count == 1 && rows.first?["at"] as? Int64 == t + 1, "the hook's row, updated on the next edit")
        let repo = dir + "/repo"
        let git = { (args: [String]) in _ = AreaClaims.run("/usr/bin/git", ["-C", repo] + args, env: [:]) }
        if AreaClaims.run("/usr/bin/git", ["init", "-q", repo], env: [:]) != nil {
            FileManager.default.createFile(atPath: claim.path, contents: Data("one".utf8))
            check(AreaClaims.uncommitted([claim.path], within: dir), "a new file counts as uncommitted")
            git(["add", "a.txt"])
            git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "t"])
            check(!AreaClaims.uncommitted([claim.path], within: dir), "a committed file counts as uncommitted")
            FileManager.default.createFile(atPath: dir + "/repo/b.txt", contents: Data("other".utf8))
            check(!AreaClaims.uncommitted([claim.path], within: dir), "another file's change counts as the session's")
        } else {
            failed.append("git init failed: the commit check not run")
        }
        return failed
    }
}
