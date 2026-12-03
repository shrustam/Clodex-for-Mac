import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import SwiftUI

/// The self-tests' longer checks, run from Cli.run (their flags are listed at the top of Cli.swift).
extension Cli {
    /// The first dialog's checks (--first-dialog-test): its steps on a key of its own (removed after), then, on the real
    /// sessions and database without changing them, the estimate, the task folders and the routes.
    static func firstDialogTest(_ folders: [String]) -> Int32 {
        var failed: [String] = []
        let d = FirstDialog(key: "first_dialog_test")
        d.forget()
        d.launch(answeredBefore: { true })
        if !d.done { failed.append("an install whose model answered before was not marked done") }
        d.forget()
        d.launch(answeredBefore: { false })
        d.launch(answeredBefore: { true })
        if d.step != 0 { failed.append("marked done at a later launch") }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            if await d.message(signedIn: false) != nil { failed.append("began without a subscription") }
            let first = await d.message(signedIn: true)
            if first?.step != 0 || first?.text != FirstDialog.FIRST { failed.append("the first step was not the first") }
            if await d.message(signedIn: true)?.step != 0 { failed.append("a step not answered (a failed turn) was skipped") }
            d.said(0)
            let second = await d.message(signedIn: true)
            if second?.step != 1 { failed.append("the second step did not follow") }
            say("step 1: \(first?.text ?? "")\nstep 2: \(second?.text ?? "")")
            d.said(1)
            let after = await d.message(signedIn: true)
            if !d.done || after != nil { failed.append("not done after the last step") }
            d.forget()
            d.said(0)
            UserDefaults.standard.set(Date().timeIntervalSince1970 - FirstDialog.ANSWER_S - 1, forKey: d.key + ".at")
            let late = await d.message(signedIn: true)
            if late != nil || !d.done { failed.append("an unanswered step did not end it") }
            d.forget()
            done.signal()
        }
        while done.wait(timeout: .now() + 0.1) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        let mark = FirstDialog.shared
        say("this Mac: first dialog step \(mark.step) of \(FirstDialog.STEPS)\(mark.done ? " (done)" : ""), the model answered before: \(FirstDialog.answeredBefore)")
        for days in [SessionWatch.DAYS, 7] {
            let t = Date()
            say("estimate: " + SessionWatch.shared.estimate(days: days).text + " (made in \(Int(Date().timeIntervalSince(t) * 1000)) ms)")
        }
        var asked = folders
        if asked.isEmpty {   // the folders the newest sessions work in
            for s in Executors.quickList() where !s.cwd.isEmpty {
                let root = ExecutorMap.root(s.cwd)
                if !asked.contains(root) { asked.append(root) }
                if asked.count == 6 { break }
            }
        }
        // owner 01.12.2026: no executor offers any more (the dispatcher chooses); the folder a task names, as the
        // dispatcher's request gives it
        for folder in asked {
            say("folder \(ExecutorMap.tilde(folder)) → " + (ExecutorMap.project(folder).map(ExecutorMap.tilde) ?? "not a project folder"))
        }
        for row in Database.shared.query("SELECT id, title FROM questions WHERE state = 'undelivered'") {
            guard let id = row["id"] as? Int64 else { continue }
            say("undelivered answer \(id) (\(row["title"] ?? "")) → " + (Questions.routable(id) ? "can go to the dispatcher" : "no route"))
        }
        failed.forEach { say("FAIL \($0)") }
        say(failed.isEmpty ? "first dialog: all checks passed" : "first dialog: \(failed.count) failed")
        return failed.isEmpty ? 0 : 1
    }

    /// `--prompt-parts-test`: the general rules are in the model's instructions once, whatever the personal ones say;
    /// a personal rule saved comes back on its own (the tab) and after the general ones in the instructions; empty
    /// removes the file. In a folder of its own: the
    /// user's file is never touched.
    @MainActor static func promptPartsTest() -> Int32 {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clodex-prompt-parts-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        OwnPrompt.testFolder = folder
        defer { OwnPrompt.testFolder = nil; try? FileManager.default.removeItem(at: folder) }
        let url = AssistantPrompt.url
        var fails: [String] = []
        let general = "Open questions (open_questions): say how many"
        func count(_ s: String, _ part: String) -> Int { s.components(separatedBy: part).count - 1 }
        let mine = "Call me Alex. (test \(Int(Date().timeIntervalSince1970)))"
        do { try AssistantPrompt.save(mine) } catch { fails.append("save: \(error)") }
        let made = Brain.instructions()
        if AssistantPrompt.text != mine { fails.append("the tab shows: \(AssistantPrompt.text.prefix(80))") }
        if count(made, general) != 1 { fails.append("the general rule is there \(count(made, general)) times") }
        if let g = made.range(of: general), let m = made.range(of: mine), g.lowerBound < m.lowerBound {} else { fails.append("the personal rule is not after the general ones") }
        do { try AssistantPrompt.save("  ") } catch { fails.append("clear: \(error)") }
        if FileManager.default.fileExists(atPath: url.path) || !AssistantPrompt.text.isEmpty || count(Brain.instructions(), general) != 1 {
            fails.append("cleared rules leave a file, a text or no general rules")
        }
        say(fails.isEmpty ? "prompt parts: general rules built in once; personal saved, shown alone, after them; empty clears"
            : "FAIL " + fails.joined(separator: "; "))
        return fails.isEmpty ? 0 : 1
    }

    /// Text blocks (TextBlock, show_text): the lines go to Conversation.sink, not to the dialog's database; the
    /// conversation is off in this process, so nothing is said.
    @MainActor static func textBlockTest(_ path: String?) -> Int32 {
        var failed: [String] = []
        let talk = Conversation.shared, brain = Brain.shared
        guard !talk.active else { say("FAIL a conversation is on"); return 1 }
        var lines: [Message] = []
        talk.sink = { lines.append($0) }
        let lastLine = Transcript.lastId()
        /// Whether anything of a block would be said: the line's text as Speaker cuts it into pieces.
        func said(_ m: Message?, has piece: String) -> Bool {
            guard let m else { return true }
            return m.text.contains(piece) || Speaker.fragments(Linked.spoken(m.text)).contains { $0.contains(piece) }
                || Speaker.speakable(m.text).contains(piece)
        }

        // show_text, then the turn's answer: the block under it, not said
        let prompt = (1...12).map { "Step \($0) of the prompt: change the file, check it, report the result." }.joined(separator: "\n")
        let result = brain.showText(["title": "Prompt for the agent", "text": prompt])
        if !result.hasPrefix("Shown") { failed.append("show_text answered: \(result)") }
        let block = brain.takeBlock()
        if block?.text != prompt || block?.title != "Prompt for the agent" { failed.append("show_text's block: \(String(describing: block))") }
        if brain.takeBlock() != nil { failed.append("a block taken twice") }
        talk.answer("Here is the prompt for the agent.", detail: block)
        let line = lines.last
        if line?.who != .clodex { failed.append("the line is not Clodex's (kind assistant)") }
        if line?.detail != prompt { failed.append("the line's detail is not the text") }
        if line?.title != "Prompt for the agent" { failed.append("the line's title: \(line?.title ?? "none")") }
        if line?.text != "Here is the prompt for the agent." { failed.append("the line's text: \(line?.text ?? "none")") }
        if said(line, has: "Step 1") || said(line, has: "Step 12") { failed.append("the block is said") }
        say("show_text: line «\(line?.text ?? "")», block «\(line?.title ?? "")» \(line?.detail?.count ?? 0) chars, said pieces: \(Speaker.fragments(Linked.spoken(line?.text ?? "")))")
        _ = brain.showText(["title": "A", "text": "first"]); _ = brain.showText(["title": "B", "text": "second"])
        let two = brain.takeBlock()
        if two?.title != "A · B" || two?.text.contains("first") != true || two?.text.contains("second") != true { failed.append("two blocks joined: \(String(describing: two))") }
        if !brain.showText(["title": "Empty", "text": "  \n"]).hasPrefix("Nothing") || brain.takeBlock() != nil { failed.append("an empty block kept") }

        // fenced code in an answer: boxed, not said
        lines = []
        talk.answer("Here is the code:\n```swift\nlet answer = 42\nprint(answer)\n```\nRun it.")
        let code = lines.last
        if code?.detail != "let answer = 42\nprint(answer)" || code?.title != "swift" { failed.append("fenced code: \(String(describing: code))") }
        if said(code, has: "answer = 42") || code?.text.contains("`") == true { failed.append("fenced code is said: \(code?.text ?? "")") }
        let open = TextBlock.split("The file:\n```\nunclosed fence text")
        if open.block?.text != "unclosed fence text" || open.said != "The file:" { failed.append("an unclosed fence: \(open)") }
        let only = TextBlock.split("```\ncode only\n```")
        if only.said != "Text" || only.block?.text != "code only" { failed.append("an answer of a fence alone: \(only)") }
        say("fenced: line «\(code?.text ?? "")», block «\(code?.title ?? "")» \(code?.detail?.count ?? 0) chars")

        // show_text and no answer: a note of its own
        lines = []
        _ = brain.showText(["title": "Plan", "text": prompt])
        Brain.flush(brain.takeBlock())
        if lines.count != 1 || lines.first?.who != .tool || lines.first?.detail != prompt { failed.append("no answer: \(lines)") }
        say("no answer: note «\(lines.first?.text ?? "")» \(lines.first?.detail?.count ?? 0) chars")

        // a notice's turn (not the owner's): the block waits in the notice's text, boxed again when the telling is said
        lines = []
        _ = brain.showText(["title": "Agent's plan", "text": prompt + "\n```nested```"])
        let kept = TextBlock.attach("The agent sent its plan.", brain.takeBlock())
        if lines.count != 0 { failed.append("a notice's block shown before its telling") }
        talk.answer(kept)
        let told = lines.last
        if told?.text != "The agent sent its plan." || told?.detail != prompt + "\n```nested```" || told?.title != "Agent's plan" {
            failed.append("a notice's block when told: \(String(describing: told))")
        }
        if said(told, has: "Step 1") { failed.append("a notice's block is said") }
        say("notice: kept \(kept.count) chars, told «\(told?.text ?? "")» with a block of \(told?.detail?.count ?? 0) chars")

        // a long intro under the hard limit is said whole; past it the rest is boxed
        let five = (1...14).map { "Sentence \($0) of the intro says a little more about what was done today." }.joined(separator: " ")
        let whole = TextBlock.split(five)
        if whole.said != five || whole.block != nil || whole.boxed { failed.append("a \(five.count)-char intro was cut") }
        let long = (1...40).map { "Sentence \($0) of a very long answer that is too long to be read aloud." }.joined(separator: " ")
        let cut = TextBlock.split(long)
        if !cut.boxed || cut.said.count > TextBlock.INTRO || cut.said.contains("Sentence 40") || cut.block?.text.contains("Sentence 40") != true
            || !cut.said.hasPrefix("Sentence 1 ") { failed.append("a \(long.count)-char answer: said \(cut.said.count)") }
        say("intro: \(five.count) chars said whole; \(long.count) chars → \(cut.said.count) said, \(cut.block?.text.count ?? 0) boxed")

        // transcript_search finds a block's words and gives it whole with the matching line
        let at = Int64(Date().timeIntervalSince1970 * 1000)
        let given = [History.Line(start: at, source: "owner", text: "Write me a prompt"),
                     History.Line(start: at + 1000, source: "clodex", text: "Here is the prompt.", detail: "Refactor the zebrafish module", title: "Prompt")]
        let found = (try? History.search("zebrafish", since: nil, until: nil, before: nil, given: given)) ?? [:]
        let excerpt = ((found["excerpts"] as? [[String: Any]])?.first?["lines"] as? [[String: Any]])?.first { $0["match"] as? Bool == true }
        if (excerpt?["block"] as? [String: Any])?["text"] as? String != "Refactor the zebrafish module" { failed.append("transcript_search: \(found)") }
        // the request beside it is the excerpt's match: the block whose own words were asked for still comes whole
        let beside = [History.Line(start: at, source: "clodex", text: "Here it is.", detail: "Refactor the zebrafish module", title: "Prompt"),
                      History.Line(start: at + 1000, source: "owner", text: "Find that zebrafish prompt again")]
        let near = (try? History.search("zebrafish prompt", since: nil, until: nil, before: nil, given: beside)) ?? [:]
        let blocks = ((near["excerpts"] as? [[String: Any]])?.first?["lines"] as? [[String: Any]])?.compactMap { $0["block"] as? [String: Any] }
        if blocks?.first?["text"] as? String != "Refactor the zebrafish module" { failed.append("transcript_search, a block beside the match: \(near)") }

        talk.sink = nil
        if Transcript.lastId() != lastLine { failed.append("the dialog's database got lines") }

        if let path {
            // a closed and an open block, at 100 % and 300 %
            for k in [CGFloat(1), 3] {
                let model = StackModel()
                model.scale = k
                let row = DialogFeed.Line(id: 1, who: .clodex, text: "Here is the prompt for the agent.", detail: prompt, title: "Prompt for the agent")
                let view = VStack(alignment: .leading, spacing: 8 * k) {
                    DialogLine(m: row)
                    HStack {
                        TextBlockView(title: row.title, text: row.detail, k: k, open: true)
                            .padding(.horizontal, 12 * k).padding(.vertical, 8 * k)
                            .glassBubble(radius: 14, tint: BubbleColor.clodexTint, bar: BubbleColor.cyan, barOnRight: false, shadow: true)
                        Spacer(minLength: 40 * k)
                    }
                }
                .padding(10).frame(width: 400 * k + 20).environmentObject(model).background(Color.gray.opacity(0.35))
                let host = NSHostingView(rootView: AnyView(view))
                let size = host.fittingSize
                host.frame = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                wait(0.8) { false }
                let file = k == 1 ? path : path.replacingOccurrences(of: ".png", with: "-300.png")
                if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
                    say("drawn at \(Int(k * 100)) %: \(file) (\(Int(size.width))×\(Int(size.height)))")
                }
                window.orderOut(nil)
            }
        }
        failed.forEach { say("FAIL \($0)") }
        say(failed.isEmpty ? "text block: shown under the answer, never said; code fenced and long tails boxed; kept without an answer and in a notice" : "text block: \(failed.count) failed")
        return failed.isEmpty ? 0 : 1
    }

    /// The floating stack (bubble and dialog, FloatingUI's StackView) drawn off screen: how long the main thread takes
    /// from «show the dialog» to the panel laid out and drawn, five times, with the dialog's lines of the database.
    /// The dialog's arrow to its newest end, pressed many times off screen in the real dialog with its earlier pages
    /// (lazy lines of estimated heights): scrolled to its far end or a random place, the arrow is pressed — half the
    /// times while the dialog's height changes as Clodex's subtitles change it — and 1.2 s later it is at its end.
    static func arrowScrollTest() -> Int32 {
        _ = NSApplication.shared
        let model = FloatingUI.shared.stackModel
        let panel = KeyPanel(contentRect: NSRect(x: -10000, y: -10000, width: 480, height: 560),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AnyView(StackView(model: model).environmentObject(Conversation.shared)))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderFrontRegardless()
        func show(_ h: CGFloat) {
            model.set(right: true, top: false, bubble: true, dialog: true, dialogHeight: h)
            host.layoutSubtreeIfNeeded(); panel.displayIfNeeded()
        }
        show(480)
        wait(0.5) { false }
        for _ in 0..<3 where DialogFeed.shared.more { DialogFeed.shared.loadEarlier(); wait(0.3) { false } }
        show(480)
        wait(0.5) { false }
        func scrollView(_ v: NSView) -> NSScrollView? {
            if let s = v as? NSScrollView, (s.documentView?.frame.height ?? 0) > s.contentView.bounds.height { return s }
            for sub in v.subviews { if let s = scrollView(sub) { return s } }
            return nil
        }
        guard let scroll = scrollView(host), let doc = scroll.documentView else {
            say("FAIL the dialog has no scroll taller than its window (lines: \(DialogFeed.shared.lines.count))"); return 1
        }
        /// How far the view is from the newest end, in points.
        func away() -> CGFloat {
            let seen = scroll.contentView.documentVisibleRect
            return doc.isFlipped ? doc.frame.height - seen.maxY : seen.minY
        }
        func move(to fraction: CGFloat) {
            let room = max(0, doc.frame.height - scroll.contentView.bounds.height)
            let y = doc.isFlipped ? room * (1 - fraction) : room * fraction   // fraction 1: the newest end
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        say("dialog lines: \(DialogFeed.shared.lines.count), its height \(Int(doc.frame.height)) pt")
        var misses: [String] = [], noArrow = 0
        for i in 0..<20 {
            move(to: i % 4 == 0 ? 0.03 : CGFloat((i * 37) % 90) / 100)   // 0.03: near its far end, not at the very top (paging)
            wait(0.5) { false }
            guard let go = model.arrowAction else { noArrow += 1; say("no arrow #\(i): \(Int(away())) pt from the end of \(Int(doc.frame.height)), lines \(DialogFeed.shared.lines.count), more \(DialogFeed.shared.more)"); continue }
            let speaking = i % 2 == 1
            go()
            let t = Date()
            while Date().timeIntervalSince(t) < 1.2 {
                if speaking { show(480 - CGFloat(Int(Date().timeIntervalSince(t) * 10) % 4) * 15) }
                wait(0.05) { false }
            }
            show(480)
            wait(0.6) { false }   // the dialog's own toLast after a new height (0.35 s) is over before the next scroll
            let left = away()
            if left > 40 { misses.append("#\(i)\(speaking ? " speaking" : ""): \(Int(left)) pt short of \(Int(doc.frame.height))") }
        }
        panel.orderOut(nil)
        if noArrow > 0 { say("FAIL the arrow was not shown \(noArrow) of 20 times when scrolled away") }
        misses.forEach { say("FAIL " + $0) }
        let ok = misses.isEmpty && noArrow == 0
        say(ok ? "arrow scroll: 20 presses, all at the end" : "arrow scroll: \(misses.count) of \(20 - noArrow) presses stopped short")
        return ok ? 0 : 1
    }

    static func stackBench(_ value: (String) -> String?) -> Int32 {
        _ = NSApplication.shared
        let model = StackModel()
        let panel = KeyPanel(contentRect: NSRect(x: -10000, y: -10000, width: 480, height: 560),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AnyView(StackView(model: model).environmentObject(Conversation.shared)))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderFrontRegardless()
        say("dialog lines: \(DialogFeed.shared.lines.count)")
        func pass(_ bubble: Bool, _ dialog: Bool) -> Int {
            let t = Date()
            model.set(right: true, top: false, bubble: bubble, dialog: dialog, dialogHeight: 480)
            host.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            CATransaction.flush()
            return Int(Date().timeIntervalSince(t) * 1000)
        }
        _ = pass(true, false)
        wait(0.5) { false }
        var shows: [Int] = [], hides: [Int] = []
        for _ in 0..<5 {
            shows.append(pass(true, true)); wait(0.3) { false }
            hides.append(pass(true, false)); wait(0.3) { false }
        }
        say("show bubble+dialog ms: \(shows) · hide the dialog ms: \(hides) · lines now: \(DialogFeed.shared.lines.count)")
        // owner 30.11.2026: «the dialog jerks as a block opens»: the last lines with something to open opened and closed
        // by their click's own call, the panel's height following the dialog's as placeStack sets it (no taller than
        // `limit`); the heights the dialog reported in the 1.5 s after each click — more than one is a flap
        for limit: CGFloat in [480, 2000] {
            _ = pass(true, true)
            wait(0.5) { false }
            var runs: [String] = []
            for line in DialogFeed.shared.lines.suffix(15).filter({ !$0.detail.isEmpty }).suffix(3) {
                for _ in 0..<2 {
                    let before = FloatingUI.shared.fullReports.count
                    let opened = DialogFeed.shared.toggle(line.id)
                    let t = Date()
                    var shown = model.dialogHeight
                    while Date().timeIntervalSince(t) < 1.5 {
                        wait(0.02) { false }
                        let full = FloatingUI.shared.stackModel.dialogFull
                        let h = min(limit, full > 0 ? full : 200)
                        if abs(h - shown) > 0.5 {
                            shown = h
                            model.set(right: true, top: false, bubble: true, dialog: true, dialogHeight: h)
                            host.layoutSubtreeIfNeeded(); panel.displayIfNeeded()
                        }
                    }
                    let seen = FloatingUI.shared.fullReports.dropFirst(before).map { Int($0.rounded()) }
                    runs.append("\(opened ? "open" : "close") \(line.id): \(seen)")
                }
            }
            say("limit \(Int(limit)) — heights after each click: " + runs.joined(separator: " · "))
        }
        // a page of earlier lines (owner 30.11.2026: paging back was slow): the query, then the stack laid out and drawn
        _ = pass(true, true)
        var queries: [Int] = [], draws: [Int] = []
        for _ in 0..<3 where DialogFeed.shared.more {
            let t = Date()
            DialogFeed.shared.loadEarlier()
            queries.append(Int(Date().timeIntervalSince(t) * 1000))
            let d = Date()
            host.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
            draws.append(Int(Date().timeIntervalSince(d) * 1000))
            wait(0.3) { false }
        }
        say("earlier page query ms: \(queries) · laid out and drawn ms: \(draws) · lines now: \(DialogFeed.shared.lines.count)")
        if let path = value("--stack-bench"), !path.hasPrefix("--") {   // the shown stack as a picture
            _ = pass(true, true)
            wait(0.5) { false }
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
        return 0
    }

    /// --receipt-test: DeliveryReceipt.scan on transcripts made up in a temporary folder, rows as Claude Code writes them
    /// (seen 26–30.11.2026): no session, socket or real transcript is touched.
    /// --database-test: Database's calls on a temporary file, quiet (its deliberate failures stay out of app.log);
    /// Database.shared is never opened. The file and its -wal and -shm are removed after.
    static func databaseTest() -> Int32 {
        let path = NSTemporaryDirectory() + "clodex-database-\(UUID().uuidString).db"
        defer { for ext in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + ext) } }
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append(what) } }
        do {
            let db = Database(path: path, quiet: true)
            expect(db.run("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT NOT NULL, flag INTEGER, blob BLOB, note TEXT)"), "a good statement ran")
            let blob = Data([0, 1, 2, 255])
            let first = db.insert("INSERT INTO t (name, flag, blob, note) VALUES (?, ?, ?, ?)", ["a", true, blob, NSNull()])
            let second = db.insert("INSERT INTO t (name, flag, blob, note) VALUES (?, ?, ?, ?)", ["b", false, Data(), Date()])
            expect(first != nil && second == first.map { $0 + 1 }, "an insert gives its new row's id: \(String(describing: first)), \(String(describing: second))")
            expect(db.insert("INSERT INTO t (name) VALUES (?)", [nil]) == nil, "a failing insert gives nil, not an older row's id")
            expect(!db.run("NOT A STATEMENT"), "a bad statement is told as not run")
            expect(!db.run("INSERT INTO t (name) VALUES (?)", [NSNull()]), "a failing step is told as not run")
            let rows = db.query("SELECT name, flag, blob, note FROM t ORDER BY id")
            expect(rows.count == 2, "two rows kept: \(rows.count)")
            if rows.count == 2 {
                expect(rows[0]["flag"] as? Int64 == 1 && rows[1]["flag"] as? Int64 == 0, "a Bool kept as 1 and 0")
                expect(rows[0]["blob"] as? Data == blob && rows[1]["blob"] as? Data == Data(), "Data kept as a blob, an empty one too")
                expect(rows[0]["note"] is NSNull, "NSNull bound as NULL")
                expect(rows[1]["note"] is NSNull, "an unknown type bound as NULL")
            }
            expect(db.addColumns("t", [("extra", "TEXT NOT NULL DEFAULT ''")]) == ["extra"], "a missing column added")
            expect(db.addColumns("t", [("extra", "TEXT NOT NULL DEFAULT ''")]).isEmpty, "a column added once")
            // an ALTER that fails (here: NOT NULL without a default) is not reported as added
            expect(db.addColumns("t", [("bad", "TEXT NOT NULL"), ("more", "INTEGER NOT NULL DEFAULT 0")]) == ["more"],
                   "only the columns really added are reported")
            // a notice handed to a turn and closed untold meanwhile is found; one told or still waiting is not (03.12.2026)
            expect(db.run("INSERT INTO notices (id, at, cause, text, told_at, reason) VALUES (1, 5, 'watching ended', 'Another hour?', 9, 'watching started again'), " +
                          "(2, 5, 'done', 'Told.', 9, ''), (3, 5, 'done', 'Waits.', NULL, ''), (4, 5, 'done', 'Checked, then told.', 9, 'no: still news')"),
                   "the notices written")
            let closed = Notices.closedUntold([1, 2, 3, 4], in: db)
            expect(closed.map(\.notice.id) == [1] && closed.first?.reason == "watching started again" && closed.first?.notice.cause == "watching ended",
                   "only the notice closed untold is settled: \(closed.map(\.notice.id))")
            expect(Notices.closedUntold([], in: db).isEmpty, "no notices handed, none settled")
        }
        failed.forEach { say("FAIL \($0)") }
        say(failed.isEmpty ? "database: all checks passed" : "database: \(failed.count) failed")
        return failed.isEmpty ? 0 : 1
    }

    static func receiptTest() -> Int32 {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clodex-receipt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("chat.jsonl"), uuid = UUID().uuidString.lowercased()
        let text = "A task from your user, passed on by Clodex.\n\nTask: check the \"receipt\" «now»"
        func row(_ o: [String: Any]) -> String { String(decoding: JSON.data(o, options: []), as: UTF8.self) + "\n" }
        let other = row(["type": "assistant", "uuid": UUID().uuidString.lowercased(), "message": ["content": "working"]])
        let enqueue = row(["type": "queue-operation", "operation": "enqueue", "content": text])
        let taken = row(["type": "user", "uuid": UUID().uuidString.lowercased(),
                         "origin": ["kind": "peer", "from": "Clodex for Mac", "verifiedPeerPid": 1, "msg_id": uuid]])
        let attached = row(["type": "attachment", "attachment": ["type": "queued_command", "prompt": text,
                                                                  "origin": ["kind": "peer", "msg_id": uuid]]])
        let oldStyle = row(["type": "user", "uuid": uuid])
        let otherQueue = row(["type": "queue-operation", "operation": "enqueue", "content": "Another message"])
        var failed: [String] = []
        func check(_ name: String, _ content: String, from: UInt64 = 0, _ want: DeliveryReceipt.Seen) -> UInt64 {
            try? Data(content.utf8).write(to: file)
            let (seen, next) = DeliveryReceipt.scan(file, from: from, uuid: uuid, text: text)
            if seen != want { failed.append("\(name): \(seen), not \(want)") }
            return next
        }
        _ = check("idle chat", other + enqueue + taken, .taken)
        _ = check("older Claude Code", other + oldStyle, .taken)
        let queuedAt = check("busy chat", other + enqueue + other, .queued)
        _ = check("busy chat, taken at a tool result", other + enqueue + other + attached, from: queuedAt, .taken)
        _ = check("another message only", other + otherQueue, .nothing)
        _ = check("receipt before the mark", taken + other, from: UInt64(taken.utf8.count), .nothing)
        let half = String(taken.dropLast(20))
        let halfAt = check("receipt half written", other + half, .nothing)
        if halfAt != UInt64(other.utf8.count) { failed.append("half a line: next \(halfAt), not \(other.utf8.count)") }
        _ = check("receipt finished", other + taken, from: halfAt, .taken)
        _ = check("rewritten shorter", taken, from: 1_000_000, .taken)
        failed.forEach { say("FAIL \($0)") }
        say(failed.isEmpty ? "receipt: taken, queued, half a line, another message, rewritten" : "receipt: \(failed.count) failed")
        return failed.isEmpty ? 0 : 1
    }
}
