import Foundation

/// Tasks for a Claude chat that cannot take a message now (owner 28.11.2026: «the reference executor chat is not open»):
/// kept in the database (table outbox) and sent once the chat is open, instead of being lost. Clodex opens the chat
/// itself with Claude Desktop's link claude://code/continue?session=<id> (owner 28.11.2026: «yes, I allow opening»;
/// Claude Desktop's window switches to that chat), then sends a few seconds later; tried again every 2 minutes. A
/// Codex thread always takes one (its task runs as «codex exec resume»).
enum Outbox {
    private static var opened: [String: Date] = [:]

    /// Opens the chat in Claude Desktop, at most once a minute each.
    static func open(_ id: String) {
        // one chat at a time: Claude Desktop's window shows one, a second link right after took the first one's place
        // (28.11.2026: of two opened together only the second took its message)
        guard id.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil,
              Date().timeIntervalSince(opened[id] ?? .distantPast) > 60,
              Date().timeIntervalSince(opened.values.max() ?? .distantPast) > 12 else { return }
        opened[id] = Date()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", "claude://code/continue?session=" + id]
        try? p.run()
        Log.info("outbox", "chat opened", ["session": id])
        // its agent starts in about two seconds
        for delay in [4.0, 10.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { deliver(); Questions.deliverKept() }
        }
    }

    /// Keeps the message for the session; what to tell the owner.
    static func keep(_ message: String, to s: AgentSession) -> String {
        Database.shared.run("INSERT INTO outbox (at, session, title, message) VALUES (?, ?, ?, ?)",
                            [Int64(Date().timeIntervalSince1970 * 1000), s.id, s.title, message])
        Log.info("outbox", "kept", ["session": s.id, "chars": message.count])
        Conversation.shared.note("→ \(s.title) · opening its chat")
        open(s.id)
        return "«\(s.title)»'s chat was closed: Clodex opens it in Claude Desktop and sends the task in a few seconds. Say so in a few words."
    }

    /// A delivery that cannot go for a reason the owner has to act on (owner 28.11.2026: «a notice with the reason»):
    /// told once per item and reason, never passed off as sent. A chat being opened is not such a reason.
    static func failed(_ key: String, title: String, what: String, why: String) {
        guard !why.hasPrefix("its chat was closed") else { return }
        var told = Set(UserDefaults.standard.stringArray(forKey: "delivery_failures_told") ?? [])
        let mark = key + "|" + String(why.prefix(80))
        guard told.insert(mark).inserted else { return }
        UserDefaults.standard.set(Array(told.suffix(200)), forKey: "delivery_failures_told")
        Log.info("outbox", "failure told", ["key": key, "why": why.prefix(120).description])
        Notices.shared.add("\(what) for «\(title)» was not delivered and waits: \(why)", cause: "A delivery that failed", priority: 2)
    }

    /// The kept messages again: each that goes now is noted in the dialog.
    static func deliver() {
        for row in Database.shared.query("SELECT id, session, title, message FROM outbox WHERE sent_at IS NULL ORDER BY id") {
            guard let id = row["id"] as? Int64, let session = row["session"] as? String, let message = row["message"] as? String,
                  let s = Executors.find(session) else { continue }
            guard s.open || s.kind == .codex else { open(s.id); continue }
            do { _ = try Executors.send(message, to: s, strongOnly: false) } catch {
                failed("outbox \(id)", title: s.title, what: "A task", why: "\(error)")
                continue
            }
            Database.shared.run("UPDATE outbox SET sent_at = ? WHERE id = ?", [Int64(Date().timeIntervalSince1970 * 1000), id])
            Log.info("outbox", "sent", ["session": session])
            Conversation.shared.note("→ \(row["title"] as? String ?? "") · sent")
        }
    }
}
