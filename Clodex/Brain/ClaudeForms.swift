import Foundation

/// A Claude Desktop chat held by its own question form or a permission: an open question for the owner, as a Codex
/// approval is (owner 30.11.2026: «the same for Codex and Claude»), with what it asks; Clodex opens the chat when it
/// puts the question, and the question closes by itself once the chat no longer waits. A chat whose live row says it
/// waits for input for WAIT_S gets one question per wait, never two within REOPEN_S. Clodex never opens the chat on its
/// own (owner 29.11.2026: one waiting chat was put in front of his Claude Desktop every 10 minutes; «do not open
/// sessions without my explicit command»).
final class ClaudeForms {
    static let shared = ClaudeForms()
    static let WAIT_S = 60.0, REOPEN_S = 600.0

    /// Main thread only. host → when its wait began; host → when the owner was last told.
    private var waiting: [String: Date] = [:]
    private var told: [String: Date] = [:]
    /// The chats an open question was made for, settled when their wait ends.
    private var asked: Set<String> = []
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.look() }
    }

    private func look() {
        let rows = ClaudeDesktop.live().filter { $0["status"] as? String == "waiting" && !($0["waitingFor"] as? String ?? "").isEmpty }
        let now = Set(rows.compactMap { $0["hostSessionId"] as? String })
        waiting = waiting.filter { now.contains($0.key) }
        for host in asked where !now.contains(host) {
            asked.remove(host)
            Questions.approvalSettled(session: host)
        }
        for host in now where waiting[host] == nil { waiting[host] = Date() }
        for (host, since) in waiting.sorted(by: { $0.value < $1.value })
        where Date().timeIntervalSince(since) > Self.WAIT_S && Date().timeIntervalSince(told[host] ?? .distantPast) > Self.REOPEN_S {
            // one notice per wait: a wait that goes on is not told again
            guard told[host].map({ $0 < since }) ?? true else { continue }
            told[host] = Date()
            let title = Executors.find(host)?.title ?? "A Claude session"
            Log.info("forms", "chat waits for the owner: told", ["session": host, "s": Int(Date().timeIntervalSince(since))])
            asked.insert(host)
            // the form's questions read from its transcript (30.11.2026: the notice named only the chat, and asked what
            // it was about Clodex could not say); no form — the permission, with the tool and what it would run
            Task.detached(priority: .utility) {
                let form = Self.pending(host)
                let text: String
                if form.isEmpty {
                    let tool = Self.permission(host)
                    text = "«\(title)» asks your permission in Claude Desktop (Allow or Deny there)" + (tool.isEmpty ? "." : ": \(tool)")
                } else {
                    text = "«\(title)» waits for your answer in its question form in Claude Desktop: " + form.map { q in
                        q.text + (q.options.isEmpty ? "" : " (options: " + q.options.joined(separator: "; ") + ")")
                    }.joined(separator: " Also: ")
                }
                DispatchQueue.main.async {
                    Questions.received(session: host, text: text, options: [], priority: 2, context: Questions.APPROVAL)
                }
            }
        }
    }

    /// The tool call a chat waits on for a permission, as the owner reads it: the tool and its command, file or
    /// description; empty when its transcript ends otherwise.
    static func permission(_ host: String) -> String {
        guard let s = Executors.find(host), let file = Executors.transcript(s) else { return "" }
        for line in Executors.tail(file, bytes: 400_000).split(separator: "\n").reversed() {
            guard let o = JSON.object(Data(line.utf8)), let message = o["message"] as? [String: Any] else { continue }
            let items = message["content"] as? [[String: Any]] ?? []
            if o["type"] as? String == "user" { return "" }   // a tool's result or the user's words came after it
            guard o["type"] as? String == "assistant", let use = items.last(where: { $0["type"] as? String == "tool_use" }) else { continue }
            let input = use["input"] as? [String: Any] ?? [:]
            let what = ["description", "command", "file_path", "url", "prompt"].compactMap { input[$0] as? String }.first ?? ""
            let one = what.replacingOccurrences(of: "\n", with: " ")
            return (use["name"] as? String ?? "a tool") + (one.isEmpty ? "" : " — " + (one.count > 200 ? String(one.prefix(200)) + "…" : one))
        }
        return ""
    }

    /// The questions of the form a chat waits on: the agent's last questions with no answer of the user after them.
    static func pending(_ host: String) -> [SessionReader.Line] {
        guard let s = Executors.find(host), let file = Executors.transcript(s) else { return [] }
        let lines = SessionReader.parse(Executors.tail(file, bytes: 2_000_000), kind: s.kind)
        guard let last = lines.lastIndex(where: \.ask), !lines[(last + 1)...].contains(where: \.user) else { return [] }
        let at = lines[last].at
        return Array(lines[...last].reversed().prefix { $0.ask && $0.at == at }.reversed().map { q in
            SessionReader.Line(user: false, text: String(q.text.prefix(600)), at: q.at, ask: true, options: q.options.map { String($0.prefix(120)) })
        })
    }
}
