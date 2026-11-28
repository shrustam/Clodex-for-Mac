import Foundation

/// Tasks for a Claude chat that cannot take a message now (owner 28.11.2026: «the reference executor chat is not open»):
/// kept in the database (table outbox) and sent by themselves once the chat is open, tried every 2 minutes, instead of
/// being lost. A Codex thread always takes one (its task runs as «codex exec resume»).
enum Outbox {
    /// Keeps the message for the session; what to tell the owner.
    static func keep(_ message: String, to s: AgentSession) -> String {
        Database.shared.run("INSERT INTO outbox (at, session, title, message) VALUES (?, ?, ?, ?)",
                            [Int64(Date().timeIntervalSince1970 * 1000), s.id, s.title, message])
        Log.info("outbox", "kept", ["session": s.id, "chars": message.count])
        Conversation.shared.note("→ \(s.title) · waits for its chat")
        return "Kept: «\(s.title)»'s chat is not open in Claude Desktop, so it cannot take a message now; Clodex sends it by itself as soon as the chat is open (opening it in Claude Desktop sends it at once). Say so in a few words."
    }

    /// The kept messages again: each that goes now is noted in the dialog.
    static func deliver() {
        for row in Database.shared.query("SELECT id, session, title, message FROM outbox WHERE sent_at IS NULL ORDER BY id") {
            guard let id = row["id"] as? Int64, let session = row["session"] as? String, let message = row["message"] as? String,
                  let s = Executors.find(session), s.open || s.kind == .codex else { continue }
            guard (try? Executors.send(message, to: s, strongOnly: false)) != nil else { continue }
            Database.shared.run("UPDATE outbox SET sent_at = ? WHERE id = ?", [Int64(Date().timeIntervalSince1970 * 1000), id])
            Log.info("outbox", "sent", ["session": session])
            Conversation.shared.note("→ \(row["title"] as? String ?? "") · sent")
        }
    }
}
