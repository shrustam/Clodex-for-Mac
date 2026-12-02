import AppKit
import AVFoundation
import os
import Combine
import Foundation
import Speech

/// A message of the conversation shown above the floating button (and later in the Chats window).
struct Message: Identifiable, Equatable {
    enum Who: String, Codable { case me, clodex, tool }
    var id = UUID()
    let who: Who
    let text: String
    /// The agent session the message is about (a Claude chat's local_… id or a Codex thread's): the dialog's button
    /// opens it (owner 29.11.2026).
    var session: String? = nil
    /// What the line shows when clicked (a tool line: the message sent to an executor; owner 30.11.2026), or Clodex's
    /// text block under his answer (TextBlock).
    var detail: String? = nil
    /// The text block's title (the dialog table's name column).
    var title: String? = nil
}

/// A long text shown, not said (owner 30.11.2026: «long text goes into a collapsible block, as Telegram's quotes; aloud
/// only a short intro; I open it, read it and copy it»): the model's show_text, a fenced ``` part of an answer, or the
/// tail of an answer too long to say. Kept as the answer's line's detail, its title in the line's name.
struct TextBlock: Equatable {
    var title: String
    var text: String

    /// An answer spoken this long at most; the rest is boxed (the model is told to use show_text long before).
    static let HARD = 1500
    /// What stays spoken of an answer too long: its first sentences up to this.
    static let INTRO = 400

    /// Several blocks of one turn as one: the titles joined, the texts one after another.
    static func joined(_ blocks: [TextBlock]) -> TextBlock? {
        guard let first = blocks.first else { return nil }
        if blocks.count == 1 { return first }
        return TextBlock(title: blocks.map(\.title).joined(separator: " · "),
                         text: blocks.map { $0.title + "\n\n" + $0.text }.joined(separator: "\n\n"))
    }

    /// The block written into a text that is told later (a notice, a telling made ready), fenced: answer() boxes it
    /// again when that text is said, the model sees it whole when it tells it.
    static func attach(_ text: String, _ block: TextBlock?) -> String {
        guard let block else { return text }
        var longest = 0, run = 0
        for ch in block.text { run = ch == "`" ? run + 1 : 0; longest = max(longest, run) }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return text + "\n\n" + fence + block.title + "\n" + block.text + "\n" + fence
    }

    private static let FENCED = try! NSRegularExpression(pattern: "(`{3,})([^\\n`]*)\\n?([\\s\\S]*?)(?:\\n?\\1(?!`)|$)")

    /// What of an answer is said and what is shown as a block: the fenced parts boxed (Speaker.speakable only dropped
    /// the backticks, so code was read out), and beyond HARD the rest after the first sentences (boxed: true).
    static func split(_ answer: String, block given: TextBlock? = nil) -> (said: String, block: TextBlock?, boxed: Bool) {
        var blocks = given.map { [$0] } ?? []
        var said = answer
        let ns = answer as NSString
        let found = FENCED.matches(in: answer, range: NSRange(location: 0, length: ns.length))
        if !found.isEmpty {
            var kept = "", at = 0
            for m in found {
                kept += ns.substring(with: NSRange(location: at, length: m.range.location - at))
                at = NSMaxRange(m.range)
                let title = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                let body = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .newlines)
                if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(TextBlock(title: title.isEmpty ? "Text" : title, text: body))
                } else if !title.isEmpty {
                    blocks.append(TextBlock(title: "Text", text: title))   // ```inline``` on one line
                }
                kept += " "
            }
            kept += ns.substring(from: at)
            said = kept.replacingOccurrences(of: #"[ \t]*\n[ \t\n]*"#, with: "\n", options: .regularExpression)
                .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        }
        said = said.trimmingCharacters(in: .whitespacesAndNewlines)
        var boxed = false
        if said.count > HARD {
            // the first sentences said, the rest shown
            var end = said.startIndex, pieces = 0
            for piece in Speaker.fragments(said) {
                guard let r = said.range(of: piece, range: end..<said.endIndex) else { break }
                if pieces > 0 && said.distance(from: said.startIndex, to: r.upperBound) > INTRO { break }
                end = r.upperBound; pieces += 1
            }
            var cut = ""
            if pieces == 0 || said.distance(from: said.startIndex, to: end) > INTRO * 2 {
                // no sentence end early enough: cut at a space near INTRO
                end = said.index(said.startIndex, offsetBy: INTRO)
                if let space = said[..<end].lastIndex(where: \.isWhitespace) { end = space }
                cut = "…"
            }
            let rest = said[end...].trimmingCharacters(in: .whitespacesAndNewlines)
            blocks.append(TextBlock(title: "More", text: (cut.isEmpty ? "" : cut) + rest))
            said = said[..<end].trimmingCharacters(in: .whitespacesAndNewlines) + cut
            boxed = true
        }
        let block = joined(blocks)
        if said.isEmpty, let block { said = block.title }   // only a block: its title is the line's text
        return (said, block, boxed)
    }
}

/// A voice conversation with Clodex (owner 27.11.2026): started and stopped by a right click on the floating button.
/// The microphone runs the whole time; the downloaded speech model (the one Speech chooses, as the dictation's) turns
/// it into text — a partial result about once a second, a phrase at each pause. Everything said since the last request
/// waits in `pending`; a stop word at the end of a phrase (StopWords) or the Send button sends it. The bubble shows the
/// end of it as subtitles. While the conversation is on, the dictation's key is not needed: it is not stopped, but one
/// microphone at a time is the user's business.
final class Conversation: ObservableObject {
    /// The UserDefaults keys this keeps.
    enum Key {
        static let draft = "draft"
        static let lastSaid = "last_said"
        static let lastReply = "last_reply"
        static let spokeAt = "spoke_at"
        static let requestAt = "request_at"
    }

    static let shared = Conversation()
    static let HISTORY = 30

    enum State { case listening, thinking, speaking }

    @Published private(set) var active = false
    @Published private(set) var state = State.listening {
        didSet {
            if state == .listening && oldValue != .listening && staleRecognizer { DispatchQueue.main.async { self.recheckRecognizer() } }
            // owner 30.11.2026: the metronome at once on the stop word, so it is clear Clodex took the request — not
            // seconds later, when the model's turn begins after the corrector (the turn keeps it going and ends it)
            // a request sent: said with the stop word, ↩ or the Send button, an answer clicked — all come here
            if state == .thinking && oldValue != .thinking && Settings.shared.metronome {
                Cues.shared.thinkStart()
                Log.info("conversation", "metronome on: a request sent")
            }
            // cancelled, or done unsaid; or said with no model turn going on (a reply made ready, a notice's quick yes)
            if state == .listening && (oldValue == .thinking || (oldValue == .speaking && !Brain.shared.busy)) { Cues.shared.thinkStop() }
        }
    }
    /// The draft: said (whole phrases) and typed since the last request. It outlives a conversation and the app (owner
    /// 27.11.2026: speech begun, the conversation closed and opened again — the speech goes on), and the owner may
    /// edit it in the bubble; a new phrase goes in at the cursor when one is set there, else at the end.
    @Published var pending = UserDefaults.standard.string(forKey: Key.draft) ?? "" {
        didSet {
            if pending != oldValue { UserDefaults.standard.set(pending, forKey: Key.draft) }
            // owner 28.11.2026: Undo gives back only the last correction as it came; once the draft changed, nothing
            if let c = corrected, pending != c { corrected = nil; beforeCorrection = nil }
        }
    }
    /// The corrector's text as it came: Undo works while the draft is still exactly it.
    private var corrected: String?
    @Published private(set) var partial = ""        // the phrase still being said
    /// The draft before the corrector changed it: Correct pressed again gives it back.
    @Published private(set) var beforeCorrection: String?
    /// The owner's selection in the draft (UTF-16; an empty one is the cursor) while the bubble's text has the focus:
    /// a recognized piece replaces it, as macOS's own dictation does (owner 27.11.2026).
    var selection: NSRange?
    /// The last request sent: a cancelled one comes back into the draft.
    private var lastRequest = ""
    // what Clodex says now (subtitles while speaking); kept across restarts with spokeAt: whether a question waits
    /// Clodex's last words, kept across starts and restarts (reply is cleared at a start): whether they asked something.
    private(set) var lastSaid = UserDefaults.standard.string(forKey: Key.lastSaid) ?? "" {
        didSet { UserDefaults.standard.set(lastSaid, forKey: Key.lastSaid) }
    }
    @Published private(set) var reply = UserDefaults.standard.string(forKey: Key.lastReply) ?? "" {
        didSet { if reply != oldValue { UserDefaults.standard.set(reply, forKey: Key.lastReply) } }
    }
    @Published private(set) var history: [Message] = Conversation.loadHistory()
    /// When the notices being told came (Notices.received), shown under the subtitles while the telling is spoken, never
    /// said (owner 29.11.2026); gone when it ends or the next request starts.
    @Published private(set) var received: String?
    /// The told thing's icon (a notice's bell, a question's mark), beside its time while it is spoken.
    @Published private(set) var receivedIcon: String?
    /// The bubble as while a told thing is said, nothing spoken (--told-bubble-test's drawings); nil text — back as it was.
    func preview(_ text: String?, received: String? = nil, icon: String? = nil) {
        if let text { reply = text } else if let kept = UserDefaults.standard.string(forKey: Key.lastReply) { reply = kept }
        self.received = received
        receivedIcon = icon
        state = text == nil ? .listening : .speaking
    }
    @Published private(set) var problem: String?
    /// A line the bubble shows outside a conversation: the speech model downloading, a missing permission.
    @Published private(set) var notice: String?
    private var downloadWatch: NSObjectProtocol?

    /// The brain (Clodex's model turn). Without one a request only shows in the history.
    /// The request and the pictures pasted into the draft (PNG).
    var onRequest: ((String, [Data]) -> Void)?
    /// Pictures pasted into the draft (owner 27.11.2026): they go with the next request.
    @Published private(set) var images: [NSImage] = []
    private var speakingWatch: AnyCancellable?

    init() {
        // Clodex never hears himself (27.11.2026: Settings' Listen said the greeting into a running conversation and
        // it became the user's words): whatever he says — an answer, the greeting, a voice sample — mutes the microphone
        speakingWatch = Speaker.shared.$speaking.dropFirst().removeDuplicates().sink { [weak self] on in
            guard let self else { return }
            let now = Date().timeIntervalSince1970
            // owner 28.11.2026: the echo cancelling still let his own voice through, so the microphone is not heard
            // while he speaks, echo cancelled or not; a click on the button stops his speech (hush); the cancelling is
            // to be taken up later. TALK_OVER brings back talking over him.
            let open = Self.TALK_OVER && Speaker.shared.listening && Speaker.shared.echoCancelled
            self.work.async {
                if on && !open { self.muteUntil = .infinity }
                else if on { return }
                else { self.muteUntil = self.muteUntil == .infinity ? now + Self.TAIL_S : max(self.muteUntil, now + Self.TAIL_S) }
            }
        }
    }

    func attach(_ image: NSImage) {
        images.append(image)
        Log.info("conversation", "picture pasted", ["width": Int(image.size.width), "height": Int(image.size.height)])
    }

    func detach(_ index: Int) { if images.indices.contains(index) { images.remove(at: index) } }

    /// The bubble's Clear (owner 27.11.2026): the draft's text and pictures go.
    func clearDraft() {
        if correcting { correct() }   // a running correction is cancelled, its answer dropped
        pending = ""; images = []; beforeCorrection = nil; selection = nil
        Log.info("conversation", "draft cleared")
    }
    /// The corrector. Without one the Correct button is off.
    var corrector: ((String, @escaping (String?) -> Void) -> Void)?

    private var converter: AVAudioConverter?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private let work = DispatchQueue(label: "clodex.conversation", qos: .userInitiated)
    private var speech: OnnxSpeech?
    private var speechId = ""
    private var speechTicket = 0   // its hold in SpeechModels
    private var waiting: [Float] = []
    private var muteUntil = 0.0
    private(set) var startedAt = Date()

    var model: SpeechModel? { let m = SpeechStore.chosen(); return m.builtIn ? nil : m }
    var canCorrect: Bool { corrector != nil && !pending.isEmpty }
    /// The corrector works on the draft (the Correct button spins).
    @Published private(set) var correcting = false
    /// The request being sent: the bubble shows it while Clodex thinks, from the stop word on (owner 28.11.2026: the
    /// previous request showed while auto-correct ran, then changed).
    @Published private(set) var asked = ""
    /// The request is in the dialog (sent, past the corrector): while Clodex thinks the bubble would only repeat it
    /// (owner 30.11.2026), so it hides.
    @Published private(set) var requestInDialog = false
    /// Posted when a request goes into the dialog: the dialog scrolls to its end (owner 30.11.2026).
    static let sent = Notification.Name("Conversation.sent")
    /// Answers the owner can click under the dialog (owner 30.11.2026: «after "Send it?" a button "Yes, send it"; several
    /// answers may be offered»): set by the model's offer_choices with its question. They belong to that question,
    /// shown under it while it is the dialog's last line (FloatingUI.choicesLine): the owner's next line, or the answer to his next request, takes
    /// them away; a notice told meanwhile does not. Brought back after a restart only while it is the last line.
    /// Shown only once the answer that asks the question is in the dialog (owner 30.11.2026: they came before the
    /// message — a click would answer something not there yet); `offered` holds them until then.
    @Published var choices: [String] = []
    private var offered: [String] = []
    static let CHOICES = "choices_kept"
    /// The dialog's last line when they were offered, and then the answer that asks the question (0: not written yet).
    private var choicesAfter: Int64 = 0
    /// The question's line: its answers are shown under it while it is the dialog's last line (owner 30.11.2026).
    @Published private(set) var choicesQuestion: Int64 = 0
    /// When the answers were offered: how long their decision has waited (Notices.decisionWaiting).
    private(set) var choicesAt = Date.distantPast

    /// A decision waiting for the owner: answers kept for a question he has not answered — its line, its question
    /// sentence (empty when none fits) and when it was offered; nil — none.
    var waitingDecision: (line: Int64, question: String, at: Date)? {
        guard !offered.isEmpty, choicesQuestion > 0 else { return nil }
        let text = DialogFeed.shared.lines.last(where: { $0.id == choicesQuestion })?.text ?? ""
        return (choicesQuestion, Self.lastQuestion(text), choicesAt)
    }

    /// The text's last sentence that asks («Send it?»), at most 200 characters; empty — none.
    static func lastQuestion(_ text: String) -> String {
        guard let mark = text.lastIndex(of: "?") else { return "" }
        let start = text[..<mark].lastIndex(where: { ".!?\n".contains($0) }).map { text.index(after: $0) } ?? text.startIndex
        let sentence = text[start...mark].trimmingCharacters(in: .whitespacesAndNewlines)
        return sentence.count <= 200 ? sentence : ""
    }

    /// The answers kept go under a newer line of Clodex's that asks their question again (a notice told over the
    /// decision took the last line).
    func moveChoices(to line: Int64) {
        guard !offered.isEmpty, line > choicesQuestion else { return }
        choicesQuestion = line
        choices = offered
        keepChoices()
        Log.info("bubble", "choices moved to their question asked again", ["line": line])
    }

    /// question: the answer that asks it when it is written already (the check after the answer), else the next one.
    func offer(_ options: [String], question: Int64 = 0) {
        choicesAfter = question > 0 ? question - 1 : Transcript.lastId()
        choicesQuestion = question
        choicesAt = Date()
        offered = options
        choices = question > 0 ? options : []
        keepChoices()
    }

    /// A line written to the dialog: Clodex's first answer after the offer is the question; any later line ends them.
    /// answering: the line answers the owner's request (by default: Clodex thinks over one).
    func lineAdded(_ id: Int64, kind: String, answering: Bool? = nil) {
        guard !offered.isEmpty, id > choicesAfter else { return }
        // the owner's own line answers them, however it came (typed, said, clicked; owner 30.11.2026: they stayed after
        // an answer said aloud), also before the question's line is written
        if kind == "user" { dropChoices("the owner answered", line: id); return }
        if choicesQuestion == 0 {
            if kind == "assistant" { choicesQuestion = id; choicesAt = Date(); choices = offered; keepChoices() }
            return
        }
        // owner 30.11.2026: a notice or an update told meanwhile
        // (unasked, not an answer to him) leaves them — at 17:03 an update told over «Send it?» took its buttons and the
        // owner had to ask for it again; a line of the answer to his own request still ends them
        guard id > choicesQuestion, answering ?? (state == .thinking) else { return }
        dropChoices("a newer line", line: id)
    }

    private func dropChoices(_ why: String, line: Int64 = 0) {
        Log.info("bubble", "choices gone", ["why": why, "line": line, "shown": !choices.isEmpty])
        choices = []; offered = []; choicesAfter = 0; choicesQuestion = 0
        UserDefaults.standard.removeObject(forKey: Self.CHOICES)
    }

    private func keepChoices() {
        UserDefaults.standard.set(["options": offered, "after": choicesAfter, "question": choicesQuestion], forKey: Self.CHOICES)
    }

    /// At launch: the answers kept, if the question they belong to is still the dialog's last line.
    func restoreChoices() {
        guard let kept = UserDefaults.standard.dictionary(forKey: Self.CHOICES), let options = kept["options"] as? [String],
              !options.isEmpty, let question = (kept["question"] as? NSNumber)?.int64Value, question > 0,
              Transcript.lastId() == question else { UserDefaults.standard.removeObject(forKey: Self.CHOICES); return }
        choicesAfter = (kept["after"] as? NSNumber)?.int64Value ?? 0
        choicesQuestion = question
        choicesAt = Date()
        offered = options
        choices = options
        Log.info("bubble", "choices back after the restart", ["count": options.count])
    }

    /// A choice clicked: sent as the owner's own answer, as if typed and sent (no corrector: it is his words already).
    func choose(_ option: String) {
        guard choices.contains(option) else { return }
        Log.info("bubble", "choice clicked", ["of": choices.count])
        hush("an answer clicked")   // the rest of what he says is answered already
        dispatch(option)
    }
    private var correction = 0      // a cancelled correction's answer is dropped

    /// The greeting is being said: clicks wait for it (owner 27.11.2026: a second click cut it off unheard).
    private(set) var greeting = false
    /// When the owner last ended the conversation with a click: news ready after it stays unsaid (owner 29.11.2026).
    private(set) var endedByClick = Date.distantPast

    func toggle() {
        if greeting { Log.info("conversation", "click during the greeting: ignored"); return }
        if active { endedByClick = Date(); stop("click"); return }
        if Greeting.due { greet(); return }
        start()
    }

    /// The owner asked by voice to end the dialog (owner 02.12.2026: «you need a way to end the dialog»; the brain's
    /// end_dialog): it ends as the button does, once the turn's answer (the goodbye) is said; a turn with nothing to
    /// say ends it at once. Ending it now would keep the goodbye unsaid as a notice (the turn's «dialog is off»).
    /// His next request, or two minutes without an answer, drops the wish.
    private(set) var endAsked: Date?
    static let END_WAIT_S = 120.0
    func endAfterAnswer() {
        guard active else { return }
        endAsked = Date()
        Log.info("conversation", "the owner asked to end the dialog: after the answer")
    }
    /// The answer is said (or there is none): the dialog ends, if he asked for it in time.
    private func endIfAsked(_ how: String) {
        guard let at = endAsked else { return }
        endAsked = nil
        guard active, Date().timeIntervalSince(at) < Self.END_WAIT_S else { return }
        endedByClick = Date()   // as the button: news ready after it stays unsaid (owner 29.11.2026)
        stop("asked by voice, " + how)
    }

    /// The first click after installation: the greeting is said and shown, then the microphone is asked and the
    /// conversation starts.
    private func greet() {
        Greeting.done()
        greeting = true
        // never locked for good: a voice that fails without its done() frees the button after a minute
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.greeting = false }
        // nothing can listen yet (no macOS recognizer for the language, no model): the download starts now and the
        // greeting says so (owner 27.11.2026)
        let downloading = !canListenNow
        if downloading { downloadModel() }
        let text = Greeting.text + (downloading ? " " + Greeting.downloading : "")
        add(Message(who: .clodex, text: text))
        reply = text
        state = .speaking
        Log.info("conversation", "greeting", ["language": Defaults.language])
        Speaker.shared.speak(text) { [weak self] in
            guard let self else { return }
            self.greeting = false
            self.spokeAt = Date()
            if self.state == .speaking && self.reply == text { self.state = .listening }
            if !downloading { self.start() }
        }
    }

    /// listening: called once the microphone hears for the conversation (the dictation hands it over then).
    /// quiet — no listening cue (a restart of the recognizer, not the owner's start).
    func start(quiet: Bool = false, listening: (() -> Void)? = nil) {
        guard !active else { return }
        // the microphone first: macOS asks once (27.11.2026: on a new Mac the click only beeped, nothing was asked)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            Log.info("conversation", "asking for the microphone")
            NSApp.activate()
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { if ok { self.start() } else { self.denied() } } }
            return
        default:
            denied()
            return
        }
        // then the recognizer (owner 27.11.2026): macOS's own by default; a downloaded model when Use Custom
        // Recognizer is on, or when macOS has no on-device recognizer for the language (it downloads the first time)
        var recognizer: SFSpeechRecognizer?
        if !(Dictation.shared.enabled && model != nil), let r = Self.systemRecognizer {
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: recognizer = r
            case .notDetermined:
                NSApp.activate()
                SFSpeechRecognizer.requestAuthorization { status in
                    DispatchQueue.main.async { if status == .authorized { self.start() } else { self.deniedSpeech() } }
                }
                return
            default: break   // refused: a downloaded model then
            }
        }
        let model = recognizer == nil ? self.model : nil
        if recognizer == nil && model == nil { downloadModel(); return }
        notice = nil
        // the button answers at once (owner 28.11.2026: «faster start and end»): the state and the model's
        // loading first; the microphone — Voice Processing takes 0.8 s, 1.8 s the first time — on the next turn of the
        // main loop, so the button and the bubble are already shown
        let began = Date()
        recognizerKey = recognizer.map { "macOS " + $0.locale.identifier } ?? model?.id ?? ""
        staleRecognizer = false
        active = true
        state = .listening
        problem = nil
        partial = ""; reply = ""
        startedAt = began
        // macOS's recognizer takes one request at a time: while the dictation still has it, dictationStopped()
        // starts the conversation's
        useSystem(recognizer)
        if recognizer == nil, let model { load(model) }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active, self.startedAt == began else { return }
            // the microphone on the speaking engine with macOS's echo cancellation (owner 27.11.2026): Clodex's voice
            // is taken out of what is heard, so the user can talk over him
            do {
                let format = try Speaker.shared.startListening { [weak self] buffer in self?.heard(buffer) }
                // the cue once the microphone hears steadily (owner 28.11.2026: it sounded, he spoke, and for a second
                // nothing was heard — the first start's restart came after the cue)
                self.work.async { self.muteUntil = .infinity }
                Speaker.shared.whenSettled { [weak self] in
                    guard let self, self.active, self.startedAt == began else { return }
                    let until = Date().timeIntervalSince1970 + (quiet ? 0 : Cues.shared.listening()) + 0.05
                    self.work.async { self.muteUntil = until }
                    listening?()
                }
                Log.info("conversation", "start", ["recognizer": recognizer.map { "macOS " + $0.locale.identifier } ?? model?.id ?? "",
                                                   "input": "\(Int(format.sampleRate)) Hz", "ms": Int(Date().timeIntervalSince(began) * 1000)])
            } catch {
                Log.warn("conversation", "microphone did not start", ["error": "\(error)"])
                self.stop("no microphone")
            }
        }
    }

    /// The recognizer the conversation started with ("macOS ru-RU" or a model's id).
    private var recognizerKey = ""
    /// The recognizer changed while Clodex thought or spoke: restarted once he listens again.
    private var staleRecognizer = false

    /// The recognizer the settings choose now, as start() picks it.
    private var wantedRecognizer: String {
        if !(Dictation.shared.enabled && model != nil), let r = Self.systemRecognizer,
           SFSpeechRecognizer.authorizationStatus() == .authorized { return "macOS " + r.locale.identifier }
        return model?.id ?? ""
    }

    /// owner 28.11.2026: a setting that changes the recognizer (macOS | Custom, a model chosen, the layout's language
    /// for macOS's) restarts a conversation that is on — at once while it listens, else when it listens again.
    func recheckRecognizer() {
        guard active, !greeting, !recognizerKey.isEmpty else { staleRecognizer = false; return }
        let wanted = wantedRecognizer
        guard !wanted.isEmpty, wanted != recognizerKey else { staleRecognizer = false; return }
        guard state == .listening, partial.isEmpty else { staleRecognizer = true; return }
        staleRecognizer = false
        // owner 29.11.2026: switching the layout played the stop and start sounds every time — macOS's recognizer of
        // the other language takes over the running microphone, without a sound
        if recognizerKey.hasPrefix("macOS "), wanted.hasPrefix("macOS "), let r = Self.systemRecognizer {
            Log.info("conversation", "recognizer changed: swapped", ["from": recognizerKey, "to": wanted])
            recognizerKey = wanted
            useSystem(r)
            return
        }
        Log.info("conversation", "recognizer changed: restarted", ["from": recognizerKey, "to": wanted])
        stop("recognizer changed", quiet: true)
        DispatchQueue.main.async { self.start(quiet: true) }
    }

    // MARK: macOS's own recognizer (Speech framework, on this Mac only)

    /// The on-device recognizer for the selected language, falling back to the system language.
    static var systemRecognizer: SFSpeechRecognizer? {
        for id in recognizerLocales() {
            if let r = SFSpeechRecognizer(locale: Locale(identifier: id)), r.supportsOnDeviceRecognition { return r }
        }
        return nil
    }

    private static var systemLanguageLocale: String { Locale.preferredLanguages.first ?? "en-US" }

    static func recognizerLanguage(for selection: String) -> String? {
        switch selection {
        case Dictation.defaultRecognitionLanguage:
            return Locale(identifier: systemLanguageLocale).language.languageCode?.identifier
        case "": return Layouts.language
        default: return selection
        }
    }

    /// Try the selected language with the user's preferred regions, then other supported regions and the system locale.
    static func recognizerLocales() -> [String] {
        let chosen = Dictation.savedRecognitionLanguage
        let systemLocale = systemLanguageLocale
        var ids = chosen == Dictation.defaultRecognitionLanguage ? [systemLocale] : []
        if let lang = recognizerLanguage(for: chosen), !lang.isEmpty {
            ids += Locale.preferredLanguages.filter { $0.hasPrefix(lang + "-") || $0 == lang }
            if let region = Locale.current.region?.identifier { ids.append(lang + "-" + region) }
            ids.append(["en": "en-US", "zh": "zh-CN", "ja": "ja-JP", "ko": "ko-KR", "uk": "uk-UA", "pt": "pt-BR"][lang] ?? lang + "-" + lang.uppercased())
            ids += cachedSupported.filter { $0.hasPrefix(lang + "-") || $0.hasPrefix(lang + "_") }.sorted()
        }
        ids.append(systemLocale)
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
    private static let cachedSupported = SFSpeechRecognizer.supportedLocales().map(\.identifier)
    /// Whether a conversation can listen now without downloading anything.
    var canListenNow: Bool {
        (Dictation.shared.enabled && model != nil) || Self.systemRecognizer != nil || model != nil
    }
    /// macOS's recognizer while the conversation uses it (nil with a downloaded model). Set on the main thread, read
    /// on the audio thread too, so it lives under a lock; it stays through a dictation, listening again after it.
    private let systemBox = OSAllocatedUnfairLock<SystemSpeech?>(uncheckedState: nil)
    private var system: SystemSpeech? { systemBox.withLockUnchecked { $0 } }

    /// macOS's recognizer takes over: the previous one's phrase being said is dropped; it listens at once unless
    /// the dictation has the recognizer now (dictationStopped() starts it then).
    private func useSystem(_ recognizer: SFSpeechRecognizer?) {
        let listener = recognizer.map { SystemSpeech($0) }
        listener?.onPartial = { [weak self] text in self?.partialHeard(text) }
        listener?.onPhrase = { [weak self] text, start, end in self?.phrase(text, start: start, end: end) }
        let old = systemBox.withLockUnchecked { box in defer { box = listener }; return box }
        old?.cancel()
        if let listener, !Dictation.shared.recording { listener.begin() }
    }

    private func deniedSpeech() {
        Log.warn("conversation", "speech recognition refused: a downloaded model instead")
        start()
    }

    private func denied() {
        problem = "Allow Clodex to use the microphone: System Settings → Privacy & Security → Microphone."
        show(problem!)
        Log.warn("conversation", "no microphone access")
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    /// A notice in the bubble for a while (or until replaced).
    func show(_ text: String, seconds: Double = 8) {
        notice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in if self?.notice == text { self?.notice = nil } }
    }

    /// No speech model yet: the system language's default one downloads, its progress in the bubble; listening
    /// starts when it is there.
    private func downloadModel() {
        let id = Defaults.speechModel
        guard let entry = SpeechStore.catalog.first(where: { $0.id == id }), let json = Cli.catalogJson(id) else {
            show("Download a speech model in Settings → Speech first."); return
        }
        let key = ModelDownloads.key(entry)
        guard !ModelDownloads.shared.busy(key) else { return }
        notice = "Downloading the speech model \(entry.name) — once, then Clodex listens…"
        Log.info("conversation", "downloading the default speech model", ["model": id])
        downloadWatch = NotificationCenter.default.addObserver(forName: ModelDownloads.changed, object: nil, queue: .main) { [weak self] _ in
            if let p = ModelDownloads.shared.progress[key], !p.finished { self?.notice = "Speech model: " + p.text }
        }
        ModelDownloads.shared.install(entry, json: json) { [weak self] got in
            DispatchQueue.main.async {
                guard let self else { return }
                if let o = self.downloadWatch { NotificationCenter.default.removeObserver(o); self.downloadWatch = nil }
                if let got {
                    SpeechStore.choose(got.id)
                    self.notice = nil
                    Log.info("conversation", "speech model ready", ["model": got.id])
                    self.start()
                } else {
                    self.show("The speech model did not download: try again, or choose one in Settings → Speech.")
                    Brain.shared.problem("speech model", "the speech model \(id) did not download")
                }
            }
        }
    }

    /// quiet — no stop cue (a restart of the recognizer, not the conversation's end).
    func stop(_ reason: String, quiet: Bool = false) {
        guard active else { return }
        introducing = false
        afterIntro = nil
        endAsked = nil
        Speaker.shared.stopListening()
        active = false
        partial = ""
        useSystem(nil)
        Speaker.shared.stop()
        received = nil
        receivedIcon = nil
        if !quiet { Cues.shared.stopped(); Notices.shared.stopReading("dialog ended"); OwnAsks.keep("the dialog ended") }
        SpeechModels.shared.use("conversation", false)   // the model leaves memory UNLOAD_S after its last user stopped
        Log.info("conversation", "stop", ["reason": reason, "s": Int(Date().timeIntervalSince(startedAt))])
    }

    /// Send the draft (the Send button, or a stop word); with auto-correct on (Settings → Corrector) the corrector
    /// fixes it first, unless the owner corrected or edited it already.
    func send() {
        let text = StopWords.strip(pending).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            pending = ""
            if !images.isEmpty { dispatch("") }   // a picture alone is a request too
            return
        }
        // a short request («yes, tell me») is not worth the corrector's seconds (owner 28.11.2026)
        let short = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).count <= 3
        if Settings.shared.autoCorrect, beforeCorrection == nil, !short, let corrector {
            asked = text
            requestInDialog = false
            state = .thinking
            reply = ""
            corrector(text) { [weak self] fixed in
                DispatchQueue.main.async { self?.dispatch((fixed?.isEmpty == false ? fixed : nil) ?? text) }
            }
            return
        }
        dispatch(text)
    }

    private func dispatch(_ text: String) {
        pending = ""; partial = ""; beforeCorrection = nil; selection = nil
        endAsked = nil   // he speaks on: the end he asked for is over
        if !offered.isEmpty { dropChoices("a request sent") }
        lastRequest = text
        requestAt = Date()
        received = nil
        receivedIcon = nil
        asked = text
        let pictures = images.compactMap { Clipboard.png($0, maxSide: 1600) }
        images = []
        if !pictures.isEmpty { add(Message(who: .tool, text: "🖼 " + (pictures.count == 1 ? "a picture" : "\(pictures.count) pictures"))) }
        if !text.isEmpty { add(Message(who: .me, text: text)) }
        requestInDialog = true
        NotificationCenter.default.post(name: Self.sent, object: nil)
        Log.info("conversation", "request", ["chars": text.count, "pictures": pictures.count])
        if let onRequest {
            state = .thinking
            onRequest(text, pictures)
        } else {
            state = .listening
            add(Message(who: .clodex, text: "The brain is not connected yet: this request only went to the history."))
        }
    }

    /// Cancel a request while Clodex thinks (owner 27.11.2026): the turn stops and the request comes back into the
    /// draft, to be added to or fixed and sent again.
    func cancel() {
        guard state == .thinking else { return }
        onCancel?()
        if let i = history.lastIndex(where: { $0.who == .me && $0.text == lastRequest }) { history.remove(at: i) }
        pending = lastRequest + (pending.isEmpty ? "" : " " + pending)
        state = .listening
        Log.info("conversation", "request cancelled", ["chars": lastRequest.count])
    }

    /// The brain's cancel.
    var onCancel: (() -> Void)?

    /// The Correct button: the corrector's version, or — pressed again — the draft as it was (owner 27.11.2026).
    /// While it works, pressed again it cancels (owner 27.11.2026): the draft stays as it is.
    func correct() {
        if correcting {
            correction += 1
            correcting = false
            Log.info("conversation", "correction cancelled")
            return
        }
        if let before = beforeCorrection { corrected = nil; beforeCorrection = nil; pending = before; return }
        guard let corrector, !pending.isEmpty else { return }
        let asked = StopWords.strip(pending)
        correction += 1
        let mine = correction
        correcting = true
        corrector(asked) { [weak self] text in
            DispatchQueue.main.async {
                guard let self, self.correction == mine else { return }
                self.correcting = false
                guard let text, !text.isEmpty, StopWords.strip(self.pending) == asked else { return }
                let before = self.pending
                self.corrected = text
                self.pending = text
                self.beforeCorrection = before
            }
        }
    }

    /// A phrase said at once, before the model answers (a counter of the menu clicked): the answer that comes
    /// meanwhile waits for its end instead of cutting it off.
    private var introducing = false
    private var afterIntro: (() -> Void)?

    /// A request in the owner's words from a click (the menu's counters, owner 30.11.2026): sent as if said, what
    /// Clodex says cut short; the conversation is started first when it is off.
    func request(_ text: String) {
        let send = { [weak self] in
            guard let self else { return }
            self.hush("a menu request")
            self.dispatch(text)
        }
        if active { send() } else { start(quiet: true, listening: send) }
    }

    func intro(_ text: String) {
        introducing = true
        let say = { [weak self] in
            guard let self, self.active, self.introducing else { return }
            self.add(Message(who: .clodex, text: text))
            self.state = .speaking
            if !(Self.TALK_OVER && Speaker.shared.listening && Speaker.shared.echoCancelled) { self.work.async { self.muteUntil = .infinity } }
            Speaker.shared.speak(text) { [weak self] in
                guard let self, self.introducing else { return }
                self.work.async { self.muteUntil = Date().timeIntervalSince1970 + Self.TAIL_S }
                self.spokeAt = Date()
                self.introducing = false
                if self.state == .speaking { self.state = .listening }
                let next = self.afterIntro
                self.afterIntro = nil
                next?()
            }
        }
        // the microphone first when the click starts the conversation: the phrase in place of the listening cue
        if active { say() } else { start(quiet: true, listening: say) }
    }

    /// The brain's answer: said (subtitles in the bubble) and kept in the history; listening again after it.
    /// session — the agent session the answer is about (Brain: the told notice's or the turn's source): its line in
    /// the dialog gets the button that opens it.
    /// detail — a text block shown under it, not said (show_text); fenced parts of the text and the tail of a text too
    /// long to say become one too (TextBlock.split). reply and lastSaid hold only what is said.
    func answer(_ text: String, tool: String? = nil, session: String? = nil, detail: TextBlock? = nil) {
        let session = SessionLink.valid(session)
        let (said, block, boxed) = TextBlock.split(text, block: detail)
        if boxed { Log.warn("conversation", "long answer boxed", ["chars": text.count, "said": said.count]) }
        let line = Message(who: .clodex, text: said, session: session, detail: block?.text, title: block?.title)
        if let block { Log.info("conversation", "answer with a block", ["said": said.count, "block": block.text.count]) }
        // owner 29.11.2026: «when Clodex is not in the dialog it says nothing at all»: shown in the history, not spoken
        guard active else {
            if let tool { add(Message(who: .tool, text: tool)) }
            add(line)
            if state == .thinking { state = .listening }   // a typed request answered: the draft is back
            Log.info("conversation", "not said: the dialog is off", ["chars": said.count])
            return
        }
        if introducing { afterIntro = { [weak self] in self?.answer(text, tool: tool, session: session, detail: detail) }; return }
        if let tool { add(Message(who: .tool, text: tool)) }
        add(line)
        let text = said
        reply = text
        lastSaid = text
        let told = Notices.shared.takeTold()
        received = told?.text
        receivedIcon = told?.icon
        state = .speaking
        // without echo cancellation the microphone's speech is not taken while Clodex speaks: he must not hear himself
        if !(Self.TALK_OVER && Speaker.shared.listening && Speaker.shared.echoCancelled) { work.async { self.muteUntil = .infinity } }
        Speaker.shared.speak(text) { [weak self] in
            guard let self else { return }
            self.work.async { self.muteUntil = Date().timeIntervalSince1970 + Self.TAIL_S }
            self.spokeAt = Date()
            if self.reply == text { self.received = nil; self.receivedIcon = nil }
            if self.state == .speaking && self.reply == text { self.state = .listening }
            if self.reply == text { self.endIfAsked("the answer said") }
        }
    }

    /// Talking over Clodex by voice: off while the echo cancelling lets his voice through (owner 28.11.2026).
    static let TALK_OVER = false
    /// The microphone stays deaf this long after he stops: the room's echo of his last words.
    static let TAIL_S = 0.6

    /// A turn of the owner's ended with nothing to say: Clodex listens again instead of «thinking» for ever.
    func noAnswer() {
        guard state == .thinking else { endIfAsked("no answer"); return }
        state = .listening
        Log.info("conversation", "turn ended without an answer")
        endIfAsked("no answer")
    }

    /// A click on the button while he speaks: his speech stops, the conversation goes on (owner 28.11.2026); and an
    /// answer clicked while he speaks (owner 30.11.2026: «I have answered already, no need to say the rest»).
    func hush(_ why: String = "the button") {
        guard state == .speaking || Speaker.shared.speaking else { return }
        introducing = false
        afterIntro = nil
        Speaker.shared.stop()
        received = nil
        receivedIcon = nil
        if state == .speaking { state = .listening }
        Notices.shared.stopReading("hushed")
        Log.info("conversation", "hushed", ["by": why])
    }

    /// The menu's «New conversation»: the history and the brain's context go (the draft stays).
    func newConversation() {
        history = []
        UserDefaults.standard.set(Transcript.lastId(), forKey: Self.SINCE)
        onNewConversation?()
        Log.info("conversation", "new conversation")
    }

    /// The brain's new conversation.
    var onNewConversation: (() -> Void)?

    /// A tool's line in the history (a chip): what Clodex did.
    /// session — the agent session it names (a task sent there, a session read or shown): its button opens it.
    func note(_ text: String, session: String? = nil, detail: String? = nil) {
        add(Message(who: .tool, text: text, session: SessionLink.valid(session), detail: detail))
    }

    /// A check without the microphone (Cli --converse): the file's samples go the microphone's way.
    func simulate(_ samples: [Float], model: SpeechModel) {
        active = true
        state = .listening
        pending = ""; partial = ""; beforeCorrection = nil
        load(model)
        work.async { [self] in
            let tail = [Float](repeating: 0, count: Int(Dictation.TAIL_S * 16000))
            if let speech { speech.feed(samples + tail) } else { waiting += samples + tail }
        }
    }

    /// Takes the lines instead of the dialog's database (Cli --text-block-test: the owner's dialog
    /// gets no test lines).
    var sink: ((Message) -> Void)?

    private func add(_ m: Message) {
        if let sink { sink(m); return }
        Transcript.line(m.who == .me ? "user" : m.who == .clodex ? "assistant" : "tool", m.text, name: m.title ?? "",
                        session: m.session ?? "", detail: m.detail ?? "")
        DialogFeed.shared.refresh()
        history.append(m)
        if history.count > Self.HISTORY { history.removeFirst(history.count - Self.HISTORY) }
    }

    /// The dialog's line after which the conversation begins: «New conversation» sets it.
    static let SINCE = "conversation_since"

    /// The last messages outlive the app (owner 27.11.2026: outside a conversation the previous one shows): read back
    /// from the dialog's table, the lines since the last «New conversation» (owner 02.12.2026: no copy of them in a
    /// file of its own).
    private static func loadHistory() -> [Message] {
        let since = (UserDefaults.standard.object(forKey: SINCE) as? NSNumber)?.int64Value ?? 0
        let rows = Database.shared.query("SELECT kind, name, text, session, detail FROM dialog WHERE id > ? ORDER BY id DESC LIMIT ?",
                                         [since, Int64(HISTORY)])
        return rows.reversed().map { r in
            func text(_ k: String) -> String? { (r[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            let who: Message.Who = r["kind"] as? String == "user" ? .me : r["kind"] as? String == "assistant" ? .clodex : .tool
            return Message(who: who, text: r["text"] as? String ?? "", session: text("session"), detail: text("detail"), title: text("name"))
        }
    }

    // MARK: speech

    private func heard(_ buffer: AVAudioPCMBuffer) {
        if let data = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
            let power = sum / Float(buffer.frameLength)
            let db = power.isFinite ? 10 * log10(max(power, 1e-12)) : -120   // NaN from a broken buffer: Int(db) traps
            // about two seconds of buffers (a tap's buffer is ~0.1 s)
            levels.withLock { $0.append(db); if $0.count > 20 { $0.removeFirst($0.count - 20) } }
            // the room's floor: down at once, up slowly (about 1 dB a second at 10 buffers a second)
            floor.withLock { $0 = $0 <= -119 || db < $0 ? db : $0 + min(0.1, (db - $0) * 0.02) }
        }
        if let system {
            // macOS's recognizer takes the microphone's own buffers; nothing while Clodex speaks or its cue plays
            let now = Date().timeIntervalSince1970
            work.async { [self] in if now >= muteUntil { system.append(buffer) } }
            return
        }
        if converter == nil || converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: target) }
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity:
            AVAudioFrameCount(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 16) else { return }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        var samples = Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
        work.async { [self] in
            if Date().timeIntervalSince1970 < muteUntil { samples = [Float](repeating: 0, count: samples.count) }
            if let speech { speech.feed(samples) } else if waiting.count < 120 * 16000 { waiting += samples }
        }
    }

    /// The model into memory (SpeechModels: the dictation's own when it has it already; the samples heard meanwhile wait).
    private func load(_ model: SpeechModel) {
        SpeechModels.shared.use("conversation", true)
        work.async { [self] in
            guard speech == nil || speechId != model.id || !SpeechModels.shared.held("conversation", speechTicket) else { return }
            speech = nil
            let started = Date()
            do {
                let taken = try SpeechModels.shared.take(model, by: "conversation") { [weak self] ticket in
                    guard let self else { return }
                    self.work.sync { if self.speechTicket == ticket { self.speech = nil; self.speechId = ""; self.waiting = [] } }
                }
                let s: OnnxSpeech
                do { s = try OnnxSpeech(model, model: taken.model) } catch { SpeechModels.shared.release("conversation", reason: "failed"); throw error }
                s.onPhrase = { [weak self] phrase in self?.phrase(phrase.text, start: phrase.start, end: phrase.end) }
                s.partialEvery = 0.3
                s.onPartial = { [weak self] text in self?.partialHeard(text) }
                speech = s
                speechId = model.id
                speechTicket = taken.ticket
                s.feed(waiting)
                waiting = []
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                DispatchQueue.main.async {
                    Log.info("conversation", "model loaded", ["model": model.id, "ms": ms, "shared": taken.shared, "rss_mb": Memory.residentMB()])
                }
            } catch {
                waiting = []
                DispatchQueue.main.async {
                    self.problem = "\(model.name) did not load: \(error)"
                    Log.error("conversation", "model did not load", ["model": model.id, "error": "\(error)"])
                    self.stop("model failed")
                }
            }
        }
    }

    /// Clodex's dictation takes the microphone: what the conversation was hearing goes (owner 28.11.2026: its piece
    /// stayed in the bubble and came back as a phrase once the dictation stopped). Clodex stops speaking at once, in a
    /// conversation or not, as a click on the button stops him.
    func dictationStarted() {
        // owner 02.12.2026: «when I turn the dictation on, Clodex must fall silent» (he went on speaking under it)
        hush("dictation")
        guard active else { return }
        partial = ""
        work.async { [self] in speech?.drop(); waiting = [] }
        // macOS's recognizer takes one request at a time (owner 28.11.2026: the dictation heard nothing during a
        // conversation): the conversation's goes until the dictation ends
        system?.cancel()
    }

    /// The dictation ended: the conversation listens with macOS's recognizer again.
    func dictationStopped() {
        guard active, let system, !system.running else { return }
        system.begin()
    }

    private func partialHeard(_ text: String) {
        guard active, !Dictation.shared.recording else { return }
        partial = text
        heardAt = Date()
        // the user talks over Clodex (possible with the echo cancelled): he stops at once; two words, not a noise, and
        // not his own words coming back (28.11.2026: the canceller let two words of his answer's start through, and
        // it stopped him)
        if Self.TALK_OVER && Speaker.shared.speaking && Speaker.shared.echoCancelled && settled && overHim(text) && !echo(text) {
            Log.info("conversation", "talked over", ["chars": text.count, "db": recentPeak])
            Speaker.shared.stop()
            if state == .speaking { state = .listening }
        }
    }

    /// Puts a recognized piece into the draft: in place of the owner's selection (at the cursor when nothing is
    /// selected) while the bubble's text has the focus, else at the end; one space on each side, as macOS's dictation.
    private func insert(_ piece: String) {
        let piece = piece.trimmingCharacters(in: .whitespaces)
        guard !piece.isEmpty else { return }
        let text = pending as NSString
        guard let r = selection, r.location >= 0, NSMaxRange(r) <= text.length else {
            pending = pending.isEmpty ? piece : pending + " " + piece
            return
        }
        let c = r.location
        let before = text.substring(to: c), after = text.substring(from: NSMaxRange(r))
        let lead = before.isEmpty || before.hasSuffix(" ") ? "" : " "
        let trail = after.isEmpty || after.hasPrefix(" ") ? "" : " "
        let added = lead + piece + trail
        pending = before + added + after
        selection = NSRange(location: c + (added as NSString).length, length: 0)
    }

    /// A whole phrase (the main thread): added to what is pending; a stop word at its end sends it.
    /// Talking over him counts from 2 s into his speech: its first moments come back loudest while the echo canceller
    /// adapts (28.11.2026: a 2-character scrap 1 s after his first sound stopped him).
    private var settled: Bool { Date().timeIntervalSince(Speaker.shared.soundAt) > 2.0 }

    /// One word that stops him alone; anything else needs two words (28.11.2026 21:41: a garbled 5-character echo
    /// matched none of his words and stopped him).
    static let STOPPERS = Words.STOPPERS

    /// Over him: a stopping word anywhere, or three words and more (owner 28.11.2026: a garbled two-word echo, like none of his words, stopped
    /// him again; a «yes, pass it on» still does, by its «yes»).
    private func overHim(_ text: String) -> Bool {
        let words = Words.fold(text.lowercased())
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { !$0.isEmpty }
        return words.count >= 3 || words.contains { Self.STOPPERS.contains($0) }
    }

    /// The microphone's loudest level of the last two seconds, dBFS: logged with what was taken for talking over him
    /// and for his echo, to tell them apart by loudness later.
    private let levels = OSAllocatedUnfairLock(initialState: [Float]())
    private var recentPeak: Int {
        Int(levels.withLock { $0.max() } ?? -120)
    }

    /// Someone speaks into the microphone now (its last 0.6 s louder than SPEECH_DB) while Clodex is silent: words
    /// come from the recognizer a second later (owner 28.11.2026: a notice came 0.5 s after he began a question).
    static let SPEECH_DB: Float = -40
    var soundNow: Bool {
        guard active, !Speaker.shared.speaking else { return false }
        return (levels.withLock { $0.suffix(6).max() } ?? -120) > max(Self.SPEECH_DB, roomFloor + Self.OVER_FLOOR_DB)
    }
    /// A sound counts as speech this far above the room's own noise, and at least SPEECH_DB (29.11.2026: a room's
    /// steady sound over -40 dB held the notices a minute and more as «the owner speaks» with nobody speaking).
    static let OVER_FLOOR_DB: Float = 10
    private let floor = OSAllocatedUnfairLock(initialState: Float(-120))
    var roomFloor: Float { floor.withLock { $0 } }

    /// The owner is saying something: heard in the last seconds, a partial result, or a sound now.
    var ownerSpeaking: Bool { soundNow || !partial.isEmpty || Date().timeIntervalSince(heardAt) < 2 }

    /// When Clodex last spoke (an answer's words heard right after it ended are its echo too).
    /// Kept across restarts (28.11.2026: a restart forgot that a question waited for the owner, and a new one came).
    private(set) var spokeAt = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: Key.spokeAt)) {
        didSet { UserDefaults.standard.set(spokeAt.timeIntervalSince1970, forKey: Key.spokeAt) }
    }
    /// When the owner's last request was sent.
    private(set) var requestAt = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: Key.requestAt)) {
        didSet { UserDefaults.standard.set(requestAt.timeIntervalSince1970, forKey: Key.requestAt) }
    }
    /// When the owner's speech was last heard (a partial result or a phrase).
    private(set) var heardAt = Date.distantPast

    /// Words of what Clodex is saying (or just said) heard back: every heard word is one of his.
    private func echo(_ text: String) -> Bool {
        guard Speaker.shared.speaking || Date().timeIntervalSince(spokeAt) < 1.5 else { return false }
        func words(_ s: String) -> [String] {
            Words.fold(s.lowercased())
                .components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { !$0.isEmpty }
        }
        let said = Set(words(reply)), heard = words(text)
        // a word of his, a piece of one (the first letters of a long word), or one that sounds like one (a garbled word of his:
        // the echo comes back garbled, 28.11.2026); two thirds of the heard words are enough (28.11.2026: a partial
        // result with one garbled word of his answer stopped him; «yes, pass it on» over his «pass it on» is still the user)
        guard !heard.isEmpty else { return false }
        let his = heard.filter { w in said.contains(w) || said.contains { $0.hasPrefix(w) || w.hasPrefix($0) || Self.alike(w, $0) } }.count
        return his * 3 >= heard.count * 2
    }

    /// Two words alike: one stem with another ending (owner 28.11.2026: a word of his came back with another ending), the
    /// same last three letters and a similar length, or at most a third of the letters different.
    static func alike(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        guard x.count >= 3, y.count >= 3 else { return false }
        let stem = zip(x, y).prefix { $0 == $1 }.count
        if stem >= 4 && Double(stem) >= 0.6 * Double(min(x.count, y.count)) { return true }
        if x.suffix(3) == y.suffix(3) && abs(x.count - y.count) <= 3 { return true }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var prev = row[0]
            row[0] = i
            for j in 1...y.count {
                let keep = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (x[i - 1] == y[j - 1] ? 0 : 1))
                prev = keep
            }
        }
        return Double(row[y.count]) <= Double(max(x.count, y.count)) / 3
    }

    private func phrase(_ text: String, start: Double, end: Double) {
        guard active, !Dictation.shared.recording else { return }
        // while he speaks (or just spoke), what does not talk over him is his own echo too (28.11.2026)
        let duringHim = Speaker.shared.speaking || Date().timeIntervalSince(spokeAt) < 1.5
        // the metronome plays past the echo cancelling: while Clodex thinks with it a word or two is its ticks heard
        // (owner 28.11.2026: a word heard right after a request); a stopping word or a whole phrase is the owner's.
        // Not a deaf microphone: the owner must be able to stop a turn that hangs (28.11.2026)
        let ticks = state == .thinking && Settings.shared.metronome && !overHim(text)
        if echo(text) || (Speaker.shared.speaking && !settled && text.count <= 3) || (duringHim && !overHim(text)) || ticks {
            partial = ""
            Log.info("conversation", "echo dropped", ["chars": text.count, "db": recentPeak])
            Transcript.phrase(text, kind: "echo", start: start, end: end)
            return
        }
        // a whole phrase said over Clodex stops him too (28.11.2026: a short «yes, pass it on» said again and again ended before
        // a partial result came, so only the partials' check never fired); his own words were dropped just above
        if Self.TALK_OVER && Speaker.shared.speaking && Speaker.shared.echoCancelled && settled && overHim(text) {
            Log.info("conversation", "talked over", ["chars": text.count, "by": "phrase", "db": recentPeak])
            Speaker.shared.stop()
            if state == .speaking { state = .listening }
        }
        partial = ""
        beforeCorrection = nil
        heardAt = Date()
        // the stop word counts only as the phrase's last word, as a trigger word (owner 28.11.2026: one said in the
        // middle of a phrase started a turn); it is cut off the phrase before the phrase goes into the draft (owner
        // 03.12.2026: put at the cursor in the middle of a typed draft, it stayed there and was sent — send() cut only
        // the draft's end)
        let stop = StopWords.ends(text)
        Log.info("conversation", "phrase", ["chars": text.count, "stop_word": stop, "s": String(format: "%.1f", end - start), "db": recentPeak])
        Transcript.phrase(text, kind: stop ? "request" : "talk", start: start, end: end)
        insert(stop ? StopWords.strip(text) : text)
        if stop { send() }
    }
}
