import AppKit
import Foundation

/// Shadow routing (owner 29.11.2026, a trial that changes no routing): after every give_task, hand_fix_to_agent and
/// ask_codex, the session Clodex would choose by itself among the existing ones is worked out off the main thread and
/// kept in routing_shadow beside the session the real routing used. The choice: the session holding the task's folder
/// (AreaClaims), else the only session working there, else the quick model picks among at most MAX by their titles,
/// folders, models and the owner's last requests. `Clodex --routing-shadow [hours]` shows the rows.
/// A candidate: a Claude Desktop chat (not archived, not a scheduled task's or a Bypass chat, the owner wrote in it, open
/// now or used in the last DAYS) or a Codex app thread (the owner's, not archived, used in the last DAYS) whose folder
/// is the task's folder, inside it or around it.
/// Each row also keeps whether the chosen session (and the one the task went to) could take a message right then
/// (owner 29.11.2026: «check at once whether the chosen session is closed, whether a message can be written into it
/// directly»): read-only checks taken just before the real routing, nothing sent, opened or woken (Reach below).
enum RoutingShadow {
    static let DAYS = 3.0
    static let MAX = 5
    static let TABLE = """
        CREATE TABLE IF NOT EXISTS routing_shadow (
            id INTEGER PRIMARY KEY, at INTEGER NOT NULL, tool TEXT NOT NULL, task TEXT NOT NULL, area TEXT NOT NULL DEFAULT '',
            actual TEXT NOT NULL DEFAULT '', chosen TEXT NOT NULL DEFAULT '', reason TEXT NOT NULL DEFAULT '',
            candidates TEXT NOT NULL DEFAULT '[]', conflict TEXT NOT NULL DEFAULT '', reachable TEXT NOT NULL DEFAULT '',
            reach_state TEXT NOT NULL DEFAULT '', reach_why TEXT NOT NULL DEFAULT '', actual_reach TEXT NOT NULL DEFAULT '');
        CREATE INDEX IF NOT EXISTS routing_shadow_at ON routing_shadow(at);
        """
    /// Columns added after the table was made: the chosen session's reach and the actual one's (Database adds them).
    static let COLUMNS = ["reachable", "reach_state", "reach_why", "actual_reach"]
    static let PROMPT = "Choose the agent session that should take this task: the one whose work it continues. Answer in one line: the session's number, then a short reason."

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
    }

    // MARK: recording

    /// The shadow choice for a routed task, in the background; failures go only to the log. `probe`: the sessions'
    /// states taken before the real routing (its own task would show the session it went to as busy).
    static func record(tool: String, task: String, folder: String, routed: Routed?, result: String, probe: Probe? = nil) {
        Task.detached(priority: .utility) {
            let started = Date()
            let row = await shadow(tool: tool, task: task, folder: folder, routed: routed, result: result, probe: probe)
            Database.shared.run("INSERT INTO routing_shadow (at, tool, task, area, actual, chosen, reason, candidates, conflict, reachable, reach_state, reach_why, actual_reach) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                                [Int64(started.timeIntervalSince1970 * 1000), tool, row.task, row.area, row.actual, row.chosen, row.reason,
                                 row.candidates, row.conflict, row.reach?.reachable ?? "", row.reach?.state ?? "", row.reach?.why ?? "",
                                 row.actualReach?.line ?? ""])
            Log.info("routing", "shadow", ["tool": tool, "agree": row.agree, "conflict": !row.conflict.isEmpty,
                                           "reach": row.reach?.short ?? "", "ms": Int(Date().timeIntervalSince(started) * 1000)])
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
        let holders = useHolders ? AreaClaims.holders(of: area) : []
        let list = candidates(area: area, holders: holders)
        var pick = rank(list, holders: holders)
        if pick.ask { pick = await choose(task: task, area: area, list) }
        let names = Dictionary(list.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let reaches = Dictionary(list.map { ($0.id, reach($0.id, probe)) }, uniquingKeysWith: { a, _ in a })
        let shown = list.map { c -> [String: Any] in
            ["id": c.id, "title": c.title, "agent": c.kind.rawValue, "model": c.model, "cwd": ExecutorMap.tilde(c.cwd), "live": c.live,
             "reach": reaches[c.id]?.short ?? ""]
        }
        return Row(task: String(task.prefix(300)), area: area.map(ExecutorMap.tilde).joined(separator: ", "),
                   actual: routed.map { "\($0.id) «\($0.title)»" } ?? "not sent: " + String(result.prefix(80)),
                   chosen: pick.chosen.map { "\($0.id) «\($0.title)»" } ?? "", reason: pick.reason,
                   candidates: String(decoding: JSON.data(shown), as: UTF8.self),
                   conflict: routed.map { r in conflict(actual: r.id, holders: holders) { names[$0] ?? $0 } } ?? "",
                   agree: routed != nil && pick.chosen?.id == routed?.id,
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
            if !folder.isEmpty { return [ExecutorProposal.folder(folder) ?? ExecutorMap.expand(folder)] }
            return (routed?.paths ?? []).map(ExecutorMap.expand).filter { $0 != home }
        }
    }

    // MARK: candidates

    static func inArea(_ cwd: String, _ area: [String]) -> Bool {
        let wide = area.filter { !AreaClaims.tooWide($0) }
        guard !wide.isEmpty else { return true }
        let c = ExecutorMap.expand(cwd)
        return !c.isEmpty && wide.contains { AreaClaims.overlaps(c, $0) }
    }

    /// A Claude Desktop chat that can take a task: from its record alone.
    static func eligible(claude r: [String: Any], live: Bool, now: Date) -> Bool {
        guard r["isArchived"] as? Bool != true, ClaudeDesktop.neverTakes(record: r) == nil,
              (r["latestUserFrameAt"] as? Double ?? 0) > 0 else { return false }
        return live || now.timeIntervalSince1970 - (r["lastActivityAt"] as? Double ?? 0) / 1000 < DAYS * 86400
    }

    /// A Codex app thread of the owner's, not archived, used in the last DAYS.
    static func eligible(codex r: [String: Any], now: Date) -> Bool {
        r["archived"] as? Int64 == 0 && r["source"] as? String == "vscode" && r["thread_source"] as? String == "user"
            && now.timeIntervalSince1970 - Double(r["updated_at"] as? Int64 ?? 0) < DAYS * 86400
    }

    /// The candidates in the area (with the holders, wherever they work), the holders first, then the open ones, then
    /// the newest; the owner's last requests read for the first ones only.
    static func candidates(area: [String], holders: [AreaClaims.Holder], now: Date = Date()) -> [Candidate] {
        let held = Set(holders.map(\.session))
        var all = claude(area: area, also: held, now: now) + codex(area: area, also: held, now: now)
        all.sort { a, b in
            let ka = (held.contains(a.id) ? 1 : 0, a.live ? 1 : 0), kb = (held.contains(b.id) ? 1 : 0, b.live ? 1 : 0)
            return ka != kb ? ka > kb : a.updated > b.updated
        }
        var out: [Candidate] = []
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Executors.claudeHome.appendingPathComponent("projects"), includingPropertiesForKeys: nil)) ?? []
        for var c in all.prefix(MAX * 3) {
            c.requests = requests(c, dirs: dirs)
            // a chat another session began and the owner never wrote in
            if c.elsewhere && c.requests.isEmpty && !held.contains(c.id) { continue }
            out.append(c)
            if out.count == MAX { break }
        }
        return out
    }

    private static func claude(area: [String], also: Set<String>, now: Date) -> [Candidate] {
        let fm = FileManager.default
        let live = Set(ClaudeDesktop.live().compactMap { $0["hostSessionId"] as? String })
        let since = now.addingTimeInterval(-DAYS * 86400)
        var out: [Candidate] = []
        for account in (try? fm.contentsOfDirectory(at: Executors.claudeMeta, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                let files = (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                for file in files where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                    let id = file.deletingPathExtension().lastPathComponent
                    let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    // only records changed lately (or of an open chat, a holder) are read: a few of the thousands
                    guard changed > since || live.contains(id) || also.contains(id),
                          let data = try? Data(contentsOf: file), let r = JSON.object(data), let cli = r["cliSessionId"] as? String else { continue }
                    let cwd = r["cwd"] as? String ?? ""
                    guard also.contains(id) || (eligible(claude: r, live: live.contains(id), now: now) && inArea(cwd, area)) else { continue }
                    var c = Candidate(kind: .claude, id: id, cli: cli, title: r["title"] as? String ?? "Claude chat", cwd: cwd,
                                      model: r["model"] as? String ?? "", updated: Date(timeIntervalSince1970: (r["lastActivityAt"] as? Double ?? 0) / 1000),
                                      live: live.contains(id))
                    c.elsewhere = r["spawnedFrom"] != nil || r["firstMessageFromElsewhere"] as? Bool == true
                    out.append(c)
                }
            }
        }
        return out
    }

    private static func codex(area: [String], also: Set<String>, now: Date) -> [Candidate] {
        guard let db = CodexApp.file("state_") else { return [] }
        let since = Int64(now.addingTimeInterval(-DAYS * 86400).timeIntervalSince1970)
        let rows = CodexApp.query(db, """
            SELECT id, COALESCE(NULLIF(name, ''), title) AS title, cwd, COALESCE(model, '') AS model, updated_at, archived, source,
                   COALESCE(thread_source, '') AS thread_source FROM threads WHERE updated_at >= ?
            """, [String(since)])
        return rows.compactMap { r in
            guard let id = r["id"] as? String, let cwd = r["cwd"] as? String,
                  also.contains(id) || (eligible(codex: r, now: now) && inArea(cwd, area)) else { return nil }
            return Candidate(kind: .codex, id: id, cli: id, title: r["title"] as? String ?? "Codex thread", cwd: cwd,
                             model: r["model"] as? String ?? "", updated: Date(timeIntervalSince1970: Double(r["updated_at"] as? Int64 ?? 0)), live: false)
        }
    }

    /// The owner's last 3 requests in the session, each short: a Claude chat's from its transcript's last 400 KB, a
    /// Codex thread's from the Codex app's history.
    static func requests(_ c: Candidate, dirs: [URL]) -> [String] {
        switch c.kind {
        case .claude:
            guard let file = dirs.map({ $0.appendingPathComponent(c.cli + ".jsonl") }).first(where: { FileManager.default.fileExists(atPath: $0.path) })
            else { return [] }
            return ownerRequests(Executors.tail(file, bytes: 400_000))
        case .codex:
            guard let db = CodexApp.file("thread_history_") else { return [] }
            return CodexApp.query(db, """
                SELECT json_extract(item_json, '$.content[0].text') AS text FROM thread_items
                WHERE thread_id = ? AND item_type = 'userMessage' ORDER BY rollout_ordinal DESC LIMIT 3
                """, [c.id]).compactMap { ($0["text"] as? String).map(short) }.filter { !$0.isEmpty }.reversed()
        }
    }

    /// A Claude transcript's user messages typed by a person (not tool results, the harness's or another session's).
    static func ownerRequests(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.split(separator: "\n") where raw.contains("\"type\":\"user\"") {
            guard let row = JSON.object(Data(raw.utf8)), row["type"] as? String == "user", row["isMeta"] as? Bool != true,
                  row["isSidechain"] as? Bool != true, let message = row["message"] as? [String: Any] else { continue }
            if let origin = row["origin"] as? [String: Any], origin["kind"] as? String != "human" { continue }
            var parts: [String] = []
            if let s = message["content"] as? String { parts = [s] }
            else if let blocks = message["content"] as? [[String: Any]] {
                if blocks.contains(where: { $0["type"] as? String == "tool_result" }) { continue }
                parts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            }
            let line = short(parts.joined(separator: " "))
            if !line.isEmpty { out.append(line) }
        }
        return Array(out.suffix(3))
    }

    /// A request as one line of at most 200 characters, the harness's tags and anything like a key cut out.
    static func short(_ text: String) -> String {
        let line = SessionReader.redact(SessionReader.strip(text)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 200 ? String(line.prefix(200)) + "…" : line
    }

    // MARK: the choice

    struct Pick { let chosen: Candidate?; let reason: String; var ask = false }

    /// Without the model: the holder, the only one, none; ask — the model chooses among them.
    static func rank(_ list: [Candidate], holders: [AreaClaims.Holder]) -> Pick {
        if let h = holders.first {
            if let c = list.first(where: { $0.id == h.session }) { return Pick(chosen: c, reason: "holds the area: " + h.why) }
            return Pick(chosen: nil, reason: "held by \(h.session) (\(h.why)), not a session Clodex can reach")
        }
        switch list.count {
        case 0: return Pick(chosen: nil, reason: "no session works there")
        case 1: return Pick(chosen: list[0], reason: "the only session there")
        default: return Pick(chosen: nil, reason: "", ask: true)
        }
    }

    /// The quick model's pick among the candidates; on its failure the first (the open and newest one).
    static func choose(task: String, area: [String], _ list: [Candidate]) async -> Pick {
        let text = prompt(task: task, area: area, list)
        do {
            let answer = try await ask(text)
            if let (n, why) = parse(answer, count: list.count) { return Pick(chosen: list[n - 1], reason: "model: " + why) }
            return Pick(chosen: list.first, reason: "model's answer not understood, the newest: " + String(answer.prefix(80)))
        } catch {
            Log.warn("routing", "shadow model failed", ["error": "\(error)"])
            return Pick(chosen: list.first, reason: "model failed, the newest")
        }
    }

    static func prompt(task: String, area: [String], _ list: [Candidate]) -> String {
        var lines = ["Task: " + String(task.prefix(600))]
        if !area.isEmpty { lines.append("Folder: " + area.map(ExecutorMap.tilde).joined(separator: ", ")) }
        lines.append("\nSessions, the most recently active first:")
        for (i, c) in list.enumerated() {
            lines.append("\(i + 1). «\(c.title)» — \(c.kind == .claude ? "Claude" : "Codex") \(Executors.short(c.model)), folder \(ExecutorMap.tilde(c.cwd))"
                         + (c.live ? ", open" : ""))
            if !c.requests.isEmpty { lines.append("   The user's last requests: " + c.requests.map { "«\($0)»" }.joined(separator: " / ")) }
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
        var reach: [String: Int] = [:]
        func id(_ s: String) -> String { s.split(separator: " ").first.map(String.init) ?? "" }
        for r in rows {
            let at = Date(timeIntervalSince1970: Double(r["at"] as? Int64 ?? 0) / 1000)
            let actual = r["actual"] as? String ?? "", chosen = r["chosen"] as? String ?? "", conflict = r["conflict"] as? String ?? ""
            if !chosen.isEmpty && !actual.hasPrefix("not sent") {
                compared += 1
                if id(chosen) == id(actual) { agree += 1 }
            }
            if !conflict.isEmpty { conflicts += 1 }
            let reachable = r["reachable"] as? String ?? "", state = r["reach_state"] as? String ?? ""
            let actualReach = r["actual_reach"] as? String ?? ""
            if !chosen.isEmpty { reach[reachable.isEmpty ? "not checked" : reachable, default: 0] += 1 }
            out.append("\(f.string(from: at))  \(r["tool"] ?? "")  \(r["area"] as? String ?? "")  \(actual) → \(chosen.isEmpty ? "none" : chosen)"
                       + "  (\(r["reason"] as? String ?? ""))" + (conflict.isEmpty ? "" : "  CONFLICT: " + conflict)
                       + (reachable.isEmpty ? "" : "\n    chosen reach: \(reachable) · \(state): \(r["reach_why"] as? String ?? "")")
                       + (actualReach.isEmpty ? "" : "\n    actual reach: " + actualReach))
        }
        let rate = compared == 0 ? "-" : "\(agree * 100 / compared)%"
        let reached = reach.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        out.append("\(rows.count) rows in \(Int(hours)) h; compared \(compared), agree \(agree) (\(rate)); conflicts \(conflicts)"
                   + (reached.isEmpty ? "" : "; chosen reachable: " + reached))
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
    struct Turn: Equatable { let running: Bool; let quiet: Double; let onCall: Bool }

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
                    p.turns[id] = Turn(running: true, quiet: Date().timeIntervalSince(changed), onCall: CodexApp.awaitsApproval(url))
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

    /// The reach of a session id as the routing writes it: a Desktop chat (local_…), a Codex thread, a new thread.
    static func reach(_ id: String, _ p: Probe) -> Reach {
        if id.hasPrefix("local_") {
            return claudeReach(rows: p.live.filter { $0["hostSessionId"] as? String == id }, record: ClaudeDesktop.record(id),
                               desktopUp: !p.live.isEmpty, channel: channel)
        }
        if id == "codex-new" { return Reach(reachable: "unknown", state: "new", why: "a new Codex thread: there was none to check") }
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
    /// or held by its question form; or not open: archived, refusing, Claude Desktop down, closed (the outbox waits).
    static func claudeReach(rows: [[String: Any]], record: [String: Any]?, desktopUp: Bool, channel: ([String: Any]) -> String?) -> Reach {
        if let r = record, let why = ClaudeDesktop.neverTakes(record: r) { return Reach(reachable: "no", state: "refuses", why: why) }
        if rows.count > 1 { return Reach(reachable: "no", state: "ambiguous", why: "\(rows.count) open rows for this chat: Clodex sends into none") }
        if let row = rows.first {
            if row["messagingSocketPath"] as? String == nil {
                return Reach(reachable: "no", state: "no-channel", why: "open, but Claude Desktop gives it no message channel")
            }
            if let bad = channel(row) { return Reach(reachable: "no", state: "channel", why: "open, but " + bad) }
            if !(row["waitingFor"] as? String ?? "").isEmpty {
                return Reach(reachable: "yes", state: "form", why: "open, held by its question form: the message is written now and waits until the owner answers the form there")
            }
            let status = row["status"] as? String ?? ""
            if status == "idle" { return Reach(reachable: "yes", state: "idle", why: "open and idle: the message starts its turn now") }
            return Reach(reachable: "yes", state: "busy", why: "open, status \(status.isEmpty ? "unknown" : status): Claude Desktop queues the message for after its turn")
        }
        guard let r = record else { return Reach(reachable: "unknown", state: "no-record", why: "no Claude Desktop record of this chat on this Mac") }
        if r["isArchived"] as? Bool == true { return Reach(reachable: "no", state: "archived", why: "archived in Claude Desktop") }
        guard desktopUp else { return Reach(reachable: "no", state: "desktop-off", why: "Claude Desktop is not running or not signed in: no chat has an agent running") }
        return Reach(reachable: "no", state: "closed",
                     why: "not open: the task would wait in the outbox while Clodex opens the chat once (claude://code/continue) and sends a few seconds later")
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
        check(inArea(site, [home + "/Projects/App"]) && inArea(home + "/Projects/App", [site]) && inArea(site, [site]), "a session's folder in the area")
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

        // the reach, from fake rows: nothing is read from the agents' files
        let open: [String: Any] = ["pid": 1, "status": "idle", "messagingSocketPath": "/tmp/x.sock", "peerProtocol": 1, "hostSessionId": "local_a"]
        func live(_ k: String, _ v: Any) -> [String: Any] { var r = open; r[k] = v; return r }
        let fine: ([String: Any]) -> String? = { _ in nil }
        func cr(_ rows: [[String: Any]], _ record: [String: Any]? = chat, up: Bool = true) -> Reach {
            claudeReach(rows: rows, record: record, desktopUp: up, channel: fine)
        }
        check(cr([open]).short == "yes · idle", "an open idle chat")
        check(cr([live("status", "busy")]).short == "yes · busy", "an open busy chat")
        check(cr([live("waitingFor", "approve")]).short == "yes · form", "a chat held by its question form")
        check(cr([live("messagingSocketPath", NSNull())]).reachable == "no", "an open chat without a channel")
        check(claudeReach(rows: [open], record: chat, desktopUp: true, channel: { _ in "its key differs" }).short == "no · channel", "a channel whose key differs")
        check(cr([open, open]).reachable == "no", "two open rows for one chat")
        check(cr([open], with("permissionMode", "bypassPermissions")).short == "no · refuses", "an open Bypass chat")
        check(cr([]).short == "no · closed", "a closed chat")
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
