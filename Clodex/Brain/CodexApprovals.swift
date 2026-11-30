import Foundation

/// The owner's own Codex chats waiting for a permission (owner 30.11.2026: «watch my own Codex sessions too»): a thread of
/// the Codex app whose turn stands on a call asking to run outside the sandbox becomes an open question, as a task
/// Clodex handed over does (CodexTurn) and a Claude chat does (ClaudeForms); Clodex opens the thread when it puts the
/// question, and the question closes by itself once the turn goes on. Only such calls count: a plain call standing
/// still may be a long command, and these chats are the owner's own.
final class CodexApprovals {
    static let shared = CodexApprovals()
    /// Threads looked at: changed in the last hours.
    static let RECENT_S: TimeInterval = 6 * 3600

    /// Main thread only. The threads a question was made for.
    private var asked: Set<String> = []
    /// A rollout's state by its path and size: looked at again only when it changed.
    private var seen: [String: (size: UInt64, pending: Bool)] = [:]
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.look() }
    }

    private var loaded = false

    private func look() {
        // after a restart: the questions this watcher made, still open, are its own to settle
        if !loaded {
            loaded = true
            for r in Database.shared.query("SELECT session FROM questions WHERE state = 'open' AND context = ? AND text LIKE ?",
                                           [Questions.APPROVAL, "%(Codex) asks your permission%"]) {
                if let s = r["session"] as? String { asked.insert(s) }
            }
        }
        guard CodexApp.running || !asked.isEmpty, let db = CodexApp.file("state_") else { return }
        let since = Int64(Date().addingTimeInterval(-Self.RECENT_S).timeIntervalSince1970)
        let rows = CodexApp.query(db, """
            SELECT id, rollout_path FROM threads WHERE archived = 0 AND source = 'vscode'
            AND attached_thread_parent_id IS NULL AND approval_mode != 'never' AND updated_at >= ?
            """, [String(since)])
        var waiting: [String: (reason: String, command: String)] = [:]
        for r in rows {
            guard let id = r["id"] as? String, let path = r["rollout_path"] as? String, !path.isEmpty,
                  let a = try? FileManager.default.attributesOfItem(atPath: path),
                  let changed = a[.modificationDate] as? Date, let size = a[.size] as? UInt64,
                  Date().timeIntervalSince(changed) > CodexTurn.ESCALATION_S else { continue }
            // a rollout unchanged since its last look keeps its answer
            if let s = seen[path], s.size == size, !s.pending { continue }
            // only a call asking to run outside the sandbox counts here (a plain call standing still may be a long
            // command): the turn's state from it alone
            let e = CodexApp.escalation(URL(fileURLWithPath: path))
            let turn = SessionState.Turn(running: true, quiet: Date().timeIntervalSince(changed), onCall: false, escalated: e != nil)
            let pending = SessionState.turn(turn).kind == .approval
            seen[path] = (size, pending)
            if pending, let e { waiting[id] = e }
        }
        for id in asked where waiting[id] == nil {
            asked.remove(id)
            Questions.approvalSettled(session: id)
        }
        for (id, e) in waiting where !asked.contains(id) {
            asked.insert(id)
            let title = CodexApp.thread(id)?.title ?? "A Codex chat"
            Log.info("questions", "codex chat waits for an approval", ["thread": id])
            let text = "«\(title)» (Codex) asks your permission in the Codex app (Allow or Deny there)"
                + (e.reason.isEmpty ? "." : ": \(e.reason)") + (e.command.isEmpty ? "" : " Command: \(e.command)")
            Questions.received(session: id, text: text, options: [], priority: 2, context: Questions.APPROVAL)
        }
    }
}
