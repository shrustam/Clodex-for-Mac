import Foundation

/// A Claude Desktop chat held by its own question form: the owner is told by a notice which chat waits (its line's
/// button opens it). A chat whose live row says it waits for input (Claude Desktop's question form or a permission) for
/// WAIT_S gets one notice per wait, never two within REOPEN_S. Clodex never opens the chat itself (owner 29.11.2026:
/// one waiting chat was put in front of his Claude Desktop every 10 minutes; «do not open sessions without my explicit
/// command»).
final class ClaudeForms {
    static let shared = ClaudeForms()
    static let WAIT_S = 60.0, REOPEN_S = 600.0

    /// Main thread only. host → when its wait began; host → when the owner was last told.
    private var waiting: [String: Date] = [:]
    private var told: [String: Date] = [:]
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.look() }
    }

    private func look() {
        let rows = ClaudeDesktop.live().filter { $0["status"] as? String == "waiting" && !($0["waitingFor"] as? String ?? "").isEmpty }
        let now = Set(rows.compactMap { $0["hostSessionId"] as? String })
        waiting = waiting.filter { now.contains($0.key) }
        for host in now where waiting[host] == nil { waiting[host] = Date() }
        for (host, since) in waiting.sorted(by: { $0.value < $1.value })
        where Date().timeIntervalSince(since) > Self.WAIT_S && Date().timeIntervalSince(told[host] ?? .distantPast) > Self.REOPEN_S {
            // one notice per wait: a wait that goes on is not told again
            guard told[host].map({ $0 < since }) ?? true else { continue }
            told[host] = Date()
            let title = Executors.find(host)?.title ?? "A Claude session"
            Log.info("forms", "chat waits for the owner: told", ["session": host, "s": Int(Date().timeIntervalSince(since))])
            Notices.shared.add("«\(title)» waits for the owner's answer in its question form in Claude Desktop.",
                               cause: "A Claude session held by its question form (session id \(host))", session: host, priority: 1)
        }
    }
}
