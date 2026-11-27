import AppKit
import AVFoundation
import Foundation

/// A message of the conversation shown above the floating button (and later in the Chats window).
struct Message: Identifiable, Equatable, Codable {
    enum Who: String, Codable { case me, clodex, tool }
    var id = UUID()
    let who: Who
    let text: String
}

/// A voice conversation with Clodex (owner 27.11.2026): started and stopped by a right click on the floating button.
/// The microphone runs the whole time; the downloaded speech model (the one Speech chooses, as the dictation's) turns
/// it into text — a partial result about once a second, a phrase at each pause. Everything said since the last request
/// waits in `pending`; a stop word at the end of a phrase (StopWords) or the Send button sends it. The bubble shows the
/// end of it as subtitles. While the conversation is on, the dictation's key is not needed: it is not stopped, but one
/// microphone at a time is the user's business.
final class Conversation: ObservableObject {
    static let shared = Conversation()
    static let UNLOAD_S = 600.0
    static let HISTORY = 30

    enum State { case listening, thinking, speaking }

    @Published private(set) var active = false
    @Published private(set) var state = State.listening
    @Published private(set) var pending = ""        // said since the last request (whole phrases)
    @Published private(set) var partial = ""        // the phrase still being said
    @Published private(set) var corrected: String?  // the corrector's version of `pending`, shown instead of it
    @Published private(set) var reply = ""          // what Clodex says now (subtitles while speaking)
    @Published private(set) var history: [Message] = Conversation.loadHistory()
    @Published private(set) var problem: String?
    /// A line the bubble shows outside a conversation: the speech model downloading, a missing permission.
    @Published private(set) var notice: String?
    private var downloadWatch: NSObjectProtocol?
    @Published var metronome = true

    /// The brain (Clodex's model turn). Without one a request only shows in the history.
    var onRequest: ((String) -> Void)?
    /// The corrector. Without one the Correct button is off.
    var corrector: ((String, @escaping (String?) -> Void) -> Void)?

    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private let work = DispatchQueue(label: "clodex.conversation", qos: .userInitiated)
    private var speech: OnnxSpeech?
    private var speechId = ""
    private var waiting: [Float] = []
    private var muteUntil = 0.0
    private var unload: DispatchWorkItem?
    private var startedAt = Date()

    var model: SpeechModel? { let m = SpeechStore.chosen(); return m.builtIn ? nil : m }
    var canCorrect: Bool { corrector != nil && !pending.isEmpty }
    /// What the bubble shows: the corrected request, or what was said and is being said.
    var shown: (text: String, tail: String) { corrected.map { ($0, "") } ?? (pending, partial.isEmpty ? "" : (pending.isEmpty ? "" : " ") + partial) }

    func toggle() { active ? stop("right click") : start() }

    func start() {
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
        // then the speech model: the first time it downloads by itself, the bubble shows how far
        guard let model else { downloadModel(); return }
        notice = nil
        unload?.cancel()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { Log.warn("conversation", "no microphone input"); Cues.shared.taken(); return }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in self?.heard(buffer) }
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            Log.warn("conversation", "microphone did not start", ["error": "\(error)"])
            Cues.shared.taken()
            return
        }
        self.engine = engine
        active = true
        state = .listening
        problem = nil
        pending = ""; partial = ""; corrected = nil; reply = ""
        startedAt = Date()
        let quiet = Date().timeIntervalSince1970 + Cues.shared.listening() + 0.05
        work.async { self.muteUntil = quiet }
        load(model)
        Log.info("conversation", "start", ["model": model.id, "input": "\(Int(format.sampleRate)) Hz"])
    }

    private func denied() {
        problem = "Allow Clodex to use the microphone: System Settings → Privacy & Security → Microphone."
        show(problem!)
        Log.warn("conversation", "no microphone access")
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    /// A notice in the bubble for a while (or until replaced).
    private func show(_ text: String, seconds: Double = 8) {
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
                }
            }
        }
    }

    func stop(_ reason: String) {
        guard active else { return }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        active = false
        partial = ""
        Speaker.shared.stop()
        Cues.shared.taken()
        armUnload()
        Log.info("conversation", "stop", ["reason": reason, "s": Int(Date().timeIntervalSince(startedAt))])
    }

    /// Send what is pending (the Send button, or a stop word).
    func send() {
        let text = (corrected ?? StopWords.strip(pending)).trimmingCharacters(in: .whitespacesAndNewlines)
        pending = ""; partial = ""; corrected = nil
        guard !text.isEmpty else { return }
        add(Message(who: .me, text: text))
        Log.info("conversation", "request", ["chars": text.count])
        if let onRequest {
            state = .thinking
            onRequest(text)
        } else {
            add(Message(who: .clodex, text: "The brain is not connected yet: this request only went to the history."))
        }
    }

    /// The Correct button: the corrector's version, or — pressed again — what was heard (owner 27.11.2026).
    func correct() {
        if corrected != nil { corrected = nil; return }
        guard let corrector, !pending.isEmpty else { return }
        let asked = StopWords.strip(pending)
        corrector(asked) { [weak self] text in
            DispatchQueue.main.async {
                guard let self, let text, !text.isEmpty, StopWords.strip(self.pending) == asked else { return }
                self.corrected = text
            }
        }
    }

    /// The brain's answer: said (subtitles in the bubble) and kept in the history; listening again after it.
    func answer(_ text: String, tool: String? = nil) {
        if let tool { add(Message(who: .tool, text: tool)) }
        add(Message(who: .clodex, text: text))
        reply = text
        state = .speaking
        // the microphone's speech is not taken while Clodex speaks: he must not hear himself
        work.async { self.muteUntil = .infinity }
        Speaker.shared.speak(text) { [weak self] in
            guard let self else { return }
            self.work.async { self.muteUntil = Date().timeIntervalSince1970 + 0.3 }
            if self.state == .speaking && self.reply == text { self.state = .listening }
        }
    }

    func clearHistory() { history = [] }

    /// A tool's line in the history (a chip): what Clodex did.
    func note(_ text: String) { add(Message(who: .tool, text: text)) }

    /// A check without the microphone (Cli --converse): the file's samples go the microphone's way.
    func simulate(_ samples: [Float], model: SpeechModel) {
        active = true
        state = .listening
        pending = ""; partial = ""; corrected = nil
        load(model)
        work.async { [self] in
            let tail = [Float](repeating: 0, count: Int(Dictation.TAIL_S * 16000))
            if let speech { speech.feed(samples + tail) } else { waiting += samples + tail }
        }
    }

    private func add(_ m: Message) {
        history.append(m)
        if history.count > Self.HISTORY { history.removeFirst(history.count - Self.HISTORY) }
        save()
    }

    /// The last messages outlive the app (owner 27.11.2026: outside a conversation the previous one shows):
    /// Application Support/Clodex/history.json.
    private static var historyFile: URL { Paths.root.appendingPathComponent("history.json") }
    private func save() {
        let copy = history
        work.async { try? JSONEncoder().encode(copy).write(to: Self.historyFile, options: .atomic) }
    }
    private static func loadHistory() -> [Message] {
        guard let data = try? Data(contentsOf: historyFile) else { return [] }
        return (try? JSONDecoder().decode([Message].self, from: data)) ?? []
    }

    // MARK: speech

    private func heard(_ buffer: AVAudioPCMBuffer) {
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

    private func load(_ model: SpeechModel) {
        work.async { [self] in
            guard speech == nil || speechId != model.id else { return }
            speech = nil
            let started = Date()
            do {
                let s = try OnnxSpeech(model)
                s.onPhrase = { [weak self] phrase in self?.phrase(phrase.text) }
                s.onPartial = { [weak self] text in self?.partialHeard(text) }
                speech = s
                speechId = model.id
                s.feed(waiting)
                waiting = []
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                DispatchQueue.main.async { Log.info("conversation", "model loaded", ["model": model.id, "ms": ms, "rss_mb": Memory.residentMB()]) }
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

    private func armUnload() {
        unload?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.active else { return }
            self.work.async { self.speech = nil; self.speechId = ""; self.waiting = [] }
            Log.info("conversation", "model unloaded", ["reason": "unused \(Int(Self.UNLOAD_S / 60)) min"])
        }
        unload = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.UNLOAD_S, execute: item)
    }

    private func partialHeard(_ text: String) {
        guard active else { return }
        partial = text
    }

    /// A whole phrase (the main thread): added to what is pending; a stop word at its end sends it.
    private func phrase(_ text: String) {
        guard active else { return }
        partial = ""
        corrected = nil
        let all = pending.isEmpty ? text : pending + " " + text
        let cut = StopWords.split(text) != nil ? StopWords.split(all) : nil
        Log.info("conversation", "phrase", ["chars": text.count, "stop_word": cut != nil, "after_it_chars": cut?.rest.count ?? 0])
        guard let cut else { pending = all; return }
        pending = cut.send
        send()
        pending = cut.rest
    }
}
