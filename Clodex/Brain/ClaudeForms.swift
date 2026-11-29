import AppKit
import Foundation

/// A Claude Desktop chat held by its own question form is brought up and the owner told (owner 29.11.2026: «do the
/// same for Claude: open the session a question blocks», as for a Codex chat waiting for an approval). A chat whose
/// live row says it waits for input (Claude Desktop's question form or a permission) for WAIT_S is opened in front
/// once per wait, and a notice says which chat waits; not while the owner dictates or Clodex speaks, never twice
/// within REOPEN_S.
final class ClaudeForms {
    static let shared = ClaudeForms()
    static let WAIT_S = 60.0, REOPEN_S = 600.0

    /// Main thread only. host → when its wait began; host → when it was last opened.
    private var waiting: [String: Date] = [:]
    private var opened: [String: Date] = [:]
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
        guard !Dictation.shared.recording, !Speaker.shared.speaking else { return }
        for (host, since) in waiting.sorted(by: { $0.value < $1.value })
        where Date().timeIntervalSince(since) > Self.WAIT_S && Date().timeIntervalSince(opened[host] ?? .distantPast) > Self.REOPEN_S {
            guard host.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil,
                  let url = URL(string: "claude://code/continue?session=" + host) else { continue }
            opened[host] = Date()
            NSWorkspace.shared.open(url)
            let title = Executors.find(host)?.title ?? "A Claude chat"
            Log.info("forms", "chat waits for the owner: opened", ["session": host, "s": Int(Date().timeIntervalSince(since))])
            Notices.shared.add("«\(title)» waits for the owner's answer in its question form in Claude Desktop: the chat is opened in front.",
                               cause: "A Claude chat held by its question form (session id \(host))", session: host, priority: 1)
            return   // one at a time: Claude Desktop shows one chat
        }
    }
}
