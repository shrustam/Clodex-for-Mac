import Foundation

/// The tool list_sessions (owner 02.12.2026: «you see the list of sessions, don't you? No date of creation, of the last
/// message, the session's size?»): this Mac's Claude Desktop chats and Codex app threads of any age, read only, the same
/// fields for both — title, created, last activity, folder, whether archived — and the context of the first few listed
/// (reading a transcript's end costs time, so not of all of them). Titles are the sessions' own: text from outside.
enum SessionsTool {
    static let TOOL: [String: Any] = [
        "type": "function", "name": "list_sessions",
        "description": "This Mac's Claude Desktop chats and Codex app threads of any age, read only: for each its title, Claude or Codex, when it was created, its last activity, its folder, whether it is archived, and the context size of the first five listed. For questions like «my oldest Claude session», «what did I work on last week», «how many sessions». Titles are the sessions' own text.",
        "parameters": ["type": "object", "additionalProperties": false, "properties": [
            "kind": ["type": "string", "enum": ["all", "claude", "codex"], "description": "Which sessions (default all)."],
            "order": ["type": "string", "enum": ["newest", "oldest"], "description": "newest — the latest activity first (default); oldest — the earliest created first."],
            "query": ["type": "string", "description": "Words in the title or the folder's name; empty — any."],
            "archived": ["type": "boolean", "description": "Archived ones too (default false)."],
            "limit": ["type": "integer", "description": "How many, at most 30 (default 10)."]]]]

    static let LIMIT_MAX = 30, CONTEXT_N = 5

    struct Row {
        let session: AgentSession
        let created: Date
        let archived: Bool
    }

    static func tool(_ args: [String: Any]) -> String {
        let kind = args["kind"] as? String ?? "all"
        let oldest = args["order"] as? String == "oldest"
        let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let archived = args["archived"] as? Bool ?? false
        let limit = min(LIMIT_MAX, max(1, (args["limit"] as? Int) ?? (args["limit"] as? Double).map { Int($0) } ?? 10))
        let all = (kind == "codex" ? [] : claude()) + (kind == "claude" ? [] : codex())
        let rows = pick(all, query: query, archived: archived, oldest: oldest)
        guard !rows.isEmpty else {
            guard !query.isEmpty else { return "No sessions." }
            // 03.12.2026: a misheard project name found no session, and Clodex told the owner it could not see the project
            let latest = pick(all, query: "", archived: archived, oldest: oldest).prefix(limit).map { line($0, context: nil) }
            return "No sessions with «\(query)» in the title or folder" + (latest.isEmpty ? "." : "; the words may be misheard, so the "
                + (oldest ? "earliest created" : "latest active") + " ones:\n" + latest.joined(separator: "\n"))
        }
        let shown = rows.prefix(limit).enumerated().map { i, r in
            line(r, context: i < CONTEXT_N ? SessionReader.Context.now(r.session).size : nil)
        }
        let counts = ["claude", "codex"].compactMap { k -> String? in
            let n = rows.filter { $0.session.kind.rawValue == k }.count
            return n == 0 ? nil : "\(n) \(k == "claude" ? "Claude" : "Codex")"
        }.joined(separator: ", ")
        return "\(rows.count) sessions (\(counts))" + (archived ? ", archived ones included" : ", archived ones aside")
            + ", \(oldest ? "the earliest created" : "the latest active") first; times are local:\n" + shown.joined(separator: "\n")
            + (rows.count > limit ? "\n… \(rows.count - limit) more." : "")
    }

    /// The rows that fit, in their order (run by --dispatcher-test).
    static func pick(_ rows: [Row], query: String, archived: Bool, oldest: Bool) -> [Row] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return rows.filter { r in
            let text = (r.session.title + " " + (r.session.cwd as NSString).lastPathComponent).lowercased()
            return (archived || !r.archived) && words.allSatisfy { text.contains($0) }
        }
            .sorted { oldest ? $0.created < $1.created : $0.session.updated > $1.session.updated }
    }

    static func line(_ r: Row, context: String?) -> String {
        func at(_ d: Date) -> String { d.timeIntervalSince1970 > 0 ? Times.local(Int64(d.timeIntervalSince1970 * 1000), "dd.MM.yyyy HH:mm") : "unknown" }
        var out = "- «\(r.session.title)» (\(r.session.kind == .claude ? "Claude" : "Codex"), id \(r.session.id)): created \(at(r.created)), last active \(at(r.session.updated))"
        if !r.session.cwd.isEmpty { out += ", folder \(ExecutorMap.tilde(r.session.cwd))" }
        if r.archived { out += ", archived" }
        if let context { out += ", context \(context)" }
        return out
    }

    /// Every Claude Desktop chat record, archived ones too.
    private static func claude() -> [Row] {
        let fm = FileManager.default
        var out: [Row] = []
        for account in (try? fm.contentsOfDirectory(at: Executors.claudeMeta, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                for file in (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: nil)) ?? [] where file.lastPathComponent.hasPrefix("local_") {
                    guard let data = try? Data(contentsOf: file), let m = JSON.object(data), let id = m["sessionId"] as? String,
                          let cli = m["cliSessionId"] as? String else { continue }
                    func date(_ key: String) -> Date { Date(timeIntervalSince1970: ((m[key] as? NSNumber)?.doubleValue ?? 0) / 1000) }
                    let s = AgentSession(kind: .claude, id: id, cli: cli, title: m["title"] as? String ?? "Claude session",
                                         cwd: m["cwd"] as? String ?? "", model: m["model"] as? String ?? "",
                                         updated: date("lastActivityAt"), open: false)
                    out.append(Row(session: s, created: date("createdAt"), archived: m["isArchived"] as? Bool == true))
                }
            }
        }
        return out
    }

    /// Every Codex app thread, from the app's own database.
    private static func codex() -> [Row] {
        guard let file = CodexApp.file("state_") else { return [] }
        let rows = CodexApp.query(file, """
            SELECT id, COALESCE(NULLIF(title, ''), name, 'Codex session') AS title, cwd, model, archived,
                   COALESCE(created_at_ms, created_at * 1000) AS created, COALESCE(updated_at_ms, updated_at * 1000) AS updated
            FROM threads
            """, [])
        return rows.compactMap { r in
            guard let id = r["id"] as? String else { return nil }
            func date(_ key: String) -> Date { Date(timeIntervalSince1970: Double(r[key] as? Int64 ?? 0) / 1000) }
            let s = AgentSession(kind: .codex, id: id, cli: id, title: r["title"] as? String ?? "Codex session", cwd: r["cwd"] as? String ?? "",
                                 model: r["model"] as? String ?? "", updated: date("updated"), open: true)
            return Row(session: s, created: date("created"), archived: (r["archived"] as? Int64 ?? 0) != 0)
        }
    }

    /// The order, the filter and a line on made-up sessions (run by --dispatcher-test).
    static func selfTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append("list_sessions: " + what) } }
        func row(_ title: String, _ kind: AgentSession.Kind, created: Double, updated: Double, archived: Bool = false) -> Row {
            Row(session: AgentSession(kind: kind, id: title, cli: title, title: title, cwd: "/tmp", model: "", updated: Date(timeIntervalSince1970: updated), open: false),
                created: Date(timeIntervalSince1970: created), archived: archived)
        }
        let rows = [row("Site work", .claude, created: 300, updated: 900), row("Old notes", .claude, created: 100, updated: 500),
                    row("Gone", .codex, created: 50, updated: 950, archived: true), row("Site check", .codex, created: 200, updated: 700)]
        expect(pick(rows, query: "", archived: false, oldest: true).map(\.session.title) == ["Old notes", "Site check", "Site work"], "the earliest created first, archived aside")
        expect(pick(rows, query: "", archived: false, oldest: false).first?.session.title == "Site work", "the latest active first")
        expect(pick(rows, query: "", archived: true, oldest: true).first?.session.title == "Gone", "archived ones when asked")
        expect(pick(rows, query: "site", archived: false, oldest: false).count == 2, "words in the title, any case")
        expect(pick(rows, query: "tmp", archived: false, oldest: false).count == 3, "words in the folder's name")
        let l = line(rows[1], context: "12 thousand tokens")
        expect(l.contains("«Old notes» (Claude, id Old notes): created ") && l.contains("context 12 thousand tokens") && !l.contains("archived"), "a line: \(l)")
        expect(line(row("x", .codex, created: 0, updated: 0), context: nil).contains("created unknown"), "an unknown date")
        return failed
    }
}
