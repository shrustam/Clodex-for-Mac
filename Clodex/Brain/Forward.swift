import Foundation

/// A kept task or answer whose Claude chat did not start when Clodex opened it (Claude Desktop keeps only a few chats
/// loaded, and opening one at that cap shows it without starting it) is forwarded by the dispatcher (owner
/// 02.12.2026: «yes, build it in»): a message sent with Claude Desktop's own send_message starts an unloaded chat even
/// at the cap (tested 02.12.2026 on two tasks for one chat), and only a Claude chat has that tool. The dispatcher
/// sends the kept text unchanged — its trailer still names the executor's own id, so the executor reports to Clodex —
/// and answers `Clodex --forwarded <ref> <key> ok` (or why not) with a one-time key. Until it answers, or for WAIT_S,
/// Clodex sends the item no other way, so it never goes twice; a refusal or no answer is told as before, with why.
enum Forward {
    static let KEY = "outbox_forwards"
    static let WAIT_S = 180.0
    /// An item that no chat could be asked to forward (none loaded that takes messages) is tried again after RETRY_S,
    /// at most TRIES times: asking costs no chat a turn then (owner 02.12.2026: a task waited after the dispatcher's
    /// chat was unloaded).
    static let RETRY_S = 120.0
    static let TRIES = 10

    /// One forward asked of the dispatcher, by its ref («outbox-13», «answer-142»).
    struct Item: Codable, Equatable {
        var nonce: String
        var at: Double          // seconds since 1970
        var session: String
        var title: String
        var why = ""            // "" asked; else why it was not forwarded
        var relay: String?      // the chat asked to forward it (optional: items saved before 02.12.2026 have none)
        var tries: Int?         // asks so far, when no chat could be asked before
    }

    static func ref(outbox id: Int64) -> String { "outbox-\(id)" }
    static func ref(answer id: Int64) -> String { "answer-\(id)" }
    static func valid(_ ref: String) -> Bool { ref.range(of: #"^(outbox|answer)-[0-9]{1,12}$"#, options: .regularExpression) != nil }

    static var items: [String: Item] {
        get {
            guard let data = UserDefaults.standard.data(forKey: KEY) else { return [:] }
            return (try? JSONDecoder().decode([String: Item].self, from: data)) ?? [:]
        }
        set {
            // the newest 100: a ref is never reused, and an old one says only that it was not forwarded
            let kept = Dictionary(uniqueKeysWithValues: newValue.sorted { $0.value.at > $1.value.at }.prefix(100).map { ($0.key, $0.value) })
            UserDefaults.standard.set(try? JSONEncoder().encode(kept), forKey: KEY)
        }
    }

    /// The chat did not start when Clodex opened it: Claude Desktop is up, nothing keeps the chat from taking messages,
    /// and Clodex has already opened it for this task (it never opens one from the background, owner 29.11.2026).
    static func stuck(_ id: String) -> Bool {
        SessionState.Blocked.of(claude: id) == nil && !ClaudeDesktop.live().isEmpty && Outbox.attempts(id).count >= Outbox.OPENS
    }

    /// The dispatcher is forwarding this item now: it goes no other way meanwhile. One unanswered for WAIT_S is marked
    /// not forwarded (then told as a failure).
    static func waiting(_ ref: String) -> Bool {
        guard var it = items[ref], it.why.isEmpty else { return false }
        if Date().timeIntervalSince1970 - it.at < WAIT_S { return true }
        it.why = "the dispatcher did not answer within \(Int(WAIT_S / 60)) minutes"
        items[ref] = it
        Log.warn("forward", "no answer", ["ref": ref])
        return false
    }

    /// Asks the dispatcher to forward the item when its chat did not start and it was not asked before; true when
    /// asked (the item then waits for its answer).
    @discardableResult
    static func start(_ ref: String, message: String, to s: AgentSession) -> Bool {
        guard s.kind == .claude, stuck(s.id) else { return false }
        var tries = 1
        if let old = items[ref] {
            guard again(old, now: Date().timeIntervalSince1970) else { return false }
            tries = (old.tries ?? 1) + 1
        }
        var it = Item(nonce: Dispatcher.hex(16), at: Date().timeIntervalSince1970, session: s.id, title: s.title)
        it.tries = tries
        items[ref] = it
        Task { @MainActor in await ask(ref, it, message: message, to: s) }
        return true
    }

    /// A refused item is asked again only when no chat was asked (so none refused it) and RETRY_S has passed.
    static func again(_ old: Item, now: Double) -> Bool {
        !old.why.isEmpty && old.relay == nil && now - old.at >= RETRY_S && (old.tries ?? 1) < TRIES
    }

    /// Why the item waits, for its failure notice: the dispatcher's refusal added to the chat's own reason.
    static func why(_ ref: String, _ base: String) -> String {
        guard let w = items[ref]?.why, !w.isEmpty else { return base }
        return base + ". No other chat could forward it either: " + w
    }

    /// The request: what happened, the one tool to use, the text unchanged between two marks, and the one command.
    static func request(_ ref: String, nonce: String, message: String, to s: AgentSession, app: String) -> String {
        """
        Clodex asks you to forward a message, not to choose a session. The Claude chat «\(s.title)» (id \(s.id)) did \
        not start when Clodex opened it: Claude Desktop keeps only a few chats loaded, and a message sent with its \
        send_message tool starts the chat. Send the text between the two marks below to session \(s.id) with \
        send_message (mcp__ccd_session_mgmt__send_message; load it with ToolSearch if it is deferred), exactly as it \
        is: add nothing, leave nothing out, do not do the task yourself and do not answer it. Then run exactly one \
        command and end your turn:
        \(app) --forwarded \(ref) \(nonce) ok
        or, when it could not be sent:
        \(app) --forwarded \(ref) \(nonce) "<why not, in a few words>"
        -----8<----- the text -----8<-----
        \(message)
        -----8<----- end of the text -----8<-----
        """
    }

    @MainActor private static func ask(_ ref: String, _ it: Item, message: String, to s: AgentSession) async {
        let (d, none) = await Dispatcher.current()
        var tried: [String] = []
        var why = ""
        if let d {
            if d.kind != .claude { why = "the dispatcher is a Codex session, and only a Claude chat can start another chat" }
            else if !d.open { why = "the dispatcher's own chat «\(d.title)» is not loaded either" }
            else if d.id == s.id { why = "it is the dispatcher's own chat" }
        } else { why = none }
        // the dispatcher first; when it cannot, another loaded chat that takes messages (owner 02.12.2026: «that
        // Clodex can't send to chats is not normal»; Claude Desktop's governor starts a chat for a message sent with
        // send_message even over its cap, but never for an open over the cap, and its memory-pressure sweep unloads
        // idle chats, the dispatcher's too)
        let relays = (why.isEmpty ? [d].compactMap { $0 } : []) + others(than: [s.id, d?.id].compactMap { $0 })
        for r in relays {
            do {
                let queued = try Executors.send(request(ref, nonce: it.nonce, message: message, to: s, app: Dispatcher.app), to: r,
                                                strongOnly: false, latest: false)
                var all = items
                all[ref]?.relay = r.title
                items = all
                Log.info("forward", "asked", ["ref": ref, "session": s.id, "relay": r.id, "dispatcher": r.id == d?.id, "queued": queued])
                Conversation.shared.note("→ \(s.title) · its chat did not start: «\(r.title)» forwards it" + (queued ? " · queued" : ""),
                                         session: s.id, detail: Brain.detail(message))
                return
            } catch { tried.append("«\(r.title)» did not take the request (\(error))") }
        }
        if relays.isEmpty && !why.isEmpty { why += ", and no other loaded Claude chat takes messages" }
        refused(ref, ([why].filter { !$0.isEmpty } + tried).joined(separator: "; "))
    }

    /// Loaded Claude chats that can forward: they take messages (a message channel, not Bypass, not the excluded),
    /// idle ones first, the most recently active first (the governor unloads the longest idle first).
    static func others(than excluded: [String]) -> [AgentSession] {
        let rows = ClaudeDesktop.live().filter { row in
            guard let host = row["hostSessionId"] as? String, ClaudeDesktop.isChat(host), !excluded.contains(host),
                  row["messagingSocketPath"] as? String != nil, row["peerProtocol"] as? Int == 1 else { return false }
            return SessionState.Blocked.of(claude: host) == nil
        }
        let ordered = rows.sorted { a, b in
            let ia = a["status"] as? String == "idle", ib = b["status"] as? String == "idle"
            if ia != ib { return ia }
            return ((a["updatedAt"] as? NSNumber)?.doubleValue ?? 0) > ((b["updatedAt"] as? NSNumber)?.doubleValue ?? 0)
        }
        return ordered.compactMap { ($0["hostSessionId"] as? String).flatMap(Executors.find) }.filter { $0.kind == .claude && $0.open }
    }

    /// Not forwarded: kept with why, and the failure told now.
    @MainActor private static func refused(_ ref: String, _ why: String) {
        guard var it = items[ref] else { return }
        it.why = why.isEmpty ? "it gave no reason" : why
        items[ref] = it
        Log.info("forward", "not forwarded", ["ref": ref, "why": String(it.why.prefix(160))])
        Outbox.deliver()
        Questions.deliverKept()
    }

    /// The dispatcher's answer (`Clodex --forwarded`): taken only with the item's own key; «ok» marks it sent (also
    /// after WAIT_S: the chat has it then), anything else is why it was not.
    @MainActor static func answered(ref: String, nonce: String, result: String) {
        guard valid(ref), let it = items[ref], Dispatcher.same(it.nonce, nonce) else {
            Log.warn("forward", "answer refused", ["ref": String(ref.prefix(24))])
            return
        }
        let r = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.lowercased() == "ok" else { refused(ref, r); return }
        let id = Int64(ref.split(separator: "-").last ?? "") ?? -1
        if ref.hasPrefix("outbox-") {
            Database.shared.run("UPDATE outbox SET sent_at = ? WHERE id = ? AND sent_at IS NULL", [Int64(Date().timeIntervalSince1970 * 1000), id])
        } else {
            Database.shared.run("UPDATE questions SET state = 'answered' WHERE id = ? AND state = 'sending'", [id])
        }
        var all = items
        all.removeValue(forKey: ref)
        items = all
        Outbox.reached(it.session)
        Log.info("forward", "forwarded", ["ref": ref, "session": it.session])
        Conversation.shared.note("→ \(it.title) · sent through «\(it.relay ?? "the dispatcher")»", session: it.session)
    }

    /// The request's text and the refs (run by --dispatcher-test).
    static func selfTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append("forward: " + what) } }
        let s = AgentSession(kind: .claude, id: "local_phone", cli: "c", title: "Phone app", cwd: "/tmp", model: "claude-opus-5-5",
                             updated: Date(), open: false)
        let message = "A task from your user, passed on by Clodex.\n\nTask: build it\n\"quoted\" `code` $HOME"
        let r = request("outbox-13", nonce: "abc123", message: message, to: s, app: "~/A/Clodex")
        expect(r.contains("\n" + message + "\n"), "the text is carried whole and unchanged")
        expect(r.contains("~/A/Clodex --forwarded outbox-13 abc123 ok"), "the command with the ref and the key")
        expect(r.contains("session local_phone") && r.contains("send_message"), "the session and the tool")
        expect(r.contains("do not do the task yourself"), "the dispatcher is told not to do it")
        expect(valid("outbox-13") && valid("answer-142") && !valid("outbox-") && !valid("outbox-1;rm") && !valid("x-1"), "refs")
        expect(ref(outbox: 13) == "outbox-13" && ref(answer: 7) == "answer-7", "refs made")
        var none = Item(nonce: "n", at: 1000, session: "local_phone", title: "Phone app", why: "no chat loaded")
        expect(again(none, now: 1000 + RETRY_S) && !again(none, now: 1000 + RETRY_S - 1), "no chat asked: tried again after RETRY_S")
        none.tries = TRIES
        expect(!again(none, now: 1e9), "at most TRIES times")
        var asked = Item(nonce: "n", at: 1000, session: "local_phone", title: "Phone app", why: "it refused")
        asked.relay = "Dispatcher"
        expect(!again(asked, now: 1e9), "a chat that refused is not asked again")
        expect(!again(Item(nonce: "n", at: 1000, session: "local_phone", title: "Phone app"), now: 1e9), "one being forwarded is not asked again")
        let old = Data(#"{"outbox-1":{"nonce":"n","at":1,"session":"local_a","title":"A","why":""}}"#.utf8)
        expect((try? JSONDecoder().decode([String: Item].self, from: old))?["outbox-1"]?.relay == nil, "items saved before relay decode")
        return failed
    }
}
