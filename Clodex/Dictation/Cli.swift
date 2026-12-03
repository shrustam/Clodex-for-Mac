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
///   Clodex.app/Contents/MacOS/Clodex --web-check ["question"]   the answering model's own web search, then a follow-up
///                                                              (ChatGPT: its first answer's items carried back; Claude: a local page refused)
///   Clodex.app/Contents/MacOS/Clodex --session-watch [minutes]   the sessions' turns of the last minutes judged as the watch does (their
///                                                              open questions and notices too), nothing told or kept
///   Clodex.app/Contents/MacOS/Clodex --mac-status [cpu memory disk network power]   the tool mac_status (all without sections)
///   Clodex.app/Contents/MacOS/Clodex --code-history '{"action":"log","repo":"…"}'   the tool code_history with these arguments
///   Clodex.app/Contents/MacOS/Clodex --open-page-check   the tool open_page's checks (owner's turn, outside text, scheme), nothing opened
///   Clodex.app/Contents/MacOS/Clodex --catalogs   the speech catalogs fetched from the repository now, then listed
///   Clodex.app/Contents/MacOS/Clodex --snapshot out.png [--tab dictation|general|ai|prompts|keyboard|developer|permissions|other|updates|update-problem]
///                                                                 that tab (the session list) drawn off screen
///   Clodex.app/Contents/MacOS/Clodex --stack-bench [stack.png]    the bubble and the dialog shown and hidden off screen: ms;
///                                                                 the heights after a click opening a block (one each)
///   Clodex.app/Contents/MacOS/Clodex --transcript-search "<words>" [--from T --to T]   the kept history searched
///   Clodex.app/Contents/MacOS/Clodex --crash-test exception|trap   a crash's records (last-crash.txt, its .signal file)
///   Clodex.app/Contents/MacOS/Clodex --hold-sign-ins | --restore-sign-ins   sign-ins aside in the secrets file and back
///   Clodex.app/Contents/MacOS/Clodex --tts-golden <tests folder>      TextNorm and G2p against the shared golden files
///   Clodex.app/Contents/MacOS/Clodex --say-to-file "text" out.wav [--show-phonemes]   the chosen voice into a file
///   Clodex.app/Contents/MacOS/Clodex --session-start-hook claude|codex   the agents' SessionStart hook (ExecutorMap)
///   Clodex.app/Contents/MacOS/Clodex --edit-hook claude                  Claude's PostToolUse hook of file edits (AreaClaims)
///   Clodex.app/Contents/MacOS/Clodex --send-to <session id> "task"       a task into that Claude or Codex session
///   Clodex.app/Contents/MacOS/Clodex --route <id> <key> <target> "why"   the dispatcher's answer to a request of the
///                                                                        running Clodex (target: local_…, a Codex thread
///                                                                        id, codex:<folder>, new-codex, ask)
///   Clodex.app/Contents/MacOS/Clodex --forwarded <ref> <key> ok|"why"   the dispatcher's answer to a forward: a kept
///                                                                        task or answer whose chat did not start, sent
///                                                                        on unchanged with Claude Desktop's send_message
///   Clodex.app/Contents/MacOS/Clodex --sessions [--json]                this Mac's Claude chats and Codex threads of the last
///                                                                        3 days: id, kind, title, folder, model, open, why it
///                                                                        can't take messages, last active (read only)
///   Clodex.app/Contents/MacOS/Clodex --ui-check [journal] [--no-screen]  the running Clodex's button, bubble and dialog on
///                                                                        the screen as its journal says (the window
///                                                                        server's word); --no-screen: the reading alone
///   Clodex.app/Contents/MacOS/Clodex --dispatcher-test                  the dispatcher's rules: keys, time limits, targets,
///                                                                        the request and prompt, the watch order, the
///                                                                        hook, Claude Desktop's cap of running chats in
///                                                                        its log (nothing sent)
///   Clodex.app/Contents/MacOS/Clodex --watch [<session id>]             new dialog lines, corrector pairs and notable log lines, while the menu's watching lasts
///   Clodex.app/Contents/MacOS/Clodex --fix <key> "problem" ["details"]  the watching session hands a fault's fix on (its task names the key)
///   Clodex.app/Contents/MacOS/Clodex --choices-suggest "answer"        the answers the quick model gives to the question an
///                                                                        answer ends with (the check when offer_choices was forgotten)
///   Clodex.app/Contents/MacOS/Clodex --button-size-test [out.png]     the button half as wide outside a conversation, full in
///                                                                        one (out-idle.png, out-active.png)
///   Clodex.app/Contents/MacOS/Clodex --tool-detail-test               a tool line's details from arguments of every JSON kind
///   Clodex.app/Contents/MacOS/Clodex --dispatcher-register <key>       a new Claude chat made the dispatcher (the key of the draft
///                                                                        Clodex opened; its id from its environment)
///   Clodex.app/Contents/MacOS/Clodex --watch-register <key>           a new Claude chat starts watching Clodex (the key of the
///                                                                        draft Clodex opened; its id from its environment)
///   Clodex.app/Contents/MacOS/Clodex --own-asks-test                   Clodex's own unanswered questions: which are remembered,
///                                                                        a reply forgets one (nothing added)
///   Clodex.app/Contents/MacOS/Clodex --joint-list-test                 notices and open questions as one list: the time filter
///                                                                        both tools share, the menu's one request
///   Clodex.app/Contents/MacOS/Clodex --quick-next-test                 a «next» through the notices: the phrases, when the next
///                                                                        telling made ready is said at once, the light and ending rounds
///   Clodex.app/Contents/MacOS/Clodex --turn-end-test                   the session watching: a turn's end in a transcript, the
///                                                                        transcripts' paths, one turn's call and its verdicts
///   Clodex.app/Contents/MacOS/Clodex --outside-click-test              a click outside Clodex: an unpinned dialog hides, a pinned
///                                                                        one stays; back with an answer or the pointer on the button
///   Clodex.app/Contents/MacOS/Clodex --watch-end-test                 a watching's end: the notice offering another hour, the
///                                                                        tool that starts it (nothing kept, nothing started)
///   Clodex.app/Contents/MacOS/Clodex --voice-pack-test                a voice's languages: read, kept in model.json, shown, offered
///   Clodex.app/Contents/MacOS/Clodex --voice-language-test            the macOS voice: one language for a reply's sentences of
///                                                                        one script, another script keeps its own
///   Clodex.app/Contents/MacOS/Clodex --links-test                     links in the dialog: a markdown link shown by its label
///                                                                        (tracking parameters dropped), bare addresses, what is said
///   Clodex.app/Contents/MacOS/Clodex --escalation-test                a Codex call asking to run outside the sandbox: reason, command, question
///                                                                        (a Bool or a number must not raise an exception)
///   Clodex.app/Contents/MacOS/Clodex --told-bubble-test out.png        a notice and a question told: the icon by the time in the
///                                                                        bubble's bottom corner (out-notice.png, out-question.png)
///   Clodex.app/Contents/MacOS/Clodex --stop-tip-test                   the button's cross tip: stop speaking, cancel the request,
///                                                                        end the dictation, end the conversation; none when off
///   Clodex.app/Contents/MacOS/Clodex --receipt-test                    a task's receipt read from made-up transcripts in a
///                                                                        temporary folder: taken, queued, a line half written,
///                                                                        another message, a rewritten file (nothing is sent)
///   Clodex.app/Contents/MacOS/Clodex --database-test                   the database's calls on a temporary file: an insert's id
///                                                                        or nil, a bad statement, the argument types, columns
///                                                                        added once (the app's database is not opened)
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
///   Clodex.app/Contents/MacOS/Clodex --arrow-test                      a press on the dialog's arrow runs it; one beside it does not
///   Clodex.app/Contents/MacOS/Clodex --arrow-scroll-test               the real dialog off screen: 20 presses of its arrow, half
///                                                                        while its height changes, each ends at the newest line
///   Clodex.app/Contents/MacOS/Clodex --bubble-fit-test                 the bubble's height for short, long and cleared drafts
///   Clodex.app/Contents/MacOS/Clodex --prompt-parts-test               Clodex's prompt: the built-in general rules, then the
///                                                                        personal ones saved and read back (the user's own put back)
///   Clodex.app/Contents/MacOS/Clodex --watch-prompt-test               the Watching Prompt: the user's own lines after the
///                                                                        built-in rules, cleared
///                                                                        (the user's own lines put back)
///   Clodex.app/Contents/MacOS/Clodex --session-find "<name>"            the sessions give_task's session fits and what a task
///                                                                        would do there (nothing is sent)
///   Clodex.app/Contents/MacOS/Clodex --session-find-test                 the by-name lookup's rules on made-up sessions
///   Clodex.app/Contents/MacOS/Clodex --compact-session-check "<name>"   what compact_session would do with that Claude or
///                                                                        Codex session: open or closed and why, the sign-in,
///                                                                        the writer lock, the context, whether a send offers it
///   Clodex.app/Contents/MacOS/Clodex --compact-session "<name>"         that closed session compacted now (irreversible)
///   Clodex.app/Contents/MacOS/Clodex --compact-then-send "<name>" "task"   a send's offer for that closed session (its
///                                                                        context size), then «compact first, then send»: the
///                                                                        task held in the outbox, the session compacted, the
///                                                                        task sent after it (irreversible; a live check)
///   Clodex.app/Contents/MacOS/Clodex --compact-session-test              the closed/open decision, the offer before a send and
///                                                                        its threshold, the held task's hold, the context after
///                                                                        a compaction (made-up sessions)
///   Clodex.app/Contents/MacOS/Clodex --update-check [folder]             the version and what of the fetched main the
///                                                                        checkout lacks (no model, no fetch)
///   Clodex.app/Contents/MacOS/Clodex --correct "text"                    the corrector's answer (or its error)
///   Clodex.app/Contents/MacOS/Clodex --fix-task "problem"                the task a fix is handed over with
///   Clodex.app/Contents/MacOS/Clodex --echo-test                          the microphone with echo cancellation, 2 s
///   Clodex.app/Contents/MacOS/Clodex --fragments "text"                   the subtitle pieces an answer is said in
///   Clodex.app/Contents/MacOS/Clodex --compact-check                      the saved context compacted (not kept)
///   Clodex.app/Contents/MacOS/Clodex --context-test                       what every request carries (its sizes), the turn
///                                                                        ended by offer_choices, results cut, the summary's cut
///   MCP_KEY=… Clodex.app/Contents/MacOS/Clodex --mcp-tools URL [--call NAME JSON]   an MCP server's tools, one call
///   Clodex.app/Contents/MacOS/Clodex --mcp-check                          the MCP tools the model gets
///   Clodex.app/Contents/MacOS/Clodex --mcp-switch-test                    a server turned off and on: by name, old rows on;
///                                                                        each configured server off is not asked and its tools
///                                                                        are gone, on again they are back (nothing saved)
///   Clodex.app/Contents/MacOS/Clodex --questions-test add|check|own|program|clear|list   test open questions (answers never sent)
///   Clodex.app/Contents/MacOS/Clodex --questions-gather [days]   one gathering of open questions over the changed sessions (3 days)
///   Clodex.app/Contents/MacOS/Clodex --questions-review [--dry] [--ids 1,2]   open questions checked in their sessions
///       (--dry: verdicts only, nothing changed; --ids: these questions whatever their state, all their later lines)
///   Clodex.app/Contents/MacOS/Clodex --questions-review-test [model]   the review's checks on made-up sessions (model: its verdicts too)
///   Clodex.app/Contents/MacOS/Clodex --read-session <session id> [words]   what read_session gives the model
///   Clodex.app/Contents/MacOS/Clodex --notices-test     the notices' queue: kept, waiting, told; each names its project
///   Clodex.app/Contents/MacOS/Clodex --first-dialog-test [folder …]   the first dialog's steps on a test key, the
///       questions' estimate, each folder's project folder, the routes of undelivered answers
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
            let writable = args.indices.filter { args[$0] == "--writable" && args.indices.contains($0 + 1) }.map { args[$0 + 1] }
            exit(CodexTurn.run(prefix: prefix, cwd: value("--cwd") ?? NSHomeDirectory(), thread: value("--thread"), name: value("--name"), writable: writable))
        }
        if args.contains("--codex-check") {
            let folder = value("--codex-check").flatMap { $0.hasPrefix("--") ? nil : $0 } ?? "/tmp/clodex-codex-check"
            exit(codexCheck(folder, thread: value("--thread"), own: args.contains("--own")))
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
        if args.contains("--update-check") {
            let i = args.firstIndex(of: "--update-check")!
            Updater.selfCheck(i + 1 < args.count ? args[i + 1] : nil).forEach { say($0) }
            exit(0)
        }
        if args.contains("--own-asks-test") {
            let failed = OwnAsks.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "own asks: all checks passed" : "own asks: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--turn-end-test") {
            let failed = SessionWatch.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "turn end: all checks passed" : "turn end: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--quick-next-test") {
            let failed = Notices.quickNextTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "quick next: all checks passed" : "quick next: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--joint-list-test") {
            let failed = Notices.jointListTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "joint list: all checks passed" : "joint list: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--dispatcher-test") {
            var failed = Dispatcher.selfTest() + Outbox.selfTest() + Forward.selfTest()
            failed += QuestionReview.beforeTest() + SessionsTool.selfTest() + DraftCheck.selfTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "dispatcher: all checks passed" : "dispatcher: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--ui-check") {
            // the parts that need no screen, then the running Clodex's windows against its journal
            let i = args.firstIndex(of: "--ui-check")!
            let path = args.count > i + 1 && !args[i + 1].hasPrefix("--") ? URL(fileURLWithPath: args[i + 1]) : AppLog.url
            var failed = UiCheck.selfTest()
            if !args.contains("--no-screen") { failed += UiCheck.run(journal: path) }
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "ui: all checks passed" : "ui: \(failed.count) failed")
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
        if args.contains("--arrow-test") {
            // the dialog's arrow in a panel as the stack's: a press on it runs it and goes no further, one beside it does not
            let model = StackModel()
            var hits = 0
            let panel = KeyPanel(contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 200),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            let probe = Circle().fill(Color.black.opacity(0.4)).frame(width: 32, height: 32)
                .reportsArrow(model) { hits += 1 }
                .padding(.bottom, 10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            let host = NSHostingView(rootView: probe)
            host.sizingOptions = []
            panel.contentView = host
            panel.arrowHit = FloatingUI.arrowHit(model, host)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            func press(_ x: CGFloat, _ y: CGFloat) {
                if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                                              windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    panel.sendEvent(e)
                }
            }
            var failed: [String] = []
            if model.arrowFrame.isNull { failed.append("the arrow reported no frame") }
            press(150, 26)    // the arrow's middle: 10 above the bottom plus half its 32
            if hits != 1 { failed.append("a press on the arrow ran it \(hits) times, not once (frame \(model.arrowFrame))") }
            press(150, 174)   // as far from the top: where a wrong flip would put the arrow
            press(40, 26)     // beside it
            if hits != 1 { failed.append("presses off the arrow ran it (\(hits - 1))") }
            panel.orderOut(nil)
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "arrow: all checks passed" : "arrow: \(failed.count) failed")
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
        if args.contains("--outside-click-test") {   // a click outside Clodex hides an unpinned dialog, not a pinned one
            var failed: [String] = []
            if !FloatingUI.hidesOnOutsideClick(pinned: false, shown: true, editing: false) { failed.append("an unpinned dialog is not hidden") }
            if FloatingUI.hidesOnOutsideClick(pinned: true, shown: true, editing: false) { failed.append("a pinned dialog is hidden") }
            if FloatingUI.hidesOnOutsideClick(pinned: false, shown: true, editing: true) { failed.append("hidden while the draft is edited") }
            if FloatingUI.dialogShown(peek: false, dismissed: true, spoke: true, pinned: false, held: false) { failed.append("shown again by the same answer after the click") }
            if !FloatingUI.dialogShown(peek: true, dismissed: true, spoke: false, pinned: false, held: false) { failed.append("not back with the pointer on the button") }
            if !FloatingUI.dialogShown(peek: false, dismissed: true, spoke: false, pinned: true, held: false) { failed.append("a pinned dialog gone") }
            if !FloatingUI.dialogShown(peek: false, dismissed: false, spoke: true, pinned: false, held: false) { failed.append("a new answer does not show it") }
            say(failed.isEmpty ? "outside click: an unpinned dialog hides, a pinned one stays, the pointer or a new answer brings it back" : "FAIL outside click:\n" + failed.joined(separator: "\n"))
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--context-test") {   // what every request carries, and the rules that keep it small
            var failed: [String] = []
            func expect(_ ok: Bool, _ what: String) { if !ok { failed.append(what) } }
            func chars(_ v: Any) -> Int { JSON.data(v).count }
            let names = Set(Brain.TOOLS.compactMap { $0["name"] as? String })
            expect(Brain.RARE.isSubset(of: names), "a rare tool that is not Clodex's: \(Brain.RARE.subtracting(names))")
            let sent = Brain.sentTools()
            let sentNames = Set(sent.compactMap { $0["name"] as? String })
            expect(sentNames.isDisjoint(with: Brain.RARE), "a rare tool sent whole")
            let catalog = sent.first { $0["name"] as? String == "call_tool" }
            let listed = Set(((catalog?["parameters"] as? [String: Any]).flatMap { $0["properties"] as? [String: Any] }
                .flatMap { $0["name"] as? [String: Any] }?["enum"] as? [String]) ?? [])
            expect(Brain.RARE.isSubset(of: listed), "a rare tool missing from call_tool: \(Brain.RARE.subtracting(listed))")
            say("instructions: \(Brain.instructions().count) characters")
            say("tools sent: \(chars(sent)) characters (all whole: \(chars(Brain.TOOLS + McpTools.shared.forModel())))")
            say("largest: " + sent.map { ($0["name"] as? String ?? "?", chars($0)) }.sorted { $0.1 > $1.1 }.prefix(8)
                .map { "\($0.0) \($0.1)" }.joined(separator: ", "))
            // the buttons end the turn
            expect(Brain.ending([("offer_choices", [:])], text: "", answer: "Send it?") == "Send it?", "offer_choices' answer ends the turn")
            expect(Brain.ending([("offer_choices", [:]), ("show_text", [:])], text: "Here it is. Send it?", answer: "") == "Here it is. Send it?", "the round's text ends it")
            expect(Brain.ending([("offer_choices", [:]), ("give_task", [:])], text: "", answer: "Sent?") == nil, "another tool's result is read first")
            expect(Brain.ending([("offer_choices", [:])], text: " ", answer: "") == nil, "nothing to say: another round")
            expect(Brain.ending([("show_text", [:])], text: "x", answer: "") == nil, "show_text alone does not end it")
            // a tool's result cut, the search's excerpts limited
            let long = String(repeating: "a", count: Brain.RESULT_MAX + 10)
            expect(Brain.capped(long).hasSuffix("[cut: 10 more characters]") && Brain.capped("ok") == "ok", "a result cut")
            let t0: Int64 = 1_796_000_000_000
            let lines = (0..<400).map { i in History.Line(start: t0 + Int64(i) * 120_000, source: i % 2 == 0 ? "owner" : "clodex",
                                                           text: "word \(i) " + String(repeating: "lorem ipsum ", count: 20)) }
            if let found = try? History.search("word", since: nil, until: nil, before: nil, given: lines) {
                let shown = (found["excerpts"] as? [[String: Any]]) ?? []
                expect(chars(shown) <= History.OUT_MAX && !shown.isEmpty, "the search's excerpts within OUT_MAX: \(chars(shown))")
                expect(found["more"] is String, "the search says more were found")
            } else { failed.append("the search failed") }
            // where a summary cuts, and that the context's start is checked
            let items: [[String: Any]] = (0..<120).map { i in i % 3 == 0 ? ["role": "user", "content": "q\(i)"] : ["type": "message", "role": "assistant", "content": "a\(i)"] }
            let cut = Brain.cutPoint(items)
            expect(cut.map { $0 >= items.count - Brain.KEEP && items[$0]["role"] as? String == "user" && items[$0]["type"] == nil } == true, "the cut at a user's message")
            expect(Brain.marker(items[0]) == Brain.marker(["content": "q0", "role": "user"]) && Brain.marker(items[0]) != Brain.marker(items[3]), "the marker")
            expect(Brain.manual(Brain.TOOLS.first { $0["name"] as? String == "change_settings" }!, called: true).contains("Not run yet"), "a rare tool's rules first")
            expect(Brain.RULES_FIRST.isSubset(of: Brain.RARE), "a rules-first tool that is not rare")
            // a goodbye ends the dialog in the same turn, without call_tool's extra round (owner 02.12.2026)
            expect(Brain.TOOLS.contains { $0["name"] as? String == "end_dialog" } && !Brain.RARE.contains("end_dialog"), "end_dialog a common tool")
            // the guide by sections: each short, the list for none
            let longest = Guide.SECTIONS.map(\.text.count).max() ?? 0
            expect(Guide.SECTIONS.count >= 8 && longest < 6_000, "the guide's sections: \(Guide.SECTIONS.count), the longest \(longest)")
            expect(Guide.text("").hasPrefix("Sections of the guide") && Guide.text("ai").contains("Voice assistant"), "the guide's list and a section")
            say("guide: \(Guide.SECTIONS.count) sections, whole \(Guide.SECTIONS.map(\.text.count).reduce(0, +)) characters, the longest \(longest)")
            say(failed.isEmpty ? "context: ok" : "FAIL context:\n" + failed.joined(separator: "\n"))
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--watch-end-test") {   // a watching's end: the notice offering another hour, the tool that starts it
            var failed: [String] = []
            let text = Watch.endNotice("the hour passed", title: "Clodex for Mac")
            if text != "Watching Clodex ended (the hour passed) in «Clodex for Mac». Offer the owner to watch for another hour; on his yes call watch_clodex." { failed.append("notice: \(text)") }
            if Watch.endNotice("x", title: "").contains("«") { failed.append("an unknown session named") }
            if !Brain.TOOLS.contains(where: { $0["name"] as? String == "watch_clodex" }) { failed.append("no watch_clodex tool") }
            if Watch.BY_OWNER != "menu" { failed.append("the owner's stop is not the menu's") }
            // the model gets a line of every start and stop, the menu's too (owner 02.12.2026)
            let started = Watch.startedLine(title: "Clodex for Mac", until: Date().addingTimeInterval(3600))
            if !started.hasPrefix("Watching Clodex started in «Clodex for Mac», until ") { failed.append("start line: \(started)") }
            if Watch.stoppedLine(Watch.BY_OWNER, left: 12) != "Watching Clodex stopped (by the owner), 12 min were left." { failed.append("stop line by the owner") }
            if Watch.stoppedLine("the hour passed", left: 0) != "Watching Clodex stopped (the hour passed)." { failed.append("stop line at the hour's end") }
            let t0 = Date()
            if MenuBubble.left(t0.addingTimeInterval(1500), now: t0) != "25:00" || MenuBubble.left(t0.addingTimeInterval(59.2), now: t0) != "1:00"
                || MenuBubble.left(t0.addingTimeInterval(3600), now: t0) != "1:00:00" || MenuBubble.left(t0.addingTimeInterval(-5), now: t0) != "0:00" {
                failed.append("the countdown on the menu's watch button")
            }
            say(failed.isEmpty ? "watch end: a notice offers another hour, watch_clodex starts it, the owner's own stop is not told, the model gets every start and stop" : "FAIL watch end:\n" + failed.joined(separator: "\n"))
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--voice-language-test") {   // one language for a reply's sentences of one script
            let failed = SystemVoice.languageTest()
            say(failed.isEmpty ? "voice language: one per reply, another script keeps its own" : failed.joined(separator: "\n"))
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--voice-pack-test") {   // a voice's languages: read, kept, shown, offered
            let failed = VoicePack.selfTest()
            say(failed.isEmpty ? "voice pack: all checks passed" : failed.joined(separator: "\n"))
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--links-test") {   // links in the dialog: a markdown link by its label, bare addresses, what is said
            var failed: [String] = []
            let cited = "Yes, search works. ([python.org](https://www.python.org/?hl=en_US&utm_source=openai))"
            let shown = Linked.text(cited)
            let runs = shown.runs.compactMap { run in run.link.map { (String(shown[run.range].characters), $0.absoluteString) } }
            if String(shown.characters) != "Yes, search works. (python.org)" { failed.append("shown: \(String(shown.characters))") }
            if runs.count != 1 || runs.first?.0 != "python.org" || runs.first?.1 != "https://www.python.org/?hl=en_US" { failed.append("link: \(runs)") }
            if Linked.spoken(cited) != "Yes, search works. (python.org)" { failed.append("said: \(Linked.spoken(cited))") }
            // a web search's sites kept with its answer: the sources read, a page opened, the answer's citations, each once
            let searchOutput: [[String: Any]] = [
                ["type": "web_search_call", "status": "completed", "action": ["type": "search", "query": "q",
                    "sources": [["type": "url", "url": "https://www.coindesk.com/a"], ["type": "url", "url": "https://reuters.com/b"]]]],
                ["type": "web_search_call", "action": ["type": "open_page", "url": "https://coindesk.com/c"]],
                ["type": "message", "content": [["type": "output_text", "text": "x", "annotations": [["type": "url_citation", "url": "https://example.org/d"]]]]]]
            let sites = ModelApi.searchedSites(searchOutput)
            if sites != ["coindesk.com", "reuters.com", "example.org"] { failed.append("searched sites: \(sites)") }
            let keptItem = ModelApi.kept(searchOutput[0])
            if keptItem["status"] != nil || (keptItem["action"] as? [String: Any])?["sources"] != nil
                || (keptItem["action"] as? [String: Any])?["query"] as? String != "q" { failed.append("kept search item: \(keptItem)") }
            if ModelApi.include(web: false) != ["reasoning.encrypted_content"] || !ModelApi.include(web: true).contains("web_search_call.action.sources") {
                failed.append("include: \(ModelApi.include(web: true))")
            }
            let bare = "See https://example.com/a and [docs](https://docs.example.com/x?utm_source=openai)."
            let bareShown = Linked.text(bare)
            let bareRuns = bareShown.runs.compactMap { run in run.link.map { (String(bareShown[run.range].characters), $0.absoluteString) } }
            if String(bareShown.characters) != "See https://example.com/a and docs." { failed.append("mixed shown: \(String(bareShown.characters))") }
            if bareRuns.map(\.1) != ["https://example.com/a", "https://docs.example.com/x"] { failed.append("mixed links: \(bareRuns)") }
            if Linked.spoken(bare) != "See and docs." { failed.append("mixed said: \(Linked.spoken(bare))") }
            if String(Linked.text("[not a link](notes.txt)").characters) != "[not a link](notes.txt)" { failed.append("a non-web markdown link changed") }
            say(failed.isEmpty ? "links: a markdown link shown by its label, its address kept as the link" : "FAIL links:\n" + failed.joined(separator: "\n"))
            exit(failed.isEmpty ? 0 : 1)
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
        if args.contains("--database-test") { exit(databaseTest()) }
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
            // the notice's answer that asks the question again takes them under it (03.12.2026)
            talk.moveChoices(to: last + 3)
            if talk.choicesQuestion != last + 3 || talk.choices != ["Yes", "No"] { failed.append("not moved to their question asked again") }
            talk.lineAdded(last + 3, kind: "assistant")
            if talk.choicesQuestion != last + 3 { failed.append("the line they moved to took them away") }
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
        if let i = args.firstIndex(of: "--watch") {   // its session's id, when the task gave one
            let next = args.indices.contains(i + 1) ? args[i + 1] : ""
            exit(Watch.run(session: next.hasPrefix("-") || next.isEmpty ? nil : next))
        }   // the floating menu's «Watch Clodex», in a Claude session's Monitor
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
            let plan = SessionCompact.plan(s)
            let context = SessionReader.Context.now(s)
            say("context: \(context.size)" + (context.compactedAt.map { "; last compacted " + Times.local($0, "dd.MM HH:mm") } ?? ""))
            switch s.kind {
            case .claude:
                say("Claude Desktop runs it: \(SessionCompact.live(s)); Clodex's Claude subscription sign-in: \(ClaudeSignIn.shared.loggedIn)")
                say("transcript: " + (Executors.transcript(s)?.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") ?? "not found"))
            case .codex:
                let lock = SessionCompact.lock(s.id).path
                say("writer lock: " + (FileManager.default.fileExists(atPath: lock) ? "held by \(SessionCompact.holders(s.id))" : "none")
                    + "; queued in the Codex app: \(CodexApp.queued(s.id))")
            }
            let offer = plan == .go && (context.tokens ?? 0) >= SessionCompact.OFFER_TOKENS
            say("a task sent to it " + (offer ? "is offered a compaction first" : "goes without an offer"))
            guard plan == .go else { say("would not compact: \(plan)\n" + SessionCompact.refusal(plan, s)); exit(0) }
            let how = s.kind == .claude ? "claude " + SessionCompact.claudeArgs(transcript: "<transcript>", model: s.model).joined(separator: " ")
                                        : "codex app-server, thread/resume, thread/compact/start"
            guard args[i] == "--compact-session" else { say("would compact it: " + how); exit(0) }
            do {
                let r = s.kind == .claude ? try SessionCompact.runClaude(s) { say($0) } : try SessionCompact.run(thread: s.id, cwd: s.cwd) { say($0) }
                say("compacted: \(SessionCompact.tokens(r.before)) → \(SessionCompact.tokens(r.after)) tokens"); exit(0)
            } catch {
                say("not compacted: \(error)"); exit(1)
            }
        }
        if let i = args.firstIndex(of: "--compact-then-send"), i + 2 < args.count {
            let found = Executors.named(args[i + 1])
            guard found.count == 1, let s = found.first else { say("\(found.count) sessions fit: name exactly one"); exit(2) }
            let context = SessionReader.Context.now(s), plan = SessionCompact.plan(s)
            let large = (context.tokens ?? 0) >= SessionCompact.OFFER_TOKENS
            guard SessionCompact.step(.ask(nil), byOwner: true, closed: plan == .go, large: large, offered: false) == .offer else {
                say("no offer: \(plan == .go ? "its context is \(context.size), below the threshold" : SessionCompact.refusal(plan, s))"); exit(1)
            }
            say("offer: " + SessionCompact.offerText(s, context: context, tool: "give_task"))
            guard SessionCompact.step(.ask(true), byOwner: true, closed: true, large: large, offered: true) == .compactFirst else { exit(1) }
            guard let row = Outbox.hold(args[i + 2], to: s, mark: SessionCompact.holdMark()) else { say("not held: the outbox row was not saved"); exit(1) }
            say("held in the outbox: row \(row)")
            let began = Date()
            do {
                let r = s.kind == .claude ? try SessionCompact.runClaude(s) { say($0) } : try SessionCompact.run(thread: s.id, cwd: s.cwd) { say($0) }
                say("compacted in \(Int(Date().timeIntervalSince(began))) s: \(SessionCompact.tokens(r.before)) → \(SessionCompact.tokens(r.after)) tokens")
            } catch {
                say("not compacted in \(Int(Date().timeIntervalSince(began))) s: \(error)")
            }
            say("the task: " + Outbox.release(row, s))
            exit(0)
        }
        if args.contains("--compact-session-test") {
            let failed = SessionCompact.selfTest()
            failed.forEach { say("FAILED " + $0) }
            say(failed.isEmpty ? "compact-session: all checks passed" : "compact-session: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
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
        if args.contains("--mcp-switch-test") { exit(mcpSwitchTest()) }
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
            Task { out = await SessionWatch.shared.dryPass(minutes: minutes) }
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
        if args.contains("--web-check") {   // the answering model's own web search: a question, then a follow-up on its answer
            let question = value("--web-check") ?? "What is the latest Python release? Read python.org/downloads and answer in a line."
            say("provider: \(Models.answeringLabel), built-in web: \(Models.builtInWeb)")
            say("instructions: " + Models.webLine(builtIn: Models.builtInWeb, claude: Models.usesClaude))
            var lines: [String]?
            Task {
                var out: [String] = []
                do {
                    if Models.usesClaude {
                        let p = try ClaudeProcess(system: "Answer briefly.", schema: nil, model: ClaudeCli.DIALOG, web: Models.builtInWeb)
                        defer { p.terminate() }
                        let started = Date()
                        for q in [question, "Now read http://localhost:8080/ and say whether it worked."] {
                            out.append("> " + q)
                            out.append(try ClaudeCli.answer(try await p.ask([["type": "text", "text": q]], timeout: 120), schema: false,
                                                            source: "web-check", started: started, model: ClaudeCli.DIALOG).text)
                        }
                    } else {
                        let profile = try await Models.profile()
                        var input: [[String: Any]] = [["role": "user", "content": question]]
                        let tools: [[String: Any]] = Models.builtInWeb ? [["type": "web_search"]] : []
                        // the second request carries the first's output back, as the brain's turns do
                        for q in [nil, "Which site was that from? One word."] as [String?] {
                            if let q { input.append(["role": "user", "content": q]) }
                            out.append("> " + (q ?? question))
                            let r = try await ModelApi.responses(["instructions": "Answer briefly.", "input": input, "tools": tools,
                                                                  "include": ModelApi.include(web: Models.builtInWeb)], profile: profile, source: "web-check", timeout: 90)
                            let output = r["output"] as? [[String: Any]] ?? []
                            out.append("  items: " + output.map { $0["type"] as? String ?? "?" }.joined(separator: ", ")
                                       + " · status \(r["status"] ?? "?")")
                            for s in output where s["type"] as? String == "web_search_call" {
                                out.append("  web_search_call: " + String(decoding: JSON.data(s["action"] ?? [String: Any]()), as: UTF8.self).prefix(160))
                            }
                            out.append("  sites: " + ModelApi.searchedSites(output).joined(separator: ", "))
                            input += output.map(ModelApi.kept)
                            out.append(ModelApi.outputText(r))
                            out.append("  said: " + Speaker.speakable(ModelApi.outputText(r)))
                        }
                    }
                } catch { out.append("failed: \(error)" + ((error as? ModelApi.ServiceError).map { " " + String($0.body.prefix(400)) } ?? "")) }
                lines = out
            }
            wait(300) { lines != nil }
            (lines ?? ["no answer in 300 s"]).forEach(say)
            exit(0)
        }
        if args.contains("--topic-check") {   // the notices' judge on the dialog's last lines: open or finished
            guard let (_, text) = Notices.topicLines() else { say("no dialog"); exit(1) }
            say(text)
            var verdict: (open: Bool, pending: Bool, reason: String)?
            Task { verdict = await Notices.judgeTopic(text) }
            wait(90) { verdict != nil }
            say(verdict.map { "open=\($0.open) pending=\($0.pending): \($0.reason)" } ?? "no verdict")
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
                                    URLError(.notConnectedToInternet), ModelApi.ServiceError(description: "HTTP 500", body: "", code: 500),
                                    ModelApi.ServiceError(description: "The model failed: subscription_sharing_usage_limit_exceeded: The ChatGPT user has reached their usage limit.", body: "{}", code: 0),
                                    ModelApi.ServiceError(description: "HTTP 429", body: "{\"error\": {\"type\": \"usage_limit_reached\", \"resets_in_seconds\": 3600}}", code: 429)]
            let only = Int(value("--plain-errors") ?? "") ?? -1
            for (i, e) in samples.enumerated() where only < 0 || only == i { say("\(i): " + Brain.plain(e)) }
            exit(0)
        }
        if let path = value("--snapshot") { exit(snapshot(path, tab: value("--tab") ?? "dictation")) }
        if args.contains("--stack-bench") { exit(stackBench(value)) }
        if args.contains("--arrow-scroll-test") { exit(arrowScrollTest()) }
        if let path = value("--converse") { exit(converse(path)) }
        if let link = value("--add-voice") {
            var finished = false, got: VoicePack?
            ModelDownloads.shared.voice(link: link) { got = $0; finished = true }
            wait(3600) { finished }
            guard let got else { say("not added: \(ModelDownloads.shared.progress[ModelDownloads.VOICE_LINK]?.text ?? "")"); exit(1) }
            say("added \(got.id) (\(got.name), \(got.language)) → \(VoiceStore.dir(got).path)")
            var left = PiperVoice.languageFilesMissing(got.spoken)
            if !left.isEmpty {
                PiperVoice.downloadLanguageFiles(got.spoken)
                wait(3600) { left = PiperVoice.languageFilesMissing(got.spoken); return left.isEmpty }
            }
            say(left.isEmpty ? "language files ready" : "still missing: \(left.joined(separator: ", "))")
            exit(0)
        }
        if args.contains("--sessions") {
            // this Mac's recent sessions, read only (owner 01.12.2026: a Codex dispatcher has no ListAgents); the last
            // SessionState.TURN_DAYS days, the newest first
            let t = Date(), since = Date().addingTimeInterval(-SessionState.TURN_DAYS * 86400)
            let all = Executors.quickList().filter { $0.updated > since }
            let iso = ISO8601DateFormatter()
            if args.contains("--json") {
                let rows: [[String: Any]] = all.map {
                    ["id": $0.id, "kind": $0.kind.rawValue, "title": $0.title, "folder": ExecutorMap.tilde($0.cwd), "model": $0.model,
                     "open": $0.open, "blocked": $0.blocked, "updated": iso.string(from: $0.updated)]
                }
                print(String(decoding: JSON.data(rows, options: [.prettyPrinted, .withoutEscapingSlashes]), as: UTF8.self))
                exit(0)
            }
            for s in all {
                say("\(s.id) · \(s.agent) · «\(s.title)» · \(s.cwd.isEmpty ? "no folder" : ExecutorMap.tilde(s.cwd)) · "
                    + (s.model.isEmpty ? "model unknown" : Executors.short(s.model)) + (s.open ? " · open" : "")
                    + (s.blocked.isEmpty ? "" : " · can't take messages: \(s.blocked)") + " · \(iso.string(from: s.updated))")
            }
            say("\(all.count) sessions of the last \(Int(SessionState.TURN_DAYS)) days in \(Int(Date().timeIntervalSince(t) * 1000)) ms")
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
        if let i = args.firstIndex(of: "--read-session"), i + 1 < args.count {   // <session id> [words | --state]
            let only = i + 2 < args.count && args[i + 2] == "--state"
            say(SessionReader.tool(["session": args[i + 1], "query": i + 2 < args.count && !only ? args[i + 2] : "", "state_only": only]).text); exit(0)
        }
        if let i = args.firstIndex(of: "--questions-gather") {   // one gathering, as the tool question_work's gather
            let days = i + 1 < args.count ? Int(args[i + 1]) ?? SessionWatch.DAYS : SessionWatch.DAYS
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in say(await SessionWatch.shared.gather(days: days)); done.signal() }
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
            let d = UserDefaults.standard, key = SessionWatch.LAST_KEY, kept = d.dictionary(forKey: key)
            let t = Date().timeIntervalSince1970 - 120
            d.set(["started": t, "days": 3], forKey: key)
            let cut = SessionWatch.shared.lastGathering()
            d.set(["started": t, "days": 3, "finished": t + 27, "summary": "looked at 25 changed sessions, 12 model calls, 4 new questions, 2 closed"], forKey: key)
            let done = SessionWatch.shared.lastGathering()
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
            // a notice names its project by its session's folder; none for no session
            if !Notices.project("").isEmpty { failed.append("a project for no session") }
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
        if args.contains("--retry-test") {   // a dropped connection tried again with growing waits (QuickModel.retried)
            var done = false, out: [String] = []
            Task {
                let lost = ModelApi.ServiceError(description: "lost", body: "", code: 0, network: .networkConnectionLost)
                var n = 0
                let got = try? await QuickModel.retried("test") { () async throws -> Int in n += 1; if n < 3 { throw lost }; return n }
                if got != 3 { out.append("a drop twice, then an answer: got \(got.map(String.init) ?? "a failure") after \(n) tries") }
                n = 0
                let quick = try? await QuickModel.retried("test", afterTimeout: false) { () async throws -> Int in n += 1; if n < 3 { throw lost }; return n }
                if quick != nil || n != 2 { out.append("the corrector tries only once more: \(n) tries") }
                n = 0
                let refused = ModelApi.ServiceError(description: "HTTP 400", body: "", code: 400)
                _ = try? await QuickModel.retried("test") { () async throws -> Int in n += 1; throw refused }
                if n != 1 { out.append("the model's own answer is not tried again: \(n) tries") }
                done = true
            }
            wait(30) { done }
            out.forEach { say("FAIL retry: \($0)") }
            say(out.isEmpty && done ? "retry: all checks passed" : "retry: failed")
            exit(out.isEmpty && done ? 0 : 1)
        }
        if args.contains("--date-speech-test") {   // a day before a month's name said as an ordinal (the 2nd of December, not two December)
            let failed = TextNorm.dayMonthTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "date speech: all checks passed" : "date speech: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--limit-pause-test") {   // a spent limit pauses the quick model's calls until it resets
            let failed = QuickModel.pauseTest()
            failed.forEach { say("FAIL \($0)") }
            say(failed.isEmpty ? "limit pause: all checks passed" : "limit pause: \(failed.count) failed")
            exit(failed.isEmpty ? 0 : 1)
        }
        if args.contains("--try-test") {   // ClodexTry returns an Objective-C exception instead of ending the app (Speaker's tap)
            let e = ClodexTry { NSException(name: .genericException, reason: "try test", userInfo: nil).raise() }
            let none = ClodexTry {}
            let ok = e?.reason == "try test" && none == nil
            say(ok ? "try: an exception caught, none when nothing is thrown" : "try: FAIL caught=\(e?.reason ?? "nil") none=\(none == nil)")
            exit(ok ? 0 : 1)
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
        // a new dispatcher or watching chat registers itself, both alike
        for (flag, role, what) in [("--dispatcher-register", "dispatcher", "sets this chat as the dispatcher"),
                                   ("--watch-register", "watch", "starts the watching in this chat")] {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { continue }
            let session = ProcessInfo.processInfo.environment["CLAUDE_CODE_HOST_SESSION_ID"] ?? ""
            guard !session.isEmpty else { say("run it from the Claude Desktop chat Clodex opened for it"); exit(2) }
            guard Inbox.register(key: args[i + 1], session: session, role: role) else { exit(1) }
            say("sent to Clodex: it checks the key and \(what)"); exit(0)
        }
        if let i = args.firstIndex(of: "--route") {   // --route <id> <key> <target> ["<why>"]: the dispatcher's choice
            let rest = Array(args[(i + 1)...])
            guard rest.count >= 3 else { say("usage: --route <id> <key> <target> \"<why>\""); exit(2) }
            guard Inbox.route(id: rest[0], nonce: rest[1], target: rest[2], why: rest.count > 3 ? rest[3] : "") else { exit(1) }
            // the running app checks the key; its answer is not seen here
            say("sent to Clodex"); exit(0)
        }
        if let i = args.firstIndex(of: "--forwarded") {   // --forwarded <ref> <key> ok|"<why not>": the dispatcher forwarded a kept item
            let rest = Array(args[(i + 1)...])
            guard rest.count >= 3 else { say("usage: --forwarded <ref> <key> ok|\"<why not>\""); exit(2) }
            guard Forward.valid(rest[0]) else { say("not a ref Clodex gave: \(rest[0])"); exit(2) }
            guard Inbox.forwarded(ref: rest[0], nonce: rest[1], result: rest[2]) else { exit(1) }
            say("sent to Clodex"); exit(0)
        }
        if let i = args.firstIndex(of: "--ask") {   // --ask <session id> [--priority 0|1|2] "<question>" ["<option>" …]
            var rest = Array(args[(i + 1)...]), priority = 1
            if rest.count >= 3, rest[1] == "--priority" { priority = Int(rest[2]) ?? 1; rest.removeSubrange(1...2) }
            guard rest.count >= 2 else { say("usage: --ask <session id> [--priority 0|1|2] \"<question>\" [\"<option>\" …]"); exit(2) }
            guard Inbox.ask(session: rest[0], text: rest[1], options: Array(rest.dropFirst(2)), priority: priority) else { exit(1) }
            say("asked: Clodex tells the user (now, or when it starts) and sends the answer back"); exit(0)
        }
        if let i = args.firstIndex(of: "--fix") {   // --fix <key> "<problem>" ["<details>"]: the watching session's fix
            let rest = Array(args[(i + 1)...])
            guard rest.count >= 2, !rest[1].isEmpty else { say("usage: --fix <key> \"<problem>\" [\"<details>\"]"); exit(2) }
            guard Inbox.fix(key: rest[0], problem: rest[1], details: rest.count > 2 ? rest[2] : "") else { exit(1) }
            // the running app checks the key; its answer is not seen here
            // queued only (03.12.2026: «sent» was printed for a fix that then went nowhere): the outcome comes as a log line
            say("queued for Clodex: it checks the key, hands the fix on and tells the user; whether it went comes in your next events as a «watch: fix handed on» or «watch: fix not sent» line"); exit(0)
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

    static func say(_ text: String) { try? FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8)) }

    /// A tiny task as a Codex job would run it (CodexJobs.spawn, the detached helper), its files in the folder.
    /// own: a new thread as Clodex's own sessions get it (its folder and the inbox writable): the turn writes a line in
    /// its folder and one beside the inbox's files, and must do so without asking.
    private static func codexCheck(_ folder: String, thread: String?, own: Bool = false) -> Int32 {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let mark = "check-\(Int(Date().timeIntervalSince1970))"
        let inboxProbe = Inbox.dir.appendingPathComponent(".\(mark).probe").path
        let task = own ? "Run exactly these two shell commands, each as is (no other command, no escalation): printf '\(mark)\\n' >> '\(folder)/\(mark).txt' ; and: printf x > '\(inboxProbe)' . Then reply with the single word: ok" : "Reply with the single word: ok"
        say("ask_codex here goes on in: " + (CodexApp.thread(for: folder).map { "\($0.title) (\($0.id))" } ?? "a new thread"))
        let prefix = folder + "/.clodex-check-\(Int(Date().timeIntervalSince1970))"
        let pid: pid_t
        do {
            pid = try CodexJobs.spawn(prefix: prefix, task: task, cwd: folder, thread: thread,
                                      name: thread == nil ? "Clodex check" : nil, writable: own ? CodexJobs.ownWritable : [])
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
        var wrote = true
        if own {
            let note = FileManager.default.fileExists(atPath: "\(folder)/\(mark).txt"), probe = FileManager.default.fileExists(atPath: inboxProbe)
            say("written without asking: its folder \(note ? "yes" : "NO"), the inbox \(probe ? "yes" : "NO")")
            try? FileManager.default.removeItem(atPath: inboxProbe)
            try? FileManager.default.removeItem(atPath: "\(folder)/\(mark).txt")
            wrote = note && probe
            if let state = CodexApp.file("state_"), !id.isEmpty {
                say("sandbox kept for the thread: " + (CodexApp.query(state, "SELECT sandbox_policy FROM threads WHERE id = ?", [id]).first?["sandbox_policy"] as? String ?? "?"))
            }
        }
        return end["status"] as? String == "completed" && listed && wrote ? 0 : 1
    }

    /// The run loop until done() or the limit.
    static func wait(_ limit: Double, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(limit)
        while !done() && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
    }

    static func catalogJson(_ id: String) -> [String: Any]? { SpeechStore.catalogEntry(id) }

    /// MCP servers turned off and on (owner 02.12.2026): the rules on made-up rows, then each configured server off in
    /// a copy of the list (nothing saved): it is not asked and its own tools are gone; on again, both are back.
    private static func mcpSwitchTest() -> Int32 {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append(what) } }
        let a = McpServer(id: "a", url: "https://memory.example.org/mcp", name: "Memory")
        let b = McpServer(id: "b", url: "https://tools.example.org/mcp")
        let old = #"[{"id":"a","url":"https://memory.example.org/mcp","name":"Memory","off":[]}]"#
        let decoded = try? JSONDecoder().decode([McpServer].self, from: Data(old.utf8))
        expect(decoded?.first?.on == true, "a row saved before the switch is on")
        let offA = try? McpServer.switched(["memory": false], in: [a, b])
        expect(offA?.first?.on == false && offA?.last?.on == true, "off by its name, any case; the other stays on")
        let offB = try? McpServer.switched(["tools.example.org": "off"], in: [a, b])
        expect(offB?.last?.on == false, "off by its host")
        let back = offA.flatMap { try? McpServer.switched(["Memory": true], in: $0) }
        expect(back?.allSatisfy(\.on) == true, "on again")
        let saved = (try? JSONEncoder().encode(offA ?? [])).flatMap { try? JSONDecoder().decode([McpServer].self, from: $0) }
        expect(saved?.first?.on == false, "off survives saving")
        expect((try? McpServer.switched(["nothing": false], in: [a, b])) == nil, "an unknown name is an error")
        let twin = McpServer(id: "c", url: "https://memory.example.org/other", name: "Memory")
        expect((try? McpServer.switched(["Memory": false], in: [a, twin])) == nil, "a name two servers share is an error")
        expect((try? McpServer.switched(["Memory": "maybe"], in: [a, b])) == nil, "not true or false is an error")
        say(failed.isEmpty ? "rules: ok" : "rules FAILED: " + failed.joined(separator: "; "))

        // the configured servers, live
        let servers = McpServer.all().filter(\.on)
        let taken = Set(Brain.TOOLS.compactMap { $0["name"] as? String })
        var done = false
        Task {
            func tools(_ list: [McpServer]) async -> (asked: [String], names: Set<String>) {
                McpTools.shared.invalidate()
                await McpTools.shared.refresh(taken: taken, servers: list)
                return (McpTools.shared.asked, McpTools.shared.names())
            }
            for s in servers {
                let own = await tools([s]).names
                let others = await tools(servers.filter { $0.id != s.id }).names
                let mine = own.subtracting(others)
                if own.isEmpty { say("\(s.title): no tools listed (not reachable now), skipped"); continue }
                let off = await tools(servers.map { x in var y = x; if y.id == s.id { y.disabled = true }; return y })
                let on = await tools(servers)
                let notAsked = !off.asked.contains(s.id), gone = off.names.isDisjoint(with: mine)
                let asked = on.asked.contains(s.id), backAgain = mine.isSubset(of: on.names)
                let ok = notAsked && gone && asked && backAgain
                if !ok { failed.append("\(s.title) off/on") }
                say("\(s.title): \(ok ? "ok" : "FAILED") — off: not asked \(notAsked), its \(mine.count) own tools gone \(gone); "
                    + "on again: asked \(asked), tools back \(backAgain)")
            }
            McpTools.shared.invalidate()
            done = true
        }
        wait(300) { done }
        if servers.isEmpty { say("no MCP servers on in Settings: the live part skipped") }
        say(failed.isEmpty ? "all passed" : "FAILED: " + failed.joined(separator: "; "))
        return failed.isEmpty ? 0 : 1
    }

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

    /// The Dictation tab in an off-screen window, as a PNG (a look without the owner's screen).
    private static func snapshot(_ path: String, tab: String) -> Int32 {
        _ = NSApplication.shared
        let (root, size): (AnyView, NSSize) = switch tab {
        case "developer": (AnyView(DeveloperView().environmentObject(Settings.shared)), NSSize(width: 640, height: 1000))
                case "ai": (AnyView(AIView().environmentObject(Settings.shared).environmentObject(ClaudeSignIn.shared)), NSSize(width: 640, height: 1700))
        case "updates", "update-problem":
            (AnyView(Form { Section("Updates") { UpdatesRow() } }.formStyle(.grouped).onAppear { Updater.shared.preview(problem: tab == "update-problem") }),
                         NSSize(width: 640, height: 320))
        case "prompts": (AnyView(PromptsView()), NSSize(width: 640, height: 1100))
        case "general": (AnyView(GeneralView().environmentObject(Settings.shared)), NSSize(width: 640, height: 900))
        case "keyboard": (AnyView(KeyboardView().environmentObject(Settings.shared)), NSSize(width: 640, height: 700))
        case "permissions": (AnyView(PermissionsView().environmentObject(Settings.shared)), NSSize(width: 640, height: 800))
        case "other": (AnyView(OtherView().environmentObject(Settings.shared)), NSSize(width: 640, height: 700))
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
    /// The shared golden files (a folder of textnorm_golden_*.tsv, g2p_golden_*.tsv: text<TAB>expected, \n for a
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

}
