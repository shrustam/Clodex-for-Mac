import AppKit

/// Watching Clodex from its executor's Claude chat (owner 29.11.2026: the monitor an executor ran by hand on the other
/// Mac — the conversation, the corrector's pairs and the log's notable lines as events in its chat — made a standard
/// feature, in the floating button's menu). The menu's eye sends the «Clodex fixes» session (Settings → Executors) a task to run
/// `Clodex --watch` with its Monitor tool; each new line comes to that chat at once (owner: each event at once, not in
/// batches). It ends by itself after an hour (owner: an hour, then by itself) or by the menu's «Stop watching»: the
/// command exits, so the chat's Monitor ends and is not started again. A Monitor lives 30 minutes at most: the chat
/// starts it again, and the command goes on from the last line it gave (its ids kept in the defaults).
/// Cost (29.11.2026): a night of this on MBA2025 was 407 events and about 81% of Claude's spending there, every event a
/// turn with the whole chat's context; so the repeated «notices: waits» line is given only when its count changes.
enum Watch {
    static let UNTIL = "watch_until"   // seconds since 1970 when the watching ends; absent: off
    static let LAST_DIALOG = "watch_last_dialog", LAST_CORRECTION = "watch_last_correction"
    static let HOUR_S = 3600.0
    static let MONITOR_MS = 1_800_000   // the Monitor tool's longest life
    /// The log's lines worth a look (the script the executor ran on 29.11.2026, the waits handled apart).
    static let NOTABLE = try! NSRegularExpression(pattern: #" E |crash|turn failed|tried again|hushed|first dialog|no lines|reading|codex: job|notices: (latest|telling kept|dropped)|waits for the owner|not said|questions: review|session opened|audio setup changed|panel not on screen|voice: listening"#)

    static var until: Date? {
        let t = UserDefaults.standard.double(forKey: UNTIL)
        return t > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: t) : nil
    }
    static var on: Bool { until != nil }
    static var minutesLeft: Int { Int(((until?.timeIntervalSinceNow ?? 0) / 60).rounded(.up)) }

    /// The session chosen at Settings → Executors → «Clodex fixes», and nowhere else (owner 29.11.2026: «watching only in
    /// the session set in Clodex fixes; not set — open the settings and highlight it»). A Codex thread cannot watch:
    /// Codex has no monitor.
    @MainActor static func session() -> Result<AgentSession, Executors.Failure> {
        guard Settings.shared.executorEnabled, let s = Executors.chosen else {
            Highlight.shared.show("fixes")
            return .failure(.init(description: "No session is chosen for Clodex's fixes: Settings are open at Executors → «Clodex fixes»; choose one, then watch again."))
        }
        guard s.kind == .claude else {
            Highlight.shared.show("fixes")
            return .failure(.init(description: "«\(s.title)» is a Codex thread, and Codex has no monitor: choose a Claude chat at Executors → «Clodex fixes»."))
        }
        return .success(s)
    }

    /// The menu's eye: starts the watching, or stops it.
    @MainActor static func toggle() { on ? stop("menu") : start() }

    @MainActor static func start() {
        let s: AgentSession
        switch session() {
        case .success(let found): s = found
        case .failure(let why): Conversation.shared.show(why.description, seconds: 10); Log.warn("watch", "not started", ["why": why.description]); return
        }
        let d = UserDefaults.standard
        d.set(Date().timeIntervalSince1970 + HOUR_S, forKey: UNTIL)
        d.set(maxId("dialog"), forKey: LAST_DIALOG)
        d.set(maxId("corrections"), forKey: LAST_CORRECTION)
        do {
            let queued = try Executors.send(task(), to: s, strongOnly: false)
            Log.info("watch", queued ? "asked: the chat is busy, it starts after its turn" : "asked", ["session": s.id])
            offerToShow(s, queued: queued)
        } catch {
            d.removeObject(forKey: UNTIL)
            if !s.open { Highlight.shared.show("fixes") }
            Log.warn("watch", "not started", ["why": "\(error)"])
            Conversation.shared.show("Watching did not start: \(error)", seconds: 10)
        }
    }

    /// The watching chat, offered to be shown (owner 29.11.2026: «pressing the watch button should offer to open the
    /// session»): Show Chat brings it up in Claude Desktop, nothing sent.
    @MainActor private static func offerToShow(_ s: AgentSession, queued: Bool) {
        let alert = NSAlert()
        alert.messageText = "«\(s.title)» watches Clodex for an hour"
        alert.informativeText = (queued ? "It starts once its current turn ends. " : "")
            + "Each new line of your conversation with Clodex, the corrector's fixes and Clodex's notable log lines come to that chat, and it fixes what is clearly Clodex's. Stop it in this menu: «Stop watching Clodex».\n\nShow the chat?"
        alert.addButton(withTitle: "Show Chat")
        alert.addButton(withTitle: "Not Now")
        Ask.show(alert) { answer in
            Log.info("watch", "chat offered", ["shown": answer == 0])
            if answer == 0 { Executors.show(s) }
        }
    }

    static func stop(_ why: String) {
        guard UserDefaults.standard.object(forKey: UNTIL) != nil else { return }
        UserDefaults.standard.removeObject(forKey: UNTIL)
        Log.info("watch", "stopped", ["why": why])
        if why == "menu" { Conversation.shared.show("Watching stopped: the executor's monitor ends within seconds.") }
    }

    /// What the executor gets: start the Monitor, look at each event, start it again only while the command lasts.
    static func task() -> String {
        let binary = Bundle.main.executablePath ?? "/Applications/Clodex.app/Contents/MacOS/Clodex"
        return """
        The owner pressed «Watch Clodex» in Clodex's menu: watch Clodex for Mac on this Mac for an hour.
        Start your Monitor tool now with:
        - command: '\(binary)' --watch
        - description: Clodex activity on this Mac
        - timeout_ms: \(MONITOR_MS)
        Each event is a new line of the owner's conversation with Clodex (D…: time, who, text, ↗ the session it links), a corrector pair (C…: ms, what was heard, what it became) or a notable line of Clodex's log. Look at each for Clodex's own faults: a wrong or odd answer, a misheard word the corrector kept, an error, a crash. Fix what is clearly Clodex's, as with any task of yours; anything to ask or tell the owner goes through Clodex.
        When the Monitor expires (30 minutes), start it again the same way: the command goes on where it stopped. When the command itself exits (its last line says the watching ended), do not start it again.
        """
    }

    private static func maxId(_ table: String) -> Int64 {
        Database.shared.query("select coalesce(max(id), 0) as m from \(table)").first?["m"] as? Int64 ?? 0
    }

    // MARK: the command (Clodex --watch), in the executor's Monitor

    static func run() -> Int32 {
        setvbuf(stdout, nil, _IOLBF, 0)
        func say(_ s: String) { print(s); fflush(stdout) }
        guard on else { say("watch: the watching ended (an hour passed or the owner stopped it in Clodex's menu)"); return 0 }
        let d = UserDefaults.standard
        var dialog = d.object(forKey: LAST_DIALOG) as? Int64 ?? maxId("dialog")
        var correction = d.object(forKey: LAST_CORRECTION) as? Int64 ?? maxId("corrections")
        let log = AppLog.url.path
        var offset = (try? FileManager.default.attributesOfItem(atPath: log)[.size] as? UInt64) ?? 0
        var waits = ""   // the last «notices: waits» count given
        let time = DateFormatter()
        time.dateFormat = "HH:mm:ss"
        func clip(_ s: String, _ n: Int) -> String { let one = s.replacingOccurrences(of: "\n", with: " / "); return one.count > n ? String(one.prefix(n)) + "…" : one }
        while true {
            d.synchronize()
            guard on else { say("watch: the watching ended (an hour passed or the owner stopped it in Clodex's menu)"); return 0 }
            for r in Database.shared.query("select id, at, kind, text, session from dialog where id > ? order by id", [dialog]) {
                guard let id = r["id"] as? Int64 else { continue }
                dialog = id
                let at = Date(timeIntervalSince1970: Double(r["at"] as? Int64 ?? 0) / 1000)
                let session = r["session"] as? String ?? ""
                say("D\(id) | \(time.string(from: at)) | \(r["kind"] as? String ?? "") | \(clip(r["text"] as? String ?? "", 600))"
                    + (session.isEmpty ? "" : " [↗ \(session)]"))
            }
            for r in Database.shared.query("select id, ms, original, corrected, error from corrections where id > ? and source != 'test' order by id", [correction]) {
                guard let id = r["id"] as? Int64 else { continue }
                correction = id
                let error = r["error"] as? String ?? ""
                say("C\(id) | \(r["ms"] as? Int64 ?? 0)ms | IN: \(clip(r["original"] as? String ?? "", 300)) | OUT: \(clip(r["corrected"] as? String ?? "", 300))"
                    + (error.isEmpty ? "" : " | error: \(error)"))
            }
            d.set(dialog, forKey: LAST_DIALOG)
            d.set(correction, forKey: LAST_CORRECTION)
            // the log's new lines (a shorter file: it was started anew)
            if let h = FileHandle(forReadingAtPath: log) {
                let size = h.seekToEndOfFile()
                if size < offset { offset = 0 }
                if size > offset {
                    h.seek(toFileOffset: offset)
                    let data = h.readData(ofLength: Int(size - offset))
                    // only whole lines: a line being written waits for the next round
                    if let last = data.lastIndex(of: 0x0A) {
                        offset += UInt64(last - data.startIndex + 1)
                        for line in String(decoding: data[..<last], as: UTF8.self).split(separator: "\n").map(String.init) {
                            if line.contains("notices: waits") {
                                let count = line.range(of: #"count=\d+"#, options: .regularExpression).map { String(line[$0]) } ?? ""
                                if count != waits { waits = count; say(line) }
                            } else if NOTABLE.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                                say(line)
                            }
                        }
                    }
                }
                try? h.close()
            }
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
