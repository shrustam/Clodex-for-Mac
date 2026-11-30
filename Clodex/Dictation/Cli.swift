import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import SwiftUI

/// Hidden runs of the app's binary for checks without the microphone and the window (the app itself is not touched):
///   Clodex.app/Contents/MacOS/Clodex --download gigaam-v3-ru     a catalog model through the app's ModelDownloads
///   Clodex.app/Contents/MacOS/Clodex --transcribe file.wav [--model id] [--whole] [--shared]
///   Clodex.app/Contents/MacOS/Clodex --plain-errors   what is said of a failed model call (a timeout, no connection, HTTP 500)
///   Clodex.app/Contents/MacOS/Clodex --gather-last-test   the last gathering's state (cut by a restart, finished) as summary tells it
///   Clodex.app/Contents/MacOS/Clodex --form-questions <session id>   the questions that chat's question form waits on
///   Clodex.app/Contents/MacOS/Clodex --topic-check   the notices' judge on the dialog's last lines: is the discussion still open
///   Clodex.app/Contents/MacOS/Clodex --session-watch [minutes]   the sessions' turns of the last minutes judged as the watch does, nothing told
///   Clodex.app/Contents/MacOS/Clodex --mac-status [cpu memory disk network power]   the tool mac_status (all without sections)
///   Clodex.app/Contents/MacOS/Clodex --code-history '{"action":"log","repo":"…"}'   the tool code_history with these arguments
///   Clodex.app/Contents/MacOS/Clodex --open-page-check   the tool open_page's checks (owner's turn, outside text, scheme), nothing opened
///   Clodex.app/Contents/MacOS/Clodex --catalogs   the speech catalogs fetched from the repository now, then listed
///   Clodex.app/Contents/MacOS/Clodex --snapshot out.png [--tab dictation|ai|prompts|updates|update-problem|developer|executors|sessions|watch]
///                                                                 that tab (the session list, the watch window) drawn off screen
///   Clodex.app/Contents/MacOS/Clodex --stack-bench [stack.png]    the bubble and the dialog shown and hidden off screen: ms;
///                                                                 the heights after a click opening a block (one each)
///   Clodex.app/Contents/MacOS/Clodex --transcript-search "<words>" [--from T --to T]   the kept history searched
///   Clodex.app/Contents/MacOS/Clodex --crash-test exception|trap   a crash's records (last-crash.txt, its .signal file)
///   Clodex.app/Contents/MacOS/Clodex --hold-sign-ins | --restore-sign-ins   sign-ins aside in the secrets file and back
///   Clodex.app/Contents/MacOS/Clodex --tts-golden <tests folder>   TextNorm and G2p against the shared golden files
///   Clodex.app/Contents/MacOS/Clodex --say-to-file "text" out.wav [--show-phonemes]   the chosen voice into a file
///   Clodex.app/Contents/MacOS/Clodex --session-start-hook claude|codex   the agents' SessionStart hook (ExecutorMap)
///   Clodex.app/Contents/MacOS/Clodex --edit-hook claude                  Claude's PostToolUse hook of file edits (AreaClaims)
///   Clodex.app/Contents/MacOS/Clodex --send-to <session id> "task"       a task into that Claude or Codex session
///   Clodex.app/Contents/MacOS/Clodex --watch                            new dialog lines, corrector pairs and notable log lines, while the menu's watching lasts
///   Clodex.app/Contents/MacOS/Clodex --choices-suggest "answer"        the answers the quick model gives to the question an
///                                                                        answer ends with (the check when offer_choices was forgotten)
///   Clodex.app/Contents/MacOS/Clodex --button-size-test [out.png]     the button half as wide outside a conversation, full in
///                                                                        one (out-idle.png, out-active.png)
///   Clodex.app/Contents/MacOS/Clodex --tool-detail-test               a tool line's details from arguments of every JSON kind
///   Clodex.app/Contents/MacOS/Clodex --escalation-test                a Codex call asking to run outside the sandbox: reason, command, question
///                                                                        (a Bool or a number must not raise an exception)
///   Clodex.app/Contents/MacOS/Clodex --told-bubble-test out.png        a notice and a question told: the icon by the time in the
///                                                                        bubble's bottom corner (out-notice.png, out-question.png)
///   Clodex.app/Contents/MacOS/Clodex --stop-tip-test                   the button's cross tip: stop speaking, cancel the request,
///                                                                        end the dictation, end the conversation; none when off
///   Clodex.app/Contents/MacOS/Clodex --receipt-test                    a task's receipt read from made-up transcripts in a
///                                                                        temporary folder: taken, queued, a line half written,
///                                                                        another message, a rewritten file (nothing is sent)
///   Clodex.app/Contents/MacOS/Clodex --metronome-test                  the metronome silent while the voice speaks, on after
///                                                                        it while thinking goes on, off at the turn's end (silent, ~2 s)
///   Clodex.app/Contents/MacOS/Clodex --draft-buttons-test out.png      the draft's three buttons: in a row in a low bubble, in a
///                                                                        column in a tall one (out-row.png, out-column.png; the draft kept)
///   Clodex.app/Contents/MacOS/Clodex --choices-test [out.png]           offer_choices' answers cleaned; with a path, the bubble
///                                                                        with two answers drawn (nothing is sent)
///   Clodex.app/Contents/MacOS/Clodex --text-block-test [out.png]        show_text's block under the answer, fenced code boxed,
///                                                                        a long answer's tail boxed, nothing of a block said,
///                                                                        a block without an answer and in a notice; with a path,
///                                                                        a closed and an open block drawn at 100 % and 300 %
///                                                                        (nothing written to the dialog, nothing said)
///   Clodex.app/Contents/MacOS/Clodex --dialog-scale-test [out.png]     the window's size: limits, steps, height, the voice
///                                                                        settings, the bubble's width and height at a scale;
///                                                                        with a path, the dialog drawn at 140 % (the size put back)
///   Clodex.app/Contents/MacOS/Clodex --cursor-test                     the resize pointer shown by an inactive app (the corner)
///   Clodex.app/Contents/MacOS/Clodex --bubble-fit-test                 the bubble's height for short, long and cleared drafts
///   Clodex.app/Contents/MacOS/Clodex --prompt-parts-test               Clodex's prompt: the built-in general rules, then the
///                                                                        personal ones saved and read back (the user's own put back)
///   Clodex.app/Contents/MacOS/Clodex --watch-prompt-test               the Watching Prompt: the user's own lines after the
///                                                                        built-in rules, old default lines dropped, cleared
///                                                                        (the user's own lines put back)
///   Clodex.app/Contents/MacOS/Clodex --session-find "<name>"            the sessions give_task's session fits and what a task
///                                                                        would do there (nothing is sent)
///   Clodex.app/Contents/MacOS/Clodex --session-find-test                 the by-name lookup's rules on made-up sessions
///   Clodex.app/Contents/MacOS/Clodex --compact-session-check "<name>"   what compact_session would do with that session
///   Clodex.app/Contents/MacOS/Clodex --compact-session "<name>"         that Codex session compacted now (irreversible)
///   Clodex.app/Contents/MacOS/Clodex --routing-shadow [hours]            the shadow routing's rows and agreement (24 h)
///   Clodex.app/Contents/MacOS/Clodex --routing-try <folder> "task" [tool] [--no-holders]   that row (ask_codex, give_task,
///                                                                        hand_fix_to_agent; as if nobody held the area), not kept;
///                                                                        with --actual <id> --at <ms>: its verdict against where it went
///   Clodex.app/Contents/MacOS/Clodex --routing-judge [hours]             the shadow rows' verdicts, judged again (24 h)
///   Clodex.app/Contents/MacOS/Clodex --routing-test                      the shadow routing's rules without a model
///   Clodex.app/Contents/MacOS/Clodex --update-check [folder]             the version and what of the fetched main the
///                                                                        checkout lacks (no model, no fetch)
///   Clodex.app/Contents/MacOS/Clodex --correct "text"                    the corrector's answer (or its error)
///   Clodex.app/Contents/MacOS/Clodex --fix-task "problem"                the task a fix is handed over with
///   Clodex.app/Contents/MacOS/Clodex --echo-test                          the microphone with echo cancellation, 2 s
///   Clodex.app/Contents/MacOS/Clodex --fragments "text"                   the subtitle pieces an answer is said in
///   Clodex.app/Contents/MacOS/Clodex --compact-check                      the saved context compacted (not kept)
///   MCP_KEY=… Clodex.app/Contents/MacOS/Clodex --mcp-tools URL [--call NAME JSON]   an MCP server's tools, one call
///   Clodex.app/Contents/MacOS/Clodex --mcp-check                          the MCP tools the model gets
///   Clodex.app/Contents/MacOS/Clodex --questions-test add|check|own|clear|list   test open questions (answers never sent)
///   Clodex.app/Contents/MacOS/Clodex --questions-scan [days]   one look over the changed sessions for open questions (3 days)
///   Clodex.app/Contents/MacOS/Clodex --questions-review [--dry] [--ids 1,2]   open questions checked in their sessions
///       (--dry: verdicts only, nothing changed; --ids: these questions whatever their state, all their later lines)
///   Clodex.app/Contents/MacOS/Clodex --questions-review-test [model]   the review's checks on made-up sessions (model: its verdicts too)
///   Clodex.app/Contents/MacOS/Clodex --read-session <executor|session id> [words]   what read_session gives the model
///   Clodex.app/Contents/MacOS/Clodex --notices-test     the notices' queue: kept, waiting, told; each names its project
///   Clodex.app/Contents/MacOS/Clodex --first-dialog-test [folder …]   the first dialog's steps on a test key, the
///       questions' estimate, the executor that would be offered for each folder, the routes of undelivered answers
///       (read only: nothing is saved, sent or started)
///   Clodex.app/Contents/MacOS/Clodex --corrector-test    the corrector's guard against letters of another script
///   Clodex.app/Contents/MacOS/Clodex --received-test     the bubble's «Received …» line of a notice told (today, yesterday, older); when a notice came, as said
///   Clodex.app/Contents/MacOS/Clodex --session-link-test [stack.png]   the dialog lines' session ids (kept, refused, in the
///       database and the history file); with a path, the stack drawn with two lines about a session (taken out after)
///   Clodex.app/Contents/MacOS/Clodex --voice-gender      the speaking voice's gender and the line the dialog gets about it
///   Clodex.app/Contents/MacOS/Clodex --usage [days]       Clodex's own model use (the dialog's tool usage)
///   Clodex.app/Contents/MacOS/Clodex --keyboard-test     the double/triple Shift's gesture rules and layout mirror
///   Clodex.app/Contents/MacOS/Clodex --codex-check [folder] [--thread id]   a tiny Codex task through the Codex app's queue («reply with the single
///       word: ok») in a scratch folder (/tmp/clodex-codex-check): a new thread the Codex app lists, or the next turn
///       of that thread, through the detached helper as a Codex job; waits for the turn, prints the thread, the last
///       message and whether Codex's session index lists it (its files in the folder; no job, the running Clodex not told)
///   Clodex.app/Contents/MacOS/Clodex --codex-turn <prefix> --cwd <folder> [--thread id] [--name n]   a Codex job's
///       detached helper (CodexTurn; CodexJobs starts it, the task on stdin)
/// --transcribe prints the phrases Silero VAD + the model hear in the file (OnnxSpeech, as the dictation), the load and recognition
/// times and the memory; --whole also the model on the whole file at once; --shared also the conversation's and the
/// dictation's OnnxSpeech over one SpeechModels model, fed the file at once (one instance, the same text from both).
enum Cli {
    static func run() -> Bool {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        // the edit hook first: it runs in every agent's file edit
        if args.count > 2, args[1] == AreaClaims.FLAG { exit(AreaClaims.runHook(agent: args[2])) }
        if let prefix = value(CodexTurn.FLAG) {
            exit(CodexTurn.run(prefix: prefix, cwd: value("--cwd") ?? NSHomeDirectory(), thread: value("--thread"), name: value("--name")))
        }
        if args.contains("--codex-check") {
            let folder = value("--codex-check").flatMap { $0.hasPrefix("--") ? nil : $0 } ?? "/tmp/clodex-codex-check"
            exit(codexCheck(folder, thread: value("--thread")))
        }
        if let agent = value(HookInstaller.FLAG) { exit(ExecutorMap.runHook(agent: agent)) }
        if args.contains("--compact-check") {
            // the saved context compacted as at the limit, shown, not kept
            var finished = false
            Task {
                let items = (try? Data(contentsOf: Brain.contextFile)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [[String: Any]] } ?? []
                let out = await Brain.shared.compacted(items)
                say("items \(items.count) → \(out.count)")
                say((out.first?["content"] as? String) ?? "")
                finished = true
            }
            wait(120) { finished }
            exit(0)
        }
        if let text = value("--fragments") { Speaker.fragments(text).forEach { say("· " + $0) }; exit(0) }
        if args.contains("--stopwords-test") {
            let failed = StopWords.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "stop words: all checks passed" : "stop words: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--routing-shadow") {
            let hours = value("--routing-shadow").flatMap(Double.init) ?? 24
            RoutingShadow.report(hours: hours).forEach(say)
            exit(0)
        }
        if let i = args.firstIndex(of: "--routing-try"), i + 2 < args.count {
            // the shadow row for a task to that folder, shown, not kept (no real routing; the quick model may be asked);
            // the reach is read only, nothing is sent or opened
            let tools = ["ask_codex", "give_task", "hand_fix_to_agent"]
            let tool = i + 3 < args.count && tools.contains(args[i + 3]) ? args[i + 3] : "ask_codex"
            var finished = false
            Task {
                let started = Date()
                let r = await RoutingShadow.shadow(tool: tool, task: args[i + 2], folder: args[i + 1], routed: nil, result: "",
                                                   holders: !args.contains("--no-holders"))
                say("tool: \(tool)\narea: \(r.area)\ncandidates: \(r.candidates)\nwould choose: \(r.chosen.isEmpty ? "none" : r.chosen) (\(r.reason))")
                say("reach: " + (r.reach?.line ?? "none chosen"))
                if let actual = value("--actual"), let at = value("--at").flatMap(Int64.init) {
                    let area = r.area.components(separatedBy: ", ").filter { !$0.isEmpty }.map(ExecutorMap.expand)
                    let v = RoutingShadow.judge(at: at, area: area, chosen: r.chosen, actual: actual, chosenReach: r.reach?.line ?? "",
                                                actualReach: RoutingShadow.reach(actual, .now()).line)
                    say("verdict: \(v.verdict): \(v.why)")
                }
                say("\(Int(Date().timeIntervalSince(started) * 1000)) ms")
                finished = true
            }
            wait(120) { finished }
            exit(0)
        }
        if args.contains("--routing-judge") {
            RoutingShadow.judge(redo: true, hours: value("--routing-judge").flatMap(Double.init) ?? 24).forEach(say)
            exit(0)
        }
        if args.contains("--update-check") {
            let i = args.firstIndex(of: "--update-check")!
            Updater.selfCheck(i + 1 < args.count ? args[i + 1] : nil).forEach { say($0) }
            exit(0)
        }
        if args.contains("--routing-test") {
            let failed = RoutingShadow.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "routing: all checks passed" : "routing: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--cursor-test") {
            // the resize pointer shown by an inactive app, as the dialog's corner needs it (the arrow put back)
            let failed = BackgroundPointer.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "cursor: all checks passed" : "cursor: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--corrector-test") {
            // the corrector's guard, without a model: a correction bringing in another script is refused
            let failed = Corrector.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "corrector: all checks passed" : "corrector: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--received-test") {
            // the time a notice told came, as the bubble shows it, on fixed clocks around midnight
            let failed = Notices.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "received: all checks passed" : "received: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--session-link-test") {
            let failed = SessionLink.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "session link: all checks passed" : "session link: \(failed.count) failed")
            if let path = value("--session-link-test"), !path.hasPrefix("--") {
                // two lines about a made-up chat at the dialog's end, drawn as stack-bench draws it, then deleted
                let mark = " (session-link-test)", id = "local_selftest-0001"
                Transcript.line("tool", "→ Executor · task" + mark, session: id)
                Transcript.line("assistant", "The executor finished the task and sent its report; the change is installed." + mark, session: id)
                DialogFeed.shared.reload()
                _ = stackBench { $0 == "--stack-bench" ? path : nil }
                Database.shared.run("DELETE FROM dialog WHERE text LIKE ?", ["%" + mark])
                say("drawn: \(path)")
            }
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--voice-gender") {
            // the voice that speaks now and the line about its grammatical gender the dialog's model gets
            let s = Speaker.shared
            say("voice: " + (s.ready ? s.chosenId : "macOS " + (Settings.shared.systemVoice.isEmpty ? "default" : Settings.shared.systemVoice))
                + ", gender: " + (s.gender ?? "not known"))
            say("line:" + (Brain.genderLine(s.gender).isEmpty ? " (none)" : Brain.genderLine(s.gender)))
            exit(0)
        }
        if args.contains("--usage") { say(Usage.tool(["days": Int(value("--usage") ?? "1") ?? 1])); exit(0) }
        if args.contains("--keyboard-test") {
            // the double and triple Shift without keys pressed: the gesture rules and the layout mirror
            let failed = ShiftGesture.selfTest() + Layouts.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say("accessibility: \(AXIsProcessTrusted() ? "allowed" : "not allowed"), layouts: " +
                (Layouts.pair().map { "\($0.0.name) ⇄ \($0.1.name)" } ?? "one"))
            say(failed.isEmpty ? "keyboard: all checks passed" : "keyboard: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--sync-hooks") { HookInstaller.sync(force: true); exit(0) }
        if args.contains("--watch-prompt-test") { exit(Watch.promptTest()) }
        if let said = value("--choices-suggest") {
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                do { say("answers: \(try await Brain.suggestChoices(said))") } catch { say("failed: \(error)") }
                done.signal()
            }
            while done.wait(timeout: .now() + 0.05) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            exit(0)
        }
        if args.contains("--tool-detail-test") {   // a tool line's details from arguments of every JSON kind
            let shown = Brain.shown(["open": true, "lines": 3, "ratio": 0.5, "list": [1, 2], "map": ["a": "b"], "query": "x", "none": NSNull()])
            let want = "lines: 3\nlist: [1,2]\nmap: {\"a\":\"b\"}\nnone: <null>\nopen: true\nquery: x\nratio: 0.5"
            say(shown == want ? "tool detail: every kind of argument shown" : "FAIL tool detail:\n\(shown)")
            exit(shown == want ? 0 : 1)
        }
        if args.contains("--escalation-test") {   // a Codex call asking to run outside the sandbox: its reason and command
            var failed: [String] = []
            let js = "const r = await tools.exec_command({workdir:\"/tmp\",cmd:`make build`,sandbox_permissions:\"require_escalated\",justification:\"Allow the build to read \\\"sysctl\\\"?\",yield_time_ms:1000});"
            if let e = CodexApp.escalation(in: js), e.reason == "Allow the build to read \"sysctl\"?", e.command == "make build" {} else { failed.append("exec JavaScript: \(String(describing: CodexApp.escalation(in: js)))") }
            let json = "{\"cmd\":\"git push\",\"sandbox_permissions\":\"require_escalated\",\"justification\":\"Push the fix?\"}"
            if let e = CodexApp.escalation(in: json), e.reason == "Push the fix?", e.command == "git push" {} else { failed.append("JSON arguments") }
            if CodexApp.escalation(in: "{\"cmd\":\"ls\"}") != nil { failed.append("a call in the sandbox taken as one") }
            let q = CodexTurn.approvalQuestion(("Push the fix?", "git push"), job: 7)
            if q != "Codex (Clodex's task, job 7) asks your permission in the Codex app (Allow or Deny there): Push the fix? Command: git push" { failed.append("question: \(q)") }
            say(failed.isEmpty ? "escalation: reason and command read from both kinds of call" : "FAIL escalation:\n" + failed.joined(separator: "\n"))
            exit(failed.isEmpty ? 0 : 1)
        }
        if let path = value("--told-bubble-test") {
            // owner 30.11.2026: a notice's bell and a question's mark by the time it came, in the bubble's bottom corner
            _ = NSApplication.shared
            let talk = Conversation.shared, ui = FloatingUI.shared
            let kept = UserDefaults.standard.string(forKey: Conversation.Key.lastReply)
            let model = ui.stackModel
            let host = NSHostingView(rootView: AnyView(StackView(model: model).environmentObject(talk)))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            for (name, text, icon) in [("notice", "The build session finished: the button is smaller outside a conversation.", "bell.fill"),
                                       ("question", "The app session asks whether to pause the recording while you speak.", "questionmark.circle.fill")] {
                talk.preview(text, received: "18:42", icon: icon)
                model.set(right: true, top: false, bubble: true, dialog: false, dialogHeight: 0)
                wait(0.6) { false }
                let height = FloatingUI.SIZE + model.bubbleExtra + 20
                host.frame = NSRect(x: 0, y: 0, width: 700, height: height)
                window.setContentSize(NSSize(width: 700, height: height))
                host.layoutSubtreeIfNeeded()
                wait(0.4) { false }
                let out = path.replacingOccurrences(of: ".png", with: "-\(name).png")
                if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                    say("drawn: \(out)")
                }
            }
            talk.preview(nil)
            if let kept { UserDefaults.standard.set(kept, forKey: Conversation.Key.lastReply) }
            exit(0)
        }
        if let path = value("--draft-buttons-test") {
            // owner 30.11.2026: in a tall bubble the three buttons one above the other in its bottom corner
            _ = NSApplication.shared
            let talk = Conversation.shared, ui = FloatingUI.shared
            let kept = talk.pending
            let model = ui.stackModel
            let host = NSHostingView(rootView: AnyView(StackView(model: model).environmentObject(talk)))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 900, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            var failed: [String] = []
            let texts = [("row", "Short draft to send"),
                         ("column", String(repeating: "A long draft said aloud, line after line, to see the bubble grow taller. ", count: 6))]
            for (name, text) in texts {
                talk.pending = text
                model.set(right: false, top: false, bubble: true, dialog: false, dialogHeight: 0)
                wait(0.6) { false }
                let height = FloatingUI.SIZE + model.bubbleExtra + 20
                host.frame = NSRect(x: 0, y: 0, width: 900, height: height)
                window.setContentSize(NSSize(width: 900, height: height))
                host.layoutSubtreeIfNeeded()
                wait(0.4) { false }
                let tall = FloatingUI.SIZE + model.bubbleExtra >= BubbleView.COLUMN
                if (name == "column") != tall { failed.append("\(name): bubble \(Int(FloatingUI.SIZE + model.bubbleExtra)) pt") }
                let out = path.replacingOccurrences(of: ".png", with: "-\(name).png")
                if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                    say("drawn: \(out) (bubble \(Int(FloatingUI.SIZE + model.bubbleExtra)) pt)")
                }
            }
            talk.pending = kept
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "draft buttons: a row when low, a column when tall" : "draft buttons: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--button-size-test") {   // the button small outside a conversation, big in one
            let path = i + 1 < args.count ? args[i + 1] : NSTemporaryDirectory() + "button.png"
            let side = FloatingUI.SIZE + 16
            let view = ButtonView(frame: NSRect(x: 0, y: 0, width: side, height: side))
            var failed: [String] = []
            for (name, active) in [("idle", false), ("active", true)] {
                view.updateConversation(active: active, state: .listening)
                let want = active ? FloatingUI.SIZE : FloatingUI.IDLE_SIZE
                if view.diameter != want || view.emoji.frame != view.circleRect { failed.append("\(name): \(view.diameter) pt") }
                let out = path.replacingOccurrences(of: ".png", with: "-\(name).png")
                if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                    say("drawn: \(out) (\(Int(view.diameter)) pt)")
                }
            }
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "button: \(Int(FloatingUI.IDLE_SIZE)) pt idle, \(Int(FloatingUI.SIZE)) pt in a conversation" : "button size: failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--receipt-test") { exit(receiptTest()) }
        if args.contains("--stop-tip-test") {   // the button's cross tip: what a click stops in each state
            let cases: [(Bool, Conversation.State, Bool, Bool, String?)] = [
                (true, .listening, false, false, "Stop speaking"), (false, .speaking, true, false, "Stop speaking"),
                (false, .thinking, true, false, "Cancel the request"), (false, .listening, true, false, "End the conversation"),
                (false, .listening, true, true, "End the dictation, start the conversation"), (false, .listening, false, false, nil),
                (false, .listening, false, true, "End the dictation, start the conversation"), (true, .listening, false, true, "Stop speaking")]
            let failed = cases.filter { FloatingUI.stopTip(speaking: $0.0, state: $0.1, active: $0.2, dictating: $0.3) != $0.4 }
            failed.forEach { say("FAIL speaking=\($0.0) state=\($0.1) active=\($0.2) dictating=\($0.3)") }
            say(failed.isEmpty ? "stop tip: speech, request, dictation, conversation; none when off" : "stop tip: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--metronome-test") {
            let cues = Cues.shared
            cues.silent = true   // not heard over the running app's metronome (30.11.2026: two at once)
            var steps: [String] = []
            cues.thinkStart(); wait(0.5) { false }; steps.append("thinking \(cues.ticking)")
            cues.voice(true); wait(0.5) { false }; steps.append("speaking \(cues.ticking)")
            cues.voice(false); wait(0.5) { false }; steps.append("after the voice \(cues.ticking)")
            cues.thinkStop(); steps.append("turn ended \(cues.ticking)")
            cues.voice(true); cues.thinkStart(); steps.append("a turn begun while speaking \(cues.ticking)")
            cues.voice(false); wait(0.3) { false }; steps.append("its voice ended \(cues.ticking)")
            cues.thinkStop(); cues.voice(false); steps.append("all ended \(cues.ticking)")
            let ok = steps.map { $0.hasSuffix("true") } == [true, false, true, false, false, true, false]
            say(steps.joined(separator: " · "))
            say(ok ? "metronome: never over the voice" : "FAIL metronome")
            exit(ok ? 0 : 1)
        }
        if args.contains("--choices-test") {
            let cases: [([Any], [String])] = [
                (["Yes, send it", "Not now"], ["Yes, send it", "Not now"]),
                (["  Yes ", "", "yes", "No", 3, "Later", "Maybe", "Fifth"], ["Yes", "No", "Later", "Maybe"]),
                ([String(repeating: "x", count: 60)], [String(repeating: "x", count: 40)]),
                ([], []),
            ]
            var failed = cases.filter { Brain.choices($0.0) != $0.1 }.map { "\($0.0) gave \(Brain.choices($0.0))" }
            let talk = Conversation.shared
            talk.choices = ["Yes, send it", "Not now"]
            talk.choose("Something else")   // not offered: nothing is sent, the answers stay
            if talk.choices.count != 2 { failed.append("an answer not offered was taken") }
            // their life: the question is Clodex's first answer after the offer; the owner's line or the answer to his
            // request ends them, a notice told meanwhile does not (no line written)
            let last = Transcript.lastId()
            talk.offer(["Yes", "No"])
            if !talk.choices.isEmpty { failed.append("shown before their message") }
            talk.lineAdded(last + 1, kind: "tool")
            if !talk.choices.isEmpty { failed.append("shown after a tool line, before their message") }
            talk.lineAdded(last + 2, kind: "assistant")
            if talk.choices != ["Yes", "No"] { failed.append("gone before their question was asked") }
            talk.lineAdded(last + 3, kind: "user")
            if !talk.choices.isEmpty { failed.append("kept after the owner's answer") }
            talk.offer(["Yes", "No"])
            talk.lineAdded(last + 2, kind: "assistant")
            talk.lineAdded(last + 3, kind: "assistant")
            if talk.choices != ["Yes", "No"] { failed.append("gone with a notice told over the question") }
            talk.lineAdded(last + 4, kind: "assistant", answering: true)
            if !talk.choices.isEmpty { failed.append("kept after the answer to a newer request") }
            // after a restart: back only while their question is the last line
            UserDefaults.standard.set(["options": ["Yes", "No"], "after": last - 1, "question": last], forKey: Conversation.CHOICES)
            talk.restoreChoices()
            if talk.choices != ["Yes", "No"] { failed.append("not back while their question is the last line") }
            talk.choices = []
            UserDefaults.standard.set(["options": ["Yes", "No"], "after": last - 2, "question": last - 1], forKey: Conversation.CHOICES)
            talk.restoreChoices()
            if !talk.choices.isEmpty || UserDefaults.standard.object(forKey: Conversation.CHOICES) != nil { failed.append("back for a question no longer last") }
            UserDefaults.standard.removeObject(forKey: Conversation.CHOICES)
            // rows: side by side while they fit, then on to the next row
            let long = ["Yes, send it to the executor now", "No, change the message first", "Later today", "Never"]
            let r1 = ChoiceRow.rows(["Yes", "No"], width: 376).count, r2 = ChoiceRow.rows(long, width: 376).count, r3 = ChoiceRow.rows(long, width: 150).count
            say("rows: 2 short → \(r1), 4 long → \(r2), narrow → \(r3)")
            if r1 != 1 || r2 < 2 || r3 != 4 { failed.append("rows \(r1) \(r2) \(r3)") }
            talk.choices = long
            if let path = value("--choices-test"), !path.hasPrefix("--") {
                // the dialog's last line as their question: the answers drawn under it, in the list (owner 30.11.2026)
                talk.offer(long, question: Transcript.lastId())
                UserDefaults.standard.removeObject(forKey: Conversation.CHOICES)   // not brought back in the app
                _ = stackBench { $0 == "--stack-bench" ? path : nil }
                say("drawn: \(path)")
                // the dialog hidden: shrunk to its last question and the answers under it, the same list (owner 30.11.2026)
                if FloatingUI.choicesLine != Transcript.lastId() { failed.append("the last line's answers not shown") }
                let model = StackModel()
                model.set(right: true, top: false, bubble: true, dialog: true, dialogHeight: 220)
                let host = NSHostingView(rootView: AnyView(StackView(model: model).environmentObject(talk)))
                host.frame = NSRect(x: 0, y: 0, width: 640, height: 320)
                let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 640, height: 320), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                wait(1) { false }
                let hidden = path.replacingOccurrences(of: ".png", with: "-dialog-hidden.png")
                if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: hidden))
                    say("drawn: \(hidden)")
                }
            }
            talk.choices = []
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "choices: cleaned, at most 4 of 40 characters, only offered ones taken" : "choices: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--text-block-test") {
            let out = value("--text-block-test").flatMap { $0.hasPrefix("--") ? nil : $0 }
            exit(MainActor.assumeIsolated { textBlockTest(out) })
        }
        if args.contains("--dialog-scale-test") {
            // the user's own size put back before exit() (a defer does not run then)
            let own = UserDefaults.standard.object(forKey: DialogScale.KEY), ownHeight = UserDefaults.standard.object(forKey: DialogScale.HEIGHT_KEY)
            func putBack() {
                if let own { UserDefaults.standard.set(own, forKey: DialogScale.KEY) } else { UserDefaults.standard.removeObject(forKey: DialogScale.KEY) }
                if let ownHeight { UserDefaults.standard.set(ownHeight, forKey: DialogScale.HEIGHT_KEY) } else { UserDefaults.standard.removeObject(forKey: DialogScale.HEIGHT_KEY) }
            }
            var failed: [String] = []
            func check(_ name: String, _ got: CGFloat, _ want: CGFloat) { if abs(got - want) > 0.001 { failed.append("\(name): \(got), not \(want)") } }
            check("normal", DialogScale.set(1, why: "test"), 1)
            // any width up to the screen's (owner 30.11.2026), the text with it
            let widest = (DialogScale.top * 20).rounded(.down) / 20
            check("too big: the screen's width", DialogScale.set(9, why: "test"), widest)
            check("wide window", DialogScale.width, 400 * widest)
            if widest < 2 { failed.append("the widest window only \(400 * widest) pt") }
            check("too small", DialogScale.set(0.1, why: "test"), 0.5)
            check("rounded", DialogScale.set(1.234, why: "test"), 1.25)
            DialogScale.set(1, why: "test"); DialogScale.step(DialogScale.STEP, why: "test")
            check("⌘+", DialogScale.value, 1.1)
            check("width", DialogScale.width, 440)
            let out = MainActor.assumeIsolated { SelfSettings.change(["dialog_scale": "-0.2"], confirmed: false, outside: false) }
            check("voice step", DialogScale.value, 0.9)
            if !out.contains("0.9") { failed.append("voice answer: \(out)") }
            // the window's height: the owner's, at least 200, within the room; 0 — 40 % of the screen beyond the row
            check("height too small", DialogScale.setHeight(100, why: "test"), 200)
            check("height", DialogScale.setHeight(500.4, why: "test"), 500)
            check("height in the room", DialogScale.windowHeight(screen: 900, room: 300), 300)
            let voiced = MainActor.assumeIsolated { SelfSettings.change(["dialog_height": 0], confirmed: false, outside: false) }
            check("height by voice, default", DialogScale.windowHeight(screen: 900, room: 2000), 900 * 0.4 + FloatingUI.SIZE + 20)
            if !voiced.contains("dialog_height") { failed.append("voice height answer: \(voiced)") }
            // the bubble no wider than the window leaves it, its text growing with the scale
            let long = String(repeating: "a longer sentence of the answer ", count: 6)
            let room1 = 400 - FloatingUI.SIZE - FloatingUI.SIDE_GAP - 24, room15 = 600 - FloatingUI.SIZE - FloatingUI.SIDE_GAP - 24
            check("bubble width at 100 %", BubbleView.width(long, scale: 1, room: room1), room1)
            check("bubble width at 150 %", BubbleView.width(long, scale: 1.5, room: room15), room15)
            if BubbleView.width("Yes", scale: 1.5, room: room15) > 80 { failed.append("short bubble at 150 % wider than its word") }
            let tall1 = BubbleView.extra(long, width: room1, scale: 1), tall15 = BubbleView.extra(long, width: room15, scale: 1.5)
            if tall15 <= tall1 { failed.append("bubble at 150 % not taller: \(tall15) vs \(tall1)") }
            check("one line at 100 %", BubbleView.extra("Yes", width: 160, scale: 1), 0)
            check("empty draft at 140 % as tall as the button", BubbleView.extra("", width: 160, scale: 1.4), 0)
            say("bubble: \(Int(room1)) pt wide and +\(Int(tall1)) pt at 100 %, \(Int(room15)) pt and +\(Int(tall15)) pt at 150 %")
            if let path = value("--dialog-scale-test"), !path.hasPrefix("--") {
                DialogScale.set(1.4, why: "test")
                _ = stackBench { $0 == "--stack-bench" ? path : nil }
                say("drawn at 140 %: \(path)")
            }
            failed.forEach { say("FAIL \($0)") }
            putBack()
            say(failed.isEmpty ? "dialog scale: 50 % to the screen's width, 5 % steps, ⌘± and the voice setting move it; the height is kept; the bubble fits the window" : "dialog scale: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--bubble-fit-test") {
            // the bubble's text width as BubbleView gives it: one line's width, 160…560
            func width(_ t: String) -> CGFloat { min(560, max(160, (t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width + 24)) }
            let short = "Send it", two = String(repeating: "word ", count: 30), long = String(repeating: "a longer sentence of the draft ", count: 40)
            let sizes = [("", BubbleView.extra("", width: width(""))), ("short", BubbleView.extra(short, width: width(short))),
                         ("two lines", BubbleView.extra(two, width: width(two))), ("long", BubbleView.extra(long, width: width(long))),
                         ("lines typed", BubbleView.extra("a\nb\nc\nd\ne", width: width("a")))]
            sizes.forEach { say("\($0.0): +\(Int($0.1)) pt") }
            let ok = sizes[0].1 == 0 && sizes[1].1 == 0 && sizes[2].1 == 0 && sizes[3].1 > 100 && sizes[4].1 > 40
            say(ok ? "bubble fit: short and cleared drafts fit the button, longer ones grow" : "FAIL bubble fit")
            exit(ok ? 0 : 1)
        }
        if args.contains("--prompt-parts-test") { exit(MainActor.assumeIsolated { promptPartsTest() }) }
        if args.contains("--watch") { exit(Watch.run()) }   // the floating menu's «Watch Clodex», in a Claude session's Monitor
        if let i = args.firstIndex(of: "--send-to"), i + 2 < args.count {
            // an agent session hands a task to an executor (ExecutorMap): Codex has no SendMessage
            guard let s = Executors.find(args[i + 1]) else { say("no agent session \(args[i + 1]) on this Mac"); exit(2) }
            do { let queued = try Executors.send(args[i + 2], to: s, strongOnly: false); say((queued ? "queued for " : "sent to ") + s.title) } catch { say("not sent: \(error)"); exit(1) }
            exit(0)
        }
        if args.contains("--session-find-test") {
            var failed: [String] = []
            func check(_ ok: Bool, _ what: String) { if !ok { failed.append(what) }; say((ok ? "ok    " : "FAIL  ") + what) }
            check(Executors.fit("What we did?", "what we did") == 3, "the same title, case and punctuation aside")
            check(Executors.fit("Reports", "Weekly reports check") == 2, "a phrase of the title")
            check(Executors.fit("Continue the approved publication of the prepared site", "Continue the approved publication of the prepared…") == 2, "a title cut with an ellipsis")
            check(Executors.fit("weekly report", "Weekly reports check") == 1, "every word in another form")
            check(Executors.fit("Cl", "Clodex") == 0 && Executors.fit("report", "Notes") == 0, "no fit")
            let chat = AgentSession(kind: .claude, id: "local_test-1", cli: "c1", title: "What we did", cwd: "/tmp", model: "opus",
                                    updated: Date(), open: true)
            let thread = AgentSession(kind: .codex, id: "00000000-0000-0000-0000-000000000001", cli: "00000000-0000-0000-0000-000000000001",
                                      title: "What we did today", cwd: "/tmp", model: "", updated: Date(), open: true)
            var shown: [String] = []
            let bypass = { (_: AgentSession) in SessionState.Blocked.of(record: ["permissionMode": "bypassPermissions"])?.why }
            let none = Brain.namedHeld("Nothing", [], open: false, why: { _ in nil }, show: { shown.append($0.id) }) ?? ""
            check(none.hasPrefix("Not sent yet: no session named") && shown.isEmpty, "none fits: nothing sent, no new session")
            let two = Brain.namedHeld("what we did", [chat, thread], open: false, why: { _ in nil }, show: { shown.append($0.id) }) ?? ""
            check(two.contains("2 sessions fit") && two.contains(chat.id) && two.contains(thread.id) && shown.isEmpty, "several fit: listed with ids, the owner asked")
            let refused = Brain.namedHeld("What we did", [chat], open: false, why: bypass, show: { shown.append($0.id) }) ?? ""
            check(refused.contains("Bypass permissions") && refused.contains("bottom of that session") && refused.contains("open_chat true") && shown.isEmpty,
                  "a Bypass chat: refused, what to switch, the chat offered to open")
            let opened = Brain.namedHeld("What we did", [chat], open: true, why: bypass, show: { shown.append($0.id) }) ?? ""
            check(opened.contains("is opened") && shown == [chat.id], "open_chat: exactly the named chat shown, nothing sent")
            check(Brain.namedHeld("What we did", [chat], open: false, why: { _ in nil }, show: { shown.append($0.id) }) == nil, "one that takes it: it goes")
            // the session state's rules, from made-up rows (SessionState): what each caller reads of them
            func row(_ status: String, _ waiting: String = "") -> [String: Any] { ["status": status, "waitingFor": waiting] }
            let idle = SessionState.chat(row("idle")), idleWaits = SessionState.chat(row("idle", "approve"))
            let form = SessionState.chat(row("waiting", "approve")), waitingBare = SessionState.chat(row("waiting"))
            check(idle.kind == .idle && !idle.queued, "an idle chat: the task starts at once")
            check(idleWaits.kind == .idle && idleWaits.queued && idleWaits.waitingFor == "approve",
                  "an idle row waiting for its user: idle for the routing, queued for the send, waiting for read_session")
            check(form.kind == .form && form.queued && waitingBare.kind == .busy && SessionState.chat(row("busy")).kind == .busy,
                  "a question form only with the waiting status and what it waits for; any other status busy")
            check(SessionState.Blocked.of(record: ["scheduledTaskId": "t", "permissionMode": "bypassPermissions"]) == .scheduled
                  && SessionState.Blocked.of(record: ["permissionMode": "default"]) == nil, "a scheduled task's chat before Bypass; a plain one takes messages")
            let blocked = SessionState(kind: .refuses, reach: .no, reason: SessionState.Blocked.bypass.why)
            check(blocked.refusal(.claude)?.contains("Bypass") == true
                  && SessionState(kind: .archived, reach: .no, reason: "archived in Claude Desktop").refusal(.claude) == nil,
                  "a Claude chat refused only for what it is made to refuse")
            let codexState = { (kind: SessionState.Kind, reach: SessionState.Reach) in SessionState(kind: kind, reach: reach, reason: "r") }
            check(codexState(.archived, .no).refusal(.codex)?.contains("unarchive") == true && codexState(.loadedElsewhere, .no).refusal(.codex)?.hasPrefix("r: close") == true
                  && codexState(.busy, .yes).refusal(.codex) == nil && SessionState(kind: .busy, reach: .yes, reason: "r", never: true).refusal(.codex)?.contains("«never»") == true,
                  "a Codex thread refused: archived, held elsewhere, approvals «never» first; a busy one takes it")
            let turn = { (quiet: Double, onCall: Bool, escalated: Bool) in
                SessionState.turn(.init(running: true, quiet: quiet, onCall: onCall, escalated: escalated)).kind
            }
            check(turn(30, false, true) == .approval && turn(30, true, false) == .busy && turn(61, true, false) == .approval && turn(61, false, false) == .busy,
                  "a turn waits for an approval: an escalation after 20 s, any call after a minute")
            // by id on this Mac's own records: the one chat's file only, the same session as the full list finds
            if let real = Executors.quickList().first(where: { $0.kind == .claude }) {
                let began = Date(), found = Executors.find(real.id), ms = Int(Date().timeIntervalSince(began) * 1000)
                check(found?.cli == real.cli && found?.title == real.title && found?.open == real.open && ms < 100,
                      "a real chat by its id: the same as the full list, \(ms) ms")
            }
            say(failed.isEmpty ? "session-find: all checks passed" : "session-find: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if let i = args.firstIndex(where: { $0 == "--compact-session-check" || $0 == "--compact-session" }), i + 1 < args.count {
            let found = Executors.named(args[i + 1])
            say(found.isEmpty ? "no session fits" : Executors.listed(found, limit: 40))
            guard found.count == 1, let s = found.first else {
                say(found.count > 1 ? "would not compact: \(found.count) fit, the owner chooses" : "would not compact: none fits"); exit(found.isEmpty ? 1 : 0)
            }
            let plan = CodexCompact.plan(s)
            let lock = CodexCompact.lock(s.id).path
            say("writer lock: " + (FileManager.default.fileExists(atPath: lock) ? "\(lock), held by \(CodexCompact.holders(s.id))" : "none"))
            guard plan == .go else { say("would not compact: \(plan)"); exit(0) }
            guard args[i] == "--compact-session" else { say("would compact it: codex app-server, thread/resume, thread/compact/start"); exit(0) }
            do {
                let r = try CodexCompact.run(thread: s.id, cwd: s.cwd) { say($0) }
                say("compacted: \(CodexCompact.tokens(r.before)) → \(CodexCompact.tokens(r.after)) tokens"); exit(0)
            } catch {
                say("not compacted: \(error)"); exit(1)
            }
        }
        if let i = args.firstIndex(of: "--session-find"), i + 1 < args.count {
            let found = Executors.named(args[i + 1])
            say(found.isEmpty ? "no session fits: nothing would be sent" : Executors.listed(found, limit: 40))
            if found.count > 1 { say("would not send: \(found.count) fit, the owner chooses") }
            if found.count == 1, let s = found.first {
                let probe = SessionState.Probe.now(), state = SessionState.of(s, probe)
                if let why = SessionState.refusal(s, probe) { say("would not send: \(why)") } else {
                    let action = ["idle": "send now", "busy": "queue (busy)", "approval": "queue (waits for an approval)",
                                  "form": "queue behind its question form, the chat opened", "closed": "keep it and open the closed chat"][state.kind.rawValue] ?? "try to send"
                    say("would \(action) · reach \(state.line)")
                }
            }
            exit(0)
        }
        if args.contains("--echo-test") {
            // the conversation's microphone with Voice Processing for 2 s, silent: is the echo cancelled, do buffers come
            var count = 0
            do {
                var t = Date()
                let f = try Speaker.shared.startListening { _ in count += 1 }
                let startMs = Int(Date().timeIntervalSince(t) * 1000)
                t = Date()
                wait(2) { count > 0 }
                let firstMs = Int(Date().timeIntervalSince(t) * 1000)
                wait(2) { false }
                say("echo cancelled: \(Speaker.shared.echoCancelled), \(Int(f.sampleRate)) Hz, \(f.channelCount) ch, buffers: \(count); start \(startMs) ms, first sound \(firstMs) ms after")
                t = Date()
                Speaker.shared.stopListening()
                say("stop \(Int(Date().timeIntervalSince(t) * 1000)) ms")
                t = Date()
                _ = try Speaker.shared.startListening { _ in count += 1 }
                say("start again \(Int(Date().timeIntervalSince(t) * 1000)) ms")
                wait(1) { false }
                t = Date()
                Speaker.shared.stopListening()
                say("stop again \(Int(Date().timeIntervalSince(t) * 1000)) ms")
            } catch { say("failed: \(error)"); exit(1) }
            exit(0)
        }
        if args.contains("--mcp-check") {
            // the tools Clodex's model gets from the configured servers, as a turn reads them
            var finished = false
            Task {
                await McpTools.shared.refresh(taken: Set(Brain.TOOLS.compactMap { $0["name"] as? String }))
                for t in McpTools.shared.forModel() {
                    let name = t["name"] as? String ?? ""
                    let rare = name == "call_tool" ? " — " + ((t["description"] as? String ?? "").split(separator: "\n").dropFirst().map { String($0.split(separator: "(").first ?? "") }.joined(separator: ", ")) : ""
                    say(name + rare)
                }
                finished = true
            }
            wait(90) { finished }
            exit(0)
        }
        if args.contains("--mcp-add") {
            say("Manage MCP servers and tools in Settings > AI.")
            exit(1)
        }
        if let url = value("--mcp-tools") {
            // an MCP server's tools (key in MCP_KEY), and with --call NAME JSON one call
            var finished = false, code: Int32 = 0
            Task {
                let client = McpClient(McpServer(id: "check", url: url))
                client.key = ProcessInfo.processInfo.environment["MCP_KEY"]
                do {
                    let list = try await client.tools()
                    say("\(client.serverName): " + list.map(\.name).joined(separator: ", "))
                    if let name = value("--call") {
                        let json = args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "{}"
                        let (text, isError) = try await client.callTool(name, JSON.object(Data(json.utf8)) ?? [:])
                        say((isError ? "ERROR " : "") + String(text.prefix(600)))
                    }
                } catch { say("failed: \(error)"); code = 1 }
                finished = true
            }
            wait(90) { finished }
            exit(code)
        }
        if let problem = value("--fix-task") { say(Executors.fixTask(problem: problem, details: "(a check)")); exit(0) }
        if let text = value("--correct") {
            // the corrector on a text, as the Correct button and triple Shift use it
            var finished = false, code: Int32 = 0
            Task {
                do { say(try await Corrector.correct(text, source: "test")) } catch { say("failed: \(error) \((error as? ModelApi.ServiceError)?.body ?? "")"); code = 1 }
                finished = true
            }
            wait(60) { finished }
            exit(code)
        }
        if let id = value("--download") { exit(download(id)) }
        if args.contains("--catalogs") { exit(catalogs()) }
        if let i = args.firstIndex(of: "--session-watch") {   // the sessions' turns of the last minutes judged, nothing told
            let minutes = i + 1 < args.count ? Int(args[i + 1]) ?? 30 : 30
            var out: [String]?
            Task { out = await SessionWatch.shared.pass(dry: true, minutes: minutes) }
            wait(300) { out != nil }
            (out ?? ["no answer"]).forEach(say)
            if out?.isEmpty == true { say("no session's turn ended in the last \(minutes) minutes") }
            exit(0)
        }
        if args.contains("--mac-status") {   // the tool mac_status: [sections…] after it, e.g. --mac-status cpu memory
            let i = args.firstIndex(of: "--mac-status")!
            say(MacStatus.tool(["sections": Array(args[(i + 1)...]).filter(MacStatus.SECTIONS.contains)]))
            exit(0)
        }
        if let json = value("--code-history") {   // the tool code_history, its arguments as JSON
            guard let a = JSON.object(Data(json.utf8)) else { say("not JSON"); exit(1) }
            var out: String?
            Task { out = await CodeHistory.tool(a) }
            wait(120) { out != nil }
            say(out ?? "no answer")
            exit(0)
        }
        if let host = value("--form-questions") {   // the questions a chat's question form waits on, from its transcript
            let asked = ClaudeForms.pending(host)
            if asked.isEmpty { say("no pending form questions") }
            asked.forEach { say("· " + $0.text + ($0.options.isEmpty ? "" : " [" + $0.options.joined(separator: " | ") + "]")) }
            exit(0)
        }
        if args.contains("--topic-check") {   // the notices' judge on the dialog's last lines: open or finished
            guard let (_, text) = Notices.topicLines() else { say("no dialog"); exit(1) }
            say(text)
            var verdict: (open: Bool, reason: String)?
            Task { verdict = await Notices.judgeTopic(text) }
            wait(90) { verdict != nil }
            say(verdict.map { "open=\($0.open): \($0.reason)" } ?? "no verdict")
            exit(0)
        }
        if args.contains("--open-page-check") {   // the tool open_page's checks, nothing opened
            let cases: [(String, Bool, Bool)] = [("https://example.com", true, false), ("file:///etc/hosts", true, false),
                                                 ("https://example.com", false, false), ("https://example.com", true, true)]
            var lines: [String] = []
            for (url, owner, outside) in cases {
                Task { lines.append("\(url) owner=\(owner) outside=\(outside): " + (await Brain.openPage(url, byOwner: owner, outside: outside, dryRun: true))) }
            }
            wait(5) { lines.count == cases.count }
            lines.forEach(say)
            exit(0)
        }
        if args.contains("--plain-errors") {   // what the owner hears of failed model calls
            let timeout = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [NSLocalizedDescriptionKey: "The request timed out."])
            let samples: [Error] = [timeout, ModelApi.ServiceError(description: "\(timeout)", body: "", code: 0, network: (timeout as Error as? URLError)?.code),
                                    URLError(.notConnectedToInternet), ModelApi.ServiceError(description: "HTTP 500", body: "", code: 500)]
            let only = Int(value("--plain-errors") ?? "") ?? -1
            for (i, e) in samples.enumerated() where only < 0 || only == i { say("\(i): " + Brain.plain(e)) }
            exit(0)
        }
        if let path = value("--snapshot") { exit(snapshot(path, tab: value("--tab") ?? "dictation")) }
        if args.contains("--stack-bench") { exit(stackBench(value)) }
        if let path = value("--converse") { exit(converse(path)) }
        if let link = value("--add-voice") {
            var finished = false, got: VoicePack?
            ModelDownloads.shared.voice(link: link) { got = $0; finished = true }
            wait(3600) { finished }
            guard let got else { say("not added: \(ModelDownloads.shared.progress[ModelDownloads.VOICE_LINK]?.text ?? "")"); exit(1) }
            say("added \(got.id) (\(got.name), \(got.language)) → \(VoiceStore.dir(got).path)")
            var left = PiperVoice.languageFilesMissing(got.language)
            if !left.isEmpty {
                PiperVoice.downloadLanguageFiles(got.language)
                wait(3600) { left = PiperVoice.languageFilesMissing(got.language); return left.isEmpty }
            }
            say(left.isEmpty ? "language files ready" : "still missing: \(left.joined(separator: ", "))")
            exit(0)
        }
        if let text = value("--send-executor") {
            guard let s = Executors.chosen else { say("no agent session chosen"); exit(2) }
            do { let queued = try Executors.send(text, to: s); say((queued ? "queued for " : "sent to ") + s.title) } catch { say("not sent: \(error)"); exit(1) }
            exit(0)
        }
        if args.contains("--sessions") {
            // how fast the settings' session choice loads (Executors.quickList)
            let t = Date()
            let all = Executors.quickList()
            say("\(all.count) sessions in \(Int(Date().timeIntervalSince(t) * 1000)) ms (claude \(all.filter { $0.kind == .claude }.count), codex \(all.filter { $0.kind == .codex }.count))")
            exit(0)
        }
        if args.contains("--executors") {
            for s in Executors.list().prefix(15) {
                say("\(s.score)\t\(s.kind.rawValue)\t\(s.strong ? "strong" : "weak")\t\(s.open ? "open" : "closed")\t\(s.title) · \(s.model) · \(s.reason)")
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--say-to-file"), i + 2 < args.count { exit(sayToFile(args[i + 1], args[i + 2])) }
        if let dir = value("--tts-golden") { exit(ttsGolden(dir)) }
        if args.contains("--hold-sign-ins") || args.contains("--restore-sign-ins") {
            // a first-run check without losing the sign-ins: they move to «<name>.held» in Clodex's secrets file
            // and back; the tokens never leave it (restart Clodex after either)
            let hold = args.contains("--hold-sign-ins")
            for name in ["chatgpt_session", ChatGptSignIn.KEY, ClaudeSignIn.KEY] {
                let (from, to) = hold ? (name, name + ".held") : (name + ".held", name)
                guard let value = Keys.get(from), !value.isEmpty else { continue }
                Keys.set(to, value)
                guard Keys.get(to) == value else { say("\(name): not moved (the secrets file did not keep the copy)"); continue }
                Keys.set(from, "")
                say("\(name): \(hold ? "held" : "restored")")
            }
            say("Claude Code's own sign-in is the CLI's, not held: sign out of it in Settings → AI if the check needs that.")
            exit(0)
        }
        if let i = args.firstIndex(of: "--read-session"), i + 1 < args.count {   // <executor key or session id> [words]
            say(SessionReader.tool(["session": args[i + 1], "query": i + 2 < args.count ? args[i + 2] : ""]).text); exit(0)
        }
        if let i = args.firstIndex(of: "--questions-scan") {   // one look, as the tool open_questions' gather
            let days = i + 1 < args.count ? Int(args[i + 1]) ?? QuestionScan.DAYS : QuestionScan.DAYS
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in say(await QuestionScan.shared.gather(days: days)); done.signal() }
            while done.wait(timeout: .now() + 0.1) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            for q in Questions.open() { say("- p\(q.priority) \(q.title): \(q.text.prefix(160))") }
            exit(0)
        }
        if args.contains("--questions-review") || args.contains("--questions-review-test") {
            let done = DispatchSemaphore(value: 0)
            let test = args.contains("--questions-review-test"), model = args.contains("model"), dry = args.contains("--dry")
            let ids = value("--ids").map { $0.split(separator: ",").compactMap { Int64($0) } }
            Task.detached {
                if test {
                    say(await QuestionReview.selfTest(model: model))
                } else {
                    let r = await QuestionReview.run(minAge: 0, ids: ids, dry: dry)
                    for v in r.verdicts { say("\(v.id) \(v.resolved)\(v.how.isEmpty ? "" : "/" + v.how) · \(v.title.prefix(40)) · \(v.kept)") }
                    for q in r.gone { say("\(q.id) gone · \(q.title.prefix(40)): its session is not on this Mac") }
                    say(r.text)
                }
                done.signal()
            }
            while done.wait(timeout: .now() + 0.1) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            exit(0)
        }
        if args.contains("--deliver-kept") {   // the kept answers and tasks tried now, as the app does every 2 minutes
            Questions.deliverKept(); Outbox.deliver(); say("tried; see the log"); exit(0)
        }
        if args.contains("--gather-last-test") {   // the last gathering's state as summary tells it (the kept one restored)
            let d = UserDefaults.standard, key = QuestionScan.LAST_KEY, kept = d.dictionary(forKey: key)
            let t = Date().timeIntervalSince1970 - 120
            d.set(["started": t, "days": 3], forKey: key)
            let cut = QuestionScan.shared.lastGathering()
            d.set(["started": t, "days": 3, "finished": t + 27, "summary": "looked at 25 changed sessions, 12 model calls, 4 new questions, 2 closed"], forKey: key)
            let done = QuestionScan.shared.lastGathering()
            if let kept { d.set(kept, forKey: key) } else { d.removeObject(forKey: key) }
            say(cut); say(done)
            let ok = cut.contains("cut by a restart") && done.contains("finished") && done.contains("4 new questions")
            say(ok ? "gather last: all checks passed" : "gather last: FAIL")
            exit(ok ? 0 : 1)
        }
        if let what = value("--questions-test") {   // add | clear | list: test questions (their answers are never sent)
            say(Questions.test(what)); exit(0)
        }
        if args.contains("--notices-test") {   // the notices' queue in the database: kept, waiting, told (its rows removed)
            let before = Notices.shared.waiting()
            Notices.shared.add("A test notice.", cause: "notices test", priority: 0)
            var failed: [String] = []
            let added = Notices.shared.waiting().first { $0.text == "A test notice." }
            if added?.text != "A test notice." { failed.append("not kept") }
            if before.isEmpty {   // told only when no real notice waits: tell marks all waiting told
                let told = Notices.shared.tool(["action": "tell"])
                if !told.contains("A test notice.") { failed.append("tell gave: \(told)") }
                if !Notices.shared.waiting().isEmpty { failed.append("still waiting after tell") }
            }
            // its rows go whatever happened (28.11.2026: a failed check left one, and Clodex told it to the owner)
            Database.shared.run("DELETE FROM notices WHERE cause = 'notices test'")
            // a notice names its project: the executor's title by its session, none for the executor of everything else
            let executors = [Executor(key: "app", title: "App", about: "", paths: ["~/Projects/App"], agent: "claude", session: "local_test_app"),
                             Executor(key: ExecutorMap.GENERAL, title: "Everything else", about: "", paths: ["~"], agent: "claude", session: "local_test_rest")]
            if Notices.project("local_test_app", executors: executors) != "App" { failed.append("an executor's notice names no project") }
            if !Notices.project("local_test_rest", executors: executors).isEmpty { failed.append("everything else named as a project") }
            if !Notices.project("", executors: executors).isEmpty { failed.append("a project for no session") }
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "notices: all checks passed" + (before.isEmpty ? "" : " (tell skipped: \(before.count) real waiting)") : "notices: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--first-dialog-test") { exit(firstDialogTest(Array(args[(i + 1)...]))) }
        if args.contains("--gate-test") {   // tasks to agents only by the owner's will (TaskGate)
            let failed = TaskGate.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "gate: all checks passed" : "gate: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if let kind = value("--crash-test") {   // the crash records: «exception» or «trap»; check last-crash.txt after
            Crashes.install()
            if kind == "exception" { NSException(name: .genericException, reason: "crash test", userInfo: nil).raise() }
            let none: Int? = nil
            print(none!)
        }
        if let query = value("--transcript-search") {   // the model's transcript_search on the kept history
            var call: [String: Any] = ["query": query]
            if let from = value("--from") { call["from_local"] = from }
            if let to = value("--to") { call["to_local"] = to }
            print(History.tool(call, before: nil))
            exit(0)
        }
        if args.contains("--pointer-test") {
            // the dictation's pointer colors for 5 s, then the system's own back; with --crash the colors stay and
            // the originals wait on disk, as after a crash (the next launch or --pointer-test --restore gives them back)
            _ = NSApplication.shared
            if args.contains("--restore") { PointerColors.giveBack(); wait(0.3) { false }; say("given back"); exit(0) }
            PointerColors.dictating()
            say("colored")
            wait(5) { false }
            if args.contains("--crash") { say("left colored: the originals are on disk"); exit(0) }
            PointerColors.giveBack()
            wait(0.3) { false }
            say("given back")
            exit(0)
        }
        if args.contains("--show-welcome") {   // the running Clodex shows its welcome window
            DistributedNotificationCenter.default().postNotificationName(Delegate.SHOW, object: nil, userInfo: ["welcome": "1"], deliverImmediately: true)
            exit(0)
        }
        if args.contains("--show-settings") {   // the running Clodex shows its settings window
            // --show-settings <tab> <section>: that tab, the section lit (e.g. AI provider)
            var info: [String: String]?
            if let i = args.firstIndex(of: "--show-settings"), i + 2 < args.count { info = ["tab": args[i + 1], "section": args[i + 2]] }
            DistributedNotificationCenter.default().postNotificationName(Delegate.SHOW, object: nil, userInfo: info, deliverImmediately: true)
            exit(0)
        }
        if let i = args.firstIndex(of: "--message") {
            // --message [--session <id>] "<from>" "<text>": the session's id lets Clodex read it and answer into it
            var rest = Array(args[(i + 1)...]), session = ""
            if rest.first == "--session", rest.count >= 2 { session = rest[1]; rest.removeFirst(2) }
            guard rest.count >= 2 else { say("usage: --message [--session <id>] \"<from>\" \"<text>\""); exit(2) }
            guard Inbox.send(from: rest[0], text: rest[1], session: session) else { exit(1) }
            say("sent: Clodex reads it now, or when it starts"); exit(0)
        }
        if let i = args.firstIndex(of: "--ask") {   // --ask <session id> [--priority 0|1|2] "<question>" ["<option>" …]
            var rest = Array(args[(i + 1)...]), priority = 1
            if rest.count >= 3, rest[1] == "--priority" { priority = Int(rest[2]) ?? 1; rest.removeSubrange(1...2) }
            guard rest.count >= 2 else { say("usage: --ask <session id> [--priority 0|1|2] \"<question>\" [\"<option>\" …]"); exit(2) }
            guard Inbox.ask(session: rest[0], text: rest[1], options: Array(rest.dropFirst(2)), priority: priority) else { exit(1) }
            say("asked: Clodex tells the user (now, or when it starts) and sends the answer back"); exit(0)
        }
        if let path = value("--transcribe") {
            exit(transcribe(path, model: value("--model"), whole: args.contains("--whole"), shared: args.contains("--shared")))
        }
        // a command this build does not know: said so, never the app started instead (29.11.2026: a copy run so from an
        // agent's sandbox began the whole app there and crashed, and the running Clodex told it as its own crash)
        if let unknown = args.dropFirst().first(where: { $0.hasPrefix("--") }) {
            say("unknown command \(unknown): see the list at the top of Clodex/Dictation/Cli.swift"); exit(2)
        }
        return false
    }

    /// The first dialog's checks (--first-dialog-test): its steps on a key of its own (removed after), then, on the real
    /// sessions and database without changing them, the estimate, the executor offers and the routes.
    private static func firstDialogTest(_ folders: [String]) -> Int32 {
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
        for days in [QuestionScan.DAYS, 7] {
            let t = Date()
            say("estimate: " + QuestionScan.shared.estimate(days: days).text + " (made in \(Int(Date().timeIntervalSince(t) * 1000)) ms)")
        }
        let list = ExecutorMap.load()
        var asked = folders
        if asked.isEmpty {   // the folders the newest sessions work in
            for s in Executors.quickList() where !s.cwd.isEmpty {
                let root = ExecutorProposal.root(s.cwd)
                if !asked.contains(root) { asked.append(root) }
                if asked.count == 6 { break }
            }
        }
        for folder in asked {
            let resolved = ExecutorProposal.folder(folder).map(ExecutorMap.tilde) ?? "not a project folder"
            let owner = ExecutorProposal.folder(folder).flatMap { ExecutorMap.owner(of: $0, in: list.filter { !$0.session.isEmpty }) }
            let best = ExecutorProposal.folder(folder).flatMap { ExecutorProposal.busiest(in: $0) }
            let decision: String
            switch ExecutorProposal.decide(folder: folder, choice: "", list: list, dry: true) {
            case .ask(let text): decision = "offer: " + text
            default: decision = "no offer"
            }
            say("folder \(ExecutorMap.tilde(folder)) → \(resolved); executor now: \(owner?.title ?? "none"); busiest: "
                + (best.map { "\($0.session.title) (\($0.session.kind.rawValue), \($0.lines) lines in \(Int(ExecutorProposal.ACTIVE_DAYS)) days)" } ?? "none")
                + "\n  " + decision)
        }
        if ExecutorProposal.pending != nil { failed.append("a dry offer was kept") }
        for row in Database.shared.query("SELECT id, title FROM questions WHERE state = 'undelivered'") {
            guard let id = row["id"] as? Int64 else { continue }
            let route = Questions.routeTarget(id)
            say("undelivered answer \(id) (\(row["title"] ?? "")) → " + (route.map { "route to \($0.executor.title)" } ?? "no route"))
            // the executor the owner names instead (the project the question concerns)
            if route != nil, let other = list.first(where: { !$0.session.isEmpty && $0.key != route?.executor.key }) {
                let named = Questions.routeTarget(id, to: other.key)
                say("  named \(other.key) → " + (named.map { "route to \($0.executor.title)" } ?? "no route"))
                if named?.executor.key != other.key { failed.append("a named executor was not taken for answer \(id)") }
            }
        }
        failed.forEach { say("FAIL \($0)") }
        say(failed.isEmpty ? "first dialog: all checks passed" : "first dialog: \(failed.count) failed")
        return failed.isEmpty ? 0 : 1
    }

    private static func say(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }

    /// A tiny task as a Codex job would run it (CodexJobs.spawn, the detached helper), its files in the folder.
    private static func codexCheck(_ folder: String, thread: String?) -> Int32 {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        say("ask_codex here goes on in: " + (CodexApp.thread(for: folder).map { "\($0.title) (\($0.id))" } ?? "a new thread"))
        let prefix = folder + "/.clodex-check-\(Int(Date().timeIntervalSince1970))"
        let pid: pid_t
        do {
            pid = try CodexJobs.spawn(prefix: prefix, task: "Reply with the single word: ok", cwd: folder, thread: thread,
                                      name: thread == nil ? "Clodex check" : nil)
        } catch { say("not started: \(error)"); return 1 }
        say("helper \(pid) started; its files: \(prefix).*")
        var status: Int32 = 0, ended = false
        let started = Date()
        wait(600) { ended = waitpid(pid, &status, WNOHANG) == pid; return ended }
        guard ended else { say("the turn did not end in 10 min"); return 1 }
        let id = ((try? String(contentsOfFile: prefix + ".thread", encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let end = (try? Data(contentsOf: URL(fileURLWithPath: prefix + ".status"))).flatMap(JSON.object) ?? [:]
        let last = (try? String(contentsOfFile: prefix + ".last.md", encoding: .utf8)) ?? ""
        let index = (try? String(contentsOf: Executors.codexHome.appendingPathComponent("session_index.jsonl"), encoding: .utf8)) ?? ""
        let listed = !id.isEmpty && index.contains("\"id\":\"\(id)\"")
        say("helper exit \(status >> 8) after \(Int(Date().timeIntervalSince(started))) s")
        say("thread: \(id.isEmpty ? "(none)" : id)")
        say("turn: \(end["status"] as? String ?? "(no status)")" + ((end["error"] as? String).map { $0.isEmpty ? "" : " — \($0)" } ?? ""))
        say("last message: \(last)")
        say(listed ? "listed in ~/.codex/session_index.jsonl (the Codex app's list)" : "NOT in ~/.codex/session_index.jsonl")
        return end["status"] as? String == "completed" && listed ? 0 : 1
    }

    /// The run loop until done() or the limit.
    private static func wait(_ limit: Double, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(limit)
        while !done() && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
    }

    static func catalogJson(_ id: String) -> [String: Any]? { SpeechStore.catalogEntry(id) }

    /// The speech catalogs fetched from the repository now; what is read afterwards.
    private static func catalogs() -> Int32 {
        Catalogs.refresh(force: true)
        wait(90) { !Catalogs.busy }
        say("models: " + SpeechStore.catalog.map(\.id).joined(separator: ", "))
        say("voices: " + VoiceStore.catalog.map(\.id).joined(separator: ", "))
        say("pronunciation packs: " + G2pPacks.catalog.keys.sorted().joined(separator: ", ") + " · stress: " + (RuStress.pack == nil ? "none" : "yes"))
        return 0
    }

    private static func download(_ id: String) -> Int32 {
        guard let model = SpeechStore.catalog.first(where: { $0.id == id }), let json = catalogJson(id) else {
            say("no model \(id) in the catalog: " + SpeechStore.catalog.map(\.id).joined(separator: ", ")); return 2
        }
        var finished = false, got: SpeechModel?
        let started = Date()
        ModelDownloads.shared.install(model, json: json) { got = $0; finished = true }
        var last = Date.distantPast
        wait(3600) {
            if Date().timeIntervalSince(last) > 10, let p = ModelDownloads.shared.progress[ModelDownloads.key(model)] {
                say(p.text); last = Date()
            }
            return finished
        }
        say((got != nil ? "ready: " : "failed: ") + (ModelDownloads.shared.progress[ModelDownloads.key(model)]?.text ?? "")
            + " in \(Int(Date().timeIntervalSince(started))) s → \(SpeechStore.dir(model).path)")
        return got != nil ? 0 : 1
    }

    /// `--prompt-parts-test`: the general rules are in the model's instructions once, whatever the personal ones say;
    /// a personal rule saved comes back on its own (the tab) and after the general ones in the instructions; the old
    /// default in a user's file is neither shown nor given twice; empty removes the file. The user's own file is put back.
    @MainActor private static func promptPartsTest() -> Int32 {
        let url = AssistantPrompt.url
        let own = try? String(contentsOf: url, encoding: .utf8)
        defer { if let own { try? own.write(to: url, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: url) } }
        var fails: [String] = []
        let general = "Open questions (open_questions): say how many"
        func count(_ s: String, _ part: String) -> Int { s.components(separatedBy: part).count - 1 }
        let mine = "Call me Alex. (test \(Int(Date().timeIntervalSince1970)))"
        do { try AssistantPrompt.save(mine) } catch { fails.append("save: \(error)") }
        let made = Brain.instructions()
        if AssistantPrompt.text != mine { fails.append("the tab shows: \(AssistantPrompt.text.prefix(80))") }
        if count(made, general) != 1 { fails.append("the general rule is there \(count(made, general)) times") }
        if let g = made.range(of: general), let m = made.range(of: mine), g.lowerBound < m.lowerBound {} else { fails.append("the personal rule is not after the general ones") }
        try? (AssistantPrompt.OLD_DEFAULT + "\n\n" + mine).write(to: url, atomically: true, encoding: .utf8)
        if AssistantPrompt.text != mine || count(Brain.instructions(), general) != 1 { fails.append("the old default in a user's file is shown or given twice") }
        do { try AssistantPrompt.save("  ") } catch { fails.append("clear: \(error)") }
        if FileManager.default.fileExists(atPath: url.path) || !AssistantPrompt.text.isEmpty || count(Brain.instructions(), general) != 1 {
            fails.append("cleared rules leave a file, a text or no general rules")
        }
        say(fails.isEmpty ? "prompt parts: general rules built in once; personal saved, shown alone, after them; old default dropped; empty clears"
            : "FAIL " + fails.joined(separator: "; "))
        return fails.isEmpty ? 0 : 1
    }

    /// The Dictation tab in an off-screen window, as a PNG (a look without the owner's screen).
    private static func snapshot(_ path: String, tab: String) -> Int32 {
        _ = NSApplication.shared
        let sessions = ["sessions", "watch"].contains(tab) ? Executors.list() : []
        let (root, size): (AnyView, NSSize) = switch tab {
        case "developer": (AnyView(DeveloperView().environmentObject(Settings.shared)), NSSize(width: 640, height: 1000))
        case "executors": (AnyView(ExecutorsView().environmentObject(Settings.shared)), NSSize(width: 640, height: 900))
        case "ai": (AnyView(AIView().environmentObject(Settings.shared).environmentObject(ClaudeSignIn.shared)), NSSize(width: 640, height: 900))
        case "updates", "update-problem":
            (AnyView(Form { Section("Updates") { UpdatesRow() } }.formStyle(.grouped).onAppear { Updater.shared.preview(problem: tab == "update-problem") }),
                         NSSize(width: 640, height: 320))
        case "sessions": (AnyView(SessionList(sessions: sessions, selection: Settings.shared.executorId, clodex: true, strongOnly: true, none: "None") { _ in }),
                          NSSize(width: 440, height: 420))
        case "watch": (AnyView(WatchChooser(sessions: sessions) {}), NSSize(width: 480, height: 420))
        case "prompts": (AnyView(PromptsView()), NSSize(width: 640, height: 1100))
        default: (AnyView(DictationView()), NSSize(width: 600, height: 900))
        }
        let view = NSHostingView(rootView: root.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        wait(1.5) { false }
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 1 }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: URL(fileURLWithPath: path)) } catch { say("\(error)"); return 1 }
        say("snapshot: \(path)")
        return 0
    }

    /// Text blocks (TextBlock, show_text): the lines go to Conversation.sink, not to the dialog's database or
    /// history.json; the conversation is off in this process, so nothing is said.
    @MainActor private static func textBlockTest(_ path: String?) -> Int32 {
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

        // the history file kept its block
        let message = Message(who: .clodex, text: "x", detail: "y", title: "z")
        if let data = try? JSONEncoder().encode([message]), let back = try? JSONDecoder().decode([Message].self, from: data),
           back.first?.detail != "y" || back.first?.title != "z" { failed.append("history.json lost the block") }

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
    private static func stackBench(_ value: (String) -> String?) -> Int32 {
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

    /// 16 kHz mono samples of a sound file.
    static func samples(_ path: String) throws -> [Float] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let converter = AVAudioConverter(from: file.processingFormat, to: target) else { return [] }
        try file.read(into: buffer)
        let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 16000 / file.processingFormat.sampleRate) + 16)!
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .endOfStream; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }

    /// A conversation fed from a file: the phrases, partial texts, stop words and requests as Conversation sees them.
    private static func converse(_ path: String) -> Int32 {
        guard let model = SpeechStore.downloaded().first else { say("no downloaded model"); return 2 }
        do {
            let audio = try samples(path)
            let talk = Conversation.shared
            var lastHistory = 0, lastPending = "", lastAt = Date()
            talk.simulate(audio, model: model)
            wait(120) {
                if talk.pending != lastPending { say("pending: \(talk.pending)"); lastPending = talk.pending; lastAt = Date() }
                while talk.history.count > lastHistory { let m = talk.history[lastHistory]; say("\(m.who): \(m.text)"); lastHistory += 1; lastAt = Date() }
                return Date().timeIntervalSince(lastAt) > 8
            }
            say("stop words: \(StopWords.words.joined(separator: "; ")) · pending at the end: «\(talk.pending)»")
            return 0
        } catch { say("failed: \(error)"); return 1 }
    }

    /// Clodex's voice into a WAV file, silently (the voice, its pronunciation pack and RUAccent download first).
    /// the reference server's shared golden files (tests/textnorm_golden_*.tsv, g2p_golden_*.tsv: text<TAB>expected, \n for a
    /// line break) against TextNorm and G2p; the G2P ones need the downloaded pronunciation packs.
    private static func ttsGolden(_ dir: String) -> Int32 {
        var failed = 0, passed = 0
        func rows(_ name: String) -> [(String, String)] {
            guard let text = try? String(contentsOfFile: (dir as NSString).appendingPathComponent(name), encoding: .utf8) else {
                say("no \(name)"); failed += 1; return []
            }
            return text.split(separator: "\n", omittingEmptySubsequences: true).map { line in
                let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map {
                    $0.replacingOccurrences(of: "\\n", with: "\n")
                }
                return (parts[0], parts.count > 1 ? parts[1] : "")
            }
        }
        func check(_ what: String, _ text: String, _ got: String, _ expected: String) {
            if got == expected { passed += 1; return }
            failed += 1
            say("✗ \(what): \(text)\n   got      \(got)\n   expected \(expected)")
        }
        for lang in ["ru", "en"] {
            for (text, expected) in rows("textnorm_golden_\(lang).tsv") { check("textnorm \(lang)", text, TextNorm.normalize(text, lang), expected) }
            guard G2pPacks.g2p.available(lang) else { say("no \(lang) pronunciation pack: G2P not checked"); failed += 1; continue }
            for (text, expected) in rows("g2p_golden_\(lang).tsv") {
                let got = G2pPacks.g2p.sentences(text, lang).map { $0.joined() }.joined(separator: " | ")
                check("g2p \(lang)", text, got.precomposedStringWithCanonicalMapping, expected.precomposedStringWithCanonicalMapping)
            }
        }
        say("golden: \(passed) passed, \(failed) failed")
        return failed == 0 ? 0 : 1
    }

    private static func sayToFile(_ text: String, _ path: String) -> Int32 {
        let voice = Speaker.shared
        if !voice.ready {
            voice.prepare()
            var last = ""
            wait(3600) {
                if voice.status != last { say(voice.status.isEmpty ? "ready" : voice.status); last = voice.status }
                return voice.ready
            }
        }
        guard voice.ready, let pack = voice.chosen.flatMap({ VoiceStore.find($0.id) }) else { say("the voice is not ready: \(voice.status)"); return 1 }
        do {
            var started = Date()
            let piper = try PiperVoice.load(dir: VoiceStore.dir(pack))
            say("voice \(pack.id) loaded in \(Int(Date().timeIntervalSince(started) * 1000)) ms · memory \(Memory.residentMB()) MB")
            started = Date()
            let wav = piper.render(text)
            if CommandLine.arguments.contains("--show-phonemes") {  // what the voice reads: the words, then each sentence's phonemes
                say(piper.words(text))
                for sentence in piper.phonemes(text) { say(sentence.joined()) }
            }
            try wav.write(to: URL(fileURLWithPath: path))
            let seconds = Double(wav.count - 44) / 2 / Double(piper.sampleRate)
            say("\(String(format: "%.1f", seconds)) s of speech in \(Int(Date().timeIntervalSince(started) * 1000)) ms → \(path)")
            return 0
        } catch { say("failed: \(error)"); return 1 }
    }

    private static func transcribe(_ path: String, model id: String?, whole: Bool, shared: Bool) -> Int32 {
        let models = SpeechStore.downloaded()
        guard let model = models.first(where: { $0.id == (id ?? "gigaam-v3-ru") }) ?? (id == nil ? models.first : nil) else {
            say("no downloaded model \(id ?? ""): " + models.map(\.id).joined(separator: ", ")); return 2
        }
        do {
            let audio = try samples(path)
            say("audio: \(String(format: "%.2f", Double(audio.count) / 16000)) s · memory before: \(Memory.residentMB()) MB")
            var started = Date()
            var speech: OnnxSpeech? = try OnnxSpeech(model)
            say("model \(model.id) loaded in \(Int(Date().timeIntervalSince(started) * 1000)) ms · memory: \(Memory.residentMB()) MB")
            var heard: [String] = [], lastAt = Date()
            speech?.onPhrase = { heard.append($0.text); lastAt = Date(); say("phrase (\(String(format: "%.1f", Double($0.audio.count) / 16000)) s): \($0.text)") }
            started = Date()
            speech?.feed(audio + [Float](repeating: 0, count: Int(Dictation.TAIL_S * 16000)))
            lastAt = Date()
            wait(120) { Date().timeIntervalSince(lastAt) > 8 }
            say("VAD + recognition: \(Int((lastAt.timeIntervalSince(started)) * 1000)) ms for \(heard.count) phrases · memory: \(Memory.residentMB()) MB")
            say("TEXT: " + heard.joined(separator: " "))
            if whole {
                let transducer = try Transducer(dir: SpeechStore.dir(model), names: model.names)
                started = Date()
                let text = try transducer.transcribe(audio)
                say("whole file: \(Int(Date().timeIntervalSince(started) * 1000)) ms: \(text)")
            }
            speech = nil   // --shared counts the model's memory from its own users only
            return shared ? sharedModel(model, audio, expected: heard.joined(separator: " ")) : 0
        } catch {
            say("failed: \(error)"); return 1
        }
    }

    /// --transcribe --shared: the conversation and the dictation take one model from SpeechModels and each feeds the
    /// file to its own OnnxSpeech at once; their decodes take turns on the one instance. Both must hear what the plain
    /// run heard; after both let go the model leaves memory. The running app's models are not touched (another process).
    private static func sharedModel(_ model: SpeechModel, _ audio: [Float], expected: String) -> Int32 {
        let cache = SpeechModels.shared, users = ["conversation", "dictation"]
        do {
            var taken: [(model: Transducer, ticket: Int, shared: Bool)] = []
            for user in users { taken.append(try cache.take(model, by: user) { _ in }) }
            let one = taken[0].model === taken[1].model
            weak var instance = taken[0].model
            say("shared: one instance for both: \(one) (the second found it in memory: \(taken[1].shared)) · memory: \(Memory.residentMB()) MB")
            var texts: [String: [String]] = [:], lastAt = Date(), speeches: [OnnxSpeech] = []
            let tail = [Float](repeating: 0, count: Int(Dictation.TAIL_S * 16000))
            for (user, t) in zip(users, taken) {
                let speech = try OnnxSpeech(model, model: t.model)
                speech.onPhrase = { texts[user, default: []].append($0.text); lastAt = Date() }
                speeches.append(speech)
            }
            let started = Date()
            for speech in speeches { speech.feed(audio + tail) }
            lastAt = Date()
            wait(120) { Date().timeIntervalSince(lastAt) > 8 }
            say("shared: both decoded in \(Int(lastAt.timeIntervalSince(started) * 1000)) ms")
            let heard = users.map { (texts[$0] ?? []).joined(separator: " ") }
            for (user, text) in zip(users, heard) { say("shared \(user): \(text)") }
            speeches = []; taken = []
            for user in users { cache.release(user, reason: "check") }
            wait(2) { instance == nil }   // a decode's closure may hold it a moment longer
            say("shared: both let go, the model left memory: \(instance == nil) · memory: \(Memory.residentMB()) MB")
            let ok = one && instance == nil && !expected.isEmpty && heard.allSatisfy { $0 == expected }
            say(ok ? "shared: ok" : "shared: FAILED")
            return ok ? 0 : 1
        } catch {
            say("shared: failed: \(error)"); return 1
        }
    }

    /// --receipt-test: DeliveryReceipt.scan on transcripts made up in a temporary folder, rows as Claude Code writes them
    /// (seen 26–30.11.2026): no session, socket or real transcript is touched.
    private static func receiptTest() -> Int32 {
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
