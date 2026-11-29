import AppKit

/// Watching Clodex from its executor's session (owner 29.11.2026: the monitor an executor ran by hand on the other
/// Mac — the conversation, the corrector's pairs and the log's notable lines as events in its chat — made a standard
/// feature, in the floating button's menu). The menu's eye sends the «Clodex fixes» session (Settings → Executors) a task to run
/// `Clodex --watch` with its Monitor tool; each new line comes to that chat at once (owner: each event at once, not in
/// batches). It ends by itself after an hour (owner: an hour, then by itself) or by the menu's «Stop watching»: the
/// command exits, so the chat's Monitor ends and is not started again. A Monitor lives 30 minutes at most: the chat
/// starts it again, and the command goes on from the last line it gave (its ids kept in the defaults).
/// Cost (29.11.2026): a night of this on MBA2025 was 407 events and about 81% of Claude's spending there, every event a
/// turn with the whole chat's context; so the repeated «notices: waits» line is given only when its count changes.
/// A Codex thread (owner 29.11.2026: «watching in Codex too»): Codex has no Monitor, so Clodex watches itself and sends
/// the thread the same lines — each at once while the thread is idle, and while it works (its own turn, an event's or
/// the owner's) they wait and go together in one message after it (owner: «don't send while the model is busy, keep
/// them, send all once it is free»). Those turns' ends are not told (quiet jobs).
enum Watch {
    static let UNTIL = "watch_until"   // seconds since 1970 when the watching ends; absent: off
    static let LAST_DIALOG = "watch_last_dialog", LAST_CORRECTION = "watch_last_correction"
    static let HOUR_S = 3600.0
    static let MONITOR_MS = 1_800_000   // the Monitor tool's longest life
    static let CODEX = "watch_codex"   // the Codex thread Clodex sends the lines to; absent: a Claude chat runs the command
    static let MESSAGE_MAX = 40_000   // characters in one message to the thread: older lines beyond it are left out
    /// The log's lines worth a look (the script the executor ran on 29.11.2026, the waits handled apart).
    static let NOTABLE = try! NSRegularExpression(pattern: #" E |crash|turn failed|tried again|hushed|first dialog|no lines|reading|codex: job|notices: (latest|telling kept|dropped)|waits for the owner|not said|questions: review|session opened|audio setup changed|panel not on screen|voice: listening"#)

    static var until: Date? {
        let t = UserDefaults.standard.double(forKey: UNTIL)
        return t > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: t) : nil
    }
    static var on: Bool { until != nil }
    static var minutesLeft: Int { Int(((until?.timeIntervalSinceNow ?? 0) / 60).rounded(.up)) }

    /// The session chosen at Settings → Executors → «Clodex fixes», and nowhere else (owner 29.11.2026: «watching only in
    /// the session set in Clodex fixes; not set — open the settings and highlight it»).
    @MainActor static func session() -> Result<AgentSession, Executors.Failure> {
        guard Settings.shared.executorEnabled, let s = Executors.chosen else {
            Highlight.shared.show("fixes")
            return .failure(.init(description: "No session is chosen for Clodex's fixes: Settings are open at Executors → «Clodex fixes»; choose one, then watch again."))
        }
        do { try Executors.requireStrong(s) } catch {
            Highlight.shared.show("fixes")
            return .failure(.init(description: String(describing: error)))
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
        if s.kind == .codex { startCodex(s); return }
        d.removeObject(forKey: CODEX)
        do {
            let queued = try Executors.send(task(s), to: s, strongOnly: false)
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
            + "Each new line of your conversation with Clodex, the corrector's fixes and Clodex's notable log lines come to that \(s.kind == .claude ? "chat" : "thread")"
            + (s.kind == .codex ? " (while it works, they wait and come together after its turn)" : "")
            + ", and it fixes what is clearly Clodex's. Stop it in this menu: «Stop watching Clodex».\n\nShow the \(s.kind == .claude ? "chat" : "thread")?"
        alert.addButton(withTitle: s.kind == .claude ? "Show Chat" : "Show Thread")
        alert.addButton(withTitle: "Not Now")
        Ask.show(alert) { answer in
            Log.info("watch", "chat offered", ["shown": answer == 0])
            if answer == 0 { Executors.show(s) }
        }
    }

    static func stop(_ why: String) {
        guard UserDefaults.standard.object(forKey: UNTIL) != nil else { return }
        UserDefaults.standard.removeObject(forKey: UNTIL)
        let codex = UserDefaults.standard.string(forKey: CODEX) != nil
        UserDefaults.standard.removeObject(forKey: CODEX)
        pump.stop()
        Log.info("watch", "stopped", ["why": why])
        if why == "menu" { Conversation.shared.show(codex ? "Watching stopped: nothing more goes to the thread." : "Watching stopped: the executor's monitor ends within seconds.") }
    }

    /// What the executor gets: start the Monitor, look at each event, start it again only while the command lasts.
    static func task(_ s: AgentSession) -> String {
        let binary = Bundle.main.executablePath ?? "/Applications/Clodex.app/Contents/MacOS/Clodex"
        return """
        The owner pressed «Watch Clodex» in Clodex's menu: watch Clodex for Mac on this Mac for an hour.
        Start your Monitor tool now with:
        - command: '\(binary)' --watch
        - description: Clodex activity on this Mac
        - timeout_ms: \(MONITOR_MS)
        Each event is a new line of the owner's conversation with Clodex (D…: time, who, text, ↗ the session it links), a corrector pair (C…: ms, what was heard, what it became) or a notable line of Clodex's log. Look at each for Clodex's own faults: a wrong or odd answer, a misheard word the corrector kept, an error, a crash. Fix what is clearly Clodex's, as with any task of yours; anything to ask or tell the owner goes through Clodex.
        When the Monitor expires (30 minutes), start it again the same way: the command goes on where it stopped. When the command itself exits (its last line says the watching ended), do not start it again.

        """ + Executors.clodexLines(s.id)
    }

    /// What a Codex thread gets first: Clodex sends the events itself, nothing to run.
    static func codexTask(_ s: AgentSession) -> String {
        """
        The owner pressed «Watch Clodex» in Clodex's menu: for an hour Clodex sends this thread what happens in Clodex for Mac on this Mac. You run nothing for it: each later message from Clodex headed «Clodex watch» brings the new events — at once while you are idle; while you work they wait and come together after your turn.
        Each event is a new line of the owner's conversation with Clodex (D…: time, who, text, ↗ the session it links), a corrector pair (C…: ms, what was heard, what it became) or a notable line of Clodex's log. Look at each for Clodex's own faults: a wrong or odd answer, a misheard word the corrector kept, an error, a crash. Fix what is clearly Clodex's, as with any task of yours; anything to ask or tell the owner goes through Clodex. When nothing needs doing, end the turn with one short line.

        """ + Executors.clodexLines(s.id)
    }

    private static func maxId(_ table: String) -> Int64 {
        Database.shared.query("select coalesce(max(id), 0) as m from \(table)").first?["m"] as? Int64 ?? 0
    }

    // MARK: the command (Clodex --watch), in the executor's Monitor

    static func run() -> Int32 {
        setvbuf(stdout, nil, _IOLBF, 0)
        func say(_ s: String) { print(s); fflush(stdout) }
        let ended = "watch: the watching ended (an hour passed or the owner stopped it in Clodex's menu)"
        guard on else { say(ended); return 0 }
        var cursor = Cursor()
        while true {
            UserDefaults.standard.synchronize()
            guard on else { say(ended); return 0 }
            cursor.next().forEach(say)
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// The new lines since the last look: the conversation's, the corrector's and the log's notable ones; the ids it
    /// reached kept in the defaults, so a new command or a restarted app goes on from there.
    struct Cursor {
        var dialog: Int64, correction: Int64, offset: UInt64
        var waits = ""   // the last «notices: waits» count given
        let log = AppLog.url.path
        let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

        init() {
            let d = UserDefaults.standard
            dialog = d.object(forKey: LAST_DIALOG) as? Int64 ?? Watch.maxId("dialog")
            correction = d.object(forKey: LAST_CORRECTION) as? Int64 ?? Watch.maxId("corrections")
            offset = (try? FileManager.default.attributesOfItem(atPath: AppLog.url.path)[.size] as? UInt64) ?? 0
        }

        private func clip(_ s: String, _ n: Int) -> String { let one = s.replacingOccurrences(of: "\n", with: " / "); return one.count > n ? String(one.prefix(n)) + "…" : one }

        mutating func next() -> [String] {
            var out: [String] = []
            for r in Database.shared.query("select id, at, kind, text, session from dialog where id > ? order by id", [dialog]) {
                guard let id = r["id"] as? Int64 else { continue }
                dialog = id
                let at = Date(timeIntervalSince1970: Double(r["at"] as? Int64 ?? 0) / 1000)
                let session = r["session"] as? String ?? ""
                out.append("D\(id) | \(time.string(from: at)) | \(r["kind"] as? String ?? "") | \(clip(r["text"] as? String ?? "", 600))"
                    + (session.isEmpty ? "" : " [↗ \(session)]"))
            }
            for r in Database.shared.query("select id, ms, original, corrected, error from corrections where id > ? and source != 'test' order by id", [correction]) {
                guard let id = r["id"] as? Int64 else { continue }
                correction = id
                let error = r["error"] as? String ?? ""
                out.append("C\(id) | \(r["ms"] as? Int64 ?? 0)ms | IN: \(clip(r["original"] as? String ?? "", 300)) | OUT: \(clip(r["corrected"] as? String ?? "", 300))"
                    + (error.isEmpty ? "" : " | error: \(error)"))
            }
            UserDefaults.standard.set(dialog, forKey: LAST_DIALOG)
            UserDefaults.standard.set(correction, forKey: LAST_CORRECTION)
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
                                if count != waits { waits = count; out.append(line) }
                            } else if NOTABLE.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                                out.append(line)
                            }
                        }
                    }
                }
                try? h.close()
            }
            return out
        }
    }

    // MARK: a Codex thread: Clodex watches and sends

    @MainActor private static func startCodex(_ s: AgentSession) {
        let d = UserDefaults.standard
        guard CodexJobs.binary != nil else {
            d.removeObject(forKey: UNTIL)
            Conversation.shared.show("Watching did not start: Codex is not installed (the Codex app brings the codex command).", seconds: 10)
            return
        }
        let busy = CodexJobs.busy(thread: s.cli)
        do {
            let job = try CodexJobs.shared.follow(task: codexTask(s), thread: s.cli, folder: s.cwd, title: s.title, quiet: true)
            d.set(s.cli, forKey: CODEX)
            pump.start(thread: s.cli, folder: s.cwd, title: s.title, first: job)
            Log.info("watch", busy ? "asked: the thread is busy, it starts after its turn" : "asked", ["session": s.id, "agent": "codex", "job": job])
            offerToShow(s, queued: busy)
        } catch {
            d.removeObject(forKey: UNTIL)
            Log.warn("watch", "not started", ["why": "\(error)"])
            Conversation.shared.show("Watching did not start: \(error)", seconds: 10)
        }
    }

    /// At launch: a Codex thread's watching that was on goes on (its ids kept), to the session still chosen.
    @MainActor static func resume() {
        guard on, let thread = UserDefaults.standard.string(forKey: CODEX) else { return }
        guard let s = Executors.chosen, s.kind == .codex, s.cli == thread else { stop("the chosen session changed"); return }
        do { try Executors.requireStrong(s) } catch {
            stop("the watching chat's model is too weak or unknown")
            Conversation.shared.show(String(describing: error), seconds: 10)
            return
        }
        pump.start(thread: s.cli, folder: s.cwd, title: s.title, first: nil)
        Log.info("watch", "resumed", ["session": s.id])
    }

    static let pump = Pump()

    /// Each second: the new lines are taken; while the thread works (the watching's own turn still running, or a turn
    /// in its rollout) they wait; once it is idle, all that waits goes as one turn.
    final class Pump {
        private let queue = DispatchQueue(label: "clodex.watch")
        private var timer: DispatchSourceTimer?
        private var cursor: Cursor?
        private var waiting: [String] = []
        private var job: Int?   // the last turn sent
        private var thread = "", folder = "", title = ""

        func start(thread: String, folder: String, title: String, first: Int?) {
            queue.async { [self] in
                timer?.cancel()
                self.thread = thread; self.folder = folder; self.title = title
                job = first; waiting = []; cursor = Cursor()
                let t = DispatchSource.makeTimerSource(queue: queue)
                t.schedule(deadline: .now() + 1, repeating: 1)
                t.setEventHandler { [weak self] in self?.tick() }
                t.resume()
                timer = t
            }
        }

        func stop() {
            queue.async { [self] in
                timer?.cancel(); timer = nil; cursor = nil
                if !waiting.isEmpty { Log.info("watch", "lines not sent at the end", ["count": waiting.count]) }
                waiting = []
            }
        }

        private func tick() {
            guard Watch.on else {
                DispatchQueue.main.async { Watch.stop("the hour passed") }
                return
            }
            waiting += cursor?.next() ?? []
            guard !waiting.isEmpty else { return }
            if let job, CodexJobs.running(job) { return }
            if CodexJobs.busy(thread: thread) { return }
            var lines = waiting, left = 0
            while lines.count > 1, lines.reduce(0, { $0 + $1.count + 1 }) > MESSAGE_MAX { lines.removeFirst(); left += 1 }
            let text = "Clodex watch: \(lines.count) new line\(lines.count == 1 ? "" : "s")"
                + (left > 0 ? " (\(left) older ones left out: too long for one message)" : "") + "\n" + lines.joined(separator: "\n")
            // started on the main thread, as the jobs' other starts (their watching and quiet set are kept there)
            let (thread, folder, title) = (self.thread, self.folder, self.title)
            let started: Result<Int, Error> = DispatchQueue.main.sync {
                Result {
                    guard let s = Executors.chosen, s.kind == .codex, s.cli == thread else {
                        throw Executors.Failure(description: "The chat chosen for Clodex has changed.")
                    }
                    try Executors.requireStrong(s)
                    return try CodexJobs.shared.follow(task: text, thread: thread, folder: folder, title: title, quiet: true)
                }
            }
            switch started {
            case .success(let n):
                job = n
                Log.info("watch", "lines sent", ["count": waiting.count, "left_out": left, "job": n])
                waiting = []
            case .failure(let error):
                // not tried every second (each try is a job and its files): the watching ends, said once
                Log.warn("watch", "lines not sent", ["count": waiting.count, "why": "\(error)"])
                DispatchQueue.main.async {
                    Watch.stop("lines not sent")
                    Conversation.shared.show("Watching stopped: Clodex could not send the thread its lines: \(error)", seconds: 10)
                }
            }
        }
    }
}
