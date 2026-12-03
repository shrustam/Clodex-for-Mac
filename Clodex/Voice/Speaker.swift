import AVFoundation
import Foundation
import NaturalLanguage

/// Clodex's voice (owner 27.11.2026: Piper without GPL): the shared Piper code (Shared/Speech/Speech —
/// PiperVoice with the own pronunciation packs and RUAccent's stress) synthesizes sentence by sentence, an
/// AVAudioPlayerNode plays them as they come. The voice, its pronunciation pack and RUAccent download by themselves
/// the first time Clodex is to speak (until then the answer is only shown). The microphone runs on an engine of its own
/// (startListening): a change of the microphone (headphones in or out) stops only that one, and macOS moves the voice to
/// the new output by itself (owner 03.12.2026: «the switch by macOS, not by Clodex's crutches»; with one engine the
/// microphone's change stopped the voice, and its sentence was said again). Conversation mutes the microphone while
/// Clodex speaks.
final class Speaker: ObservableObject {
    static let shared = Speaker()
    static let KEY = "voice"
    static let UNLOAD_S = 600.0

    @Published private(set) var status = ""
    @Published private(set) var speaking = false {
        didSet { if speaking != oldValue { Cues.shared.voice(speaking) } }   // no metronome over the voice
    }
    /// When the current speech's first sound played: its first moments come back loudest before the canceller adapts.
    private(set) var soundAt = Date.distantPast
    /// The piece being said now — the bubble's subtitle (owner 28.11.2026: a short fragment, not the whole answer).
    @Published private(set) var subtitle = ""
    private var pieces: [String] = []
    private var playing: [Int] = []   // the piece of each scheduled buffer, in order
    private var donePiece = -1          // the last piece whose sound has played

    /// The text in subtitle pieces said one after another: its sentences.
    /// What the voice says of a piece (owner 28.11.2026: macOS's voice said «backslash» for every «): quotes,
    /// markdown and other signs left out, an apostrophe inside a word and the dashes kept; the bubble still shows them.
    static func speakable(_ text: String) -> String {
        var s = text
        // a link is said by its site (01.12.2026: the built-in web search cites pages as markdown links)
        s = s.replacingOccurrences(of: #"\[([^\]]*)\]\(https?://[^)\s]*\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"https?://(?:www\.)?([^/\s)?#]+)[^\s)]*"#, with: "$1", options: .regularExpression)
        // an apostrophe between letters stays (don't, O'Neill); any other quote goes
        s = s.replacingOccurrences(of: #"(?<!\p{L})['’‘]|['’‘](?!\p{L})"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[«»"“”„‟‹›`*_#~|\\^{}\[\]<>]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "/", with: " ")
        // Settings → AI is said «Settings, AI»; key signs are not said
        s = s.replacingOccurrences(of: #"\s*[→⇒›]\s*"#, with: ", ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[←↑↓⇧↩⌘⌥⌃•●▪︎✓✔︎]"#, with: "", options: .regularExpression)
        // the Russian abbreviation for AI is said as letters (owner 29.11.2026: macOS's voice read it as the Roman numeral two)
        for (written, said) in Words.SAID_AS_LETTERS {
            s = s.replacingOccurrences(of: "(?<!\\p{L})\(written)(?!\\p{L})", with: said, options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func fragments(_ text: String) -> [String] {
        let ns = text as NSString
        var sentences: [String] = []
        var start = 0
        let re = try! NSRegularExpression(pattern: "[.!?…]+[»\")]*\\s+")
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            sentences.append(ns.substring(with: NSRange(location: start, length: NSMaxRange(m.range) - start)))
            start = NSMaxRange(m.range)
        }
        if start < ns.length { sentences.append(ns.substring(from: start)) }
        // whole sentences only (owner 28.11.2026: cutting at commas spoils the intonation)
        let out = sentences.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return out.isEmpty ? [text] : out
    }

    private let work = DispatchQueue(label: "clodex.voice", qos: .userInitiated)
    private var voice: PiperVoice?
    private var voiceId = ""
    /// The voice's engine: the player to the output, never the microphone.
    private let engine = AVAudioEngine()
    /// The microphone's engine: the listeners' tap on its input, no output.
    private var mic = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var connected: AVAudioFormat?
    private var generation = 0
    private var pending = 0
    /// Pieces waiting for the engine that did not start; tried once more on a reset engine (see play).
    private var held: [(buffer: AVAudioPCMBuffer, g: Int, piece: Int?)] = []
    private var synthDone = true
    private var finish: (() -> Void)?
    private var unload: DispatchWorkItem?
    private var preparing = false

    private let system = SystemVoice()

    private init() {
        engine.attach(player)
        watchOutput()
    }

    // MARK: the conversation's microphone with macOS's echo cancellation (owner 27.11.2026)

    /// The microphone runs (its own engine): the conversation or the dictation listens.
    private(set) var listening = false

    /// Who listens: the conversation, the dictation (owner 28.11.2026: the dictation had its own engine, and with Voice
    /// Processing kept on here its microphone came in 3 channels and it heard nothing) — one engine, a tap each.
    private var taps: [String: (AVAudioPCMBuffer) -> Void] = [:]
    private let tapsLock = NSLock()
    private var mono: AVAudioFormat?
    private var micWatch: NSObjectProtocol?
    private var outputWatch: NSObjectProtocol?

    /// macOS stops an engine when the format of its device changes. The microphone's engine starts again on the microphone
    /// in use now; what is being said goes on by itself (macOS moves the voice's engine to the new output).
    private func watchMic() {
        guard micWatch == nil else { return }
        micWatch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: mic,
                                                          queue: .main) { [weak self] _ in
            guard let self, self.listening else { return }
            Log.warn("voice", "audio setup changed: the microphone starts again", ["running": self.mic.isRunning])
            self.listening = false
            self.mic.inputNode.removeTap(onBus: 0)
            do { try self.startEngine() } catch { Log.warn("voice", "microphone did not start again", ["error": "\(error)"]) }
        }
    }

    /// The voice's output changed its format (a device of another rate): macOS stopped the voice's engine and its
    /// scheduled sound is gone, so the rest of the answer is said on the output in use now — only then (a change of
    /// the same format macOS makes by itself, the voice going on).
    private func watchOutput() {
        outputWatch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                             queue: .main) { [weak self] _ in
            guard let self else { return }
            self.connected = nil
            guard !self.engine.isRunning, let rest = self.unsaid(engineOnly: !self.listening) else {
                Log.info("voice", "audio output changed", ["running": self.engine.isRunning])
                return
            }
            self.stop()
            Log.info("voice", "audio output changed its format while speaking: the rest is said again", ["chars": rest.text.count])
            self.speak(rest.text) { rest.done?() }
        }
    }

    /// What is left of the answer being said, from the piece being said, with its done(); nil when nothing is said.
    /// engineOnly: only what the engine plays (macOS's own voice speaks by itself and goes on after a device change,
    /// but the microphone's start again stops it).
    private func unsaid(engineOnly: Bool) -> (text: String, done: (() -> Void)?)? {
        guard speaking, !engineOnly || pending > 0 || !synthDone else { return nil }
        let from = playing.first { $0 >= 0 } ?? donePiece + 1
        guard pieces.indices.contains(from) else { return nil }
        let done = finish
        finish = nil
        return (pieces[from...].joined(separator: " "), done)
    }

    /// The microphone hears steadily: the first start after launch turns Voice Processing on, and macOS then changes the
    /// audio setup and the engine starts again within a second (owner 28.11.2026: the «listening» cue sounded before
    /// it, and the first words were lost). Later starts are steady at once.
    private var settled = false
    private var settleWaiters: [() -> Void] = []
    func whenSettled(_ done: @escaping () -> Void) {
        if settled { done(); return }
        settleWaiters.append(done)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.settle() }   // no change came
    }
    private func settle() {
        guard !settled else { return }
        settled = true
        let waiters = settleWaiters
        settleWaiters = []
        waiters.forEach { $0() }
    }

    /// macOS's echo cancellation (Voice Processing) is off (owner 29.11.2026, «noise cancelling is likely not needed any
    /// more»; it took about 22% of a core for the whole conversation): the microphone is deaf while Clodex speaks
    /// (Conversation.TALK_OVER off). It hears only what its own engine plays, and since 03.12.2026 the voice has an engine
    /// of its own, so it would need them joined again.
    private(set) var echoCancelled = false

    /// Starts listening for one listener (id) on the microphone's engine; its tap gets mono buffers. What is being said
    /// stops (a conversation or a dictation starts).
    @discardableResult
    func startListening(_ id: String = "conversation", _ tap: @escaping (AVAudioPCMBuffer) -> Void) throws -> AVAudioFormat {
        tapsLock.withLock { taps[id] = tap }
        if listening, let mono { return mono }
        stop()
        do { return try startEngine() } catch { tapsLock.withLock { taps[id] = nil }; throw error }
    }

    /// The microphone's engine started on the microphone in use now; what is being said goes on.
    @discardableResult
    private func startEngine() throws -> AVAudioFormat {
        watchMic()
        unload?.cancel()
        mic.stop()
        var input = mic.inputNode
        if input.isVoiceProcessingEnabled { try? input.setVoiceProcessingEnabled(false) }
        var format = input.outputFormat(forBus: 0)
        // the microphone changed while the engine was off (03.12.2026: a 24 kHz one, then 48 kHz after the screen was
        // unlocked): the engine's input kept the old rate, and a tap in it made macOS end Clodex with an exception
        // Swift cannot catch. A new engine reads the microphone as it is now.
        if input.inputFormat(forBus: 0).sampleRate != format.sampleRate {
            let now = input.inputFormat(forBus: 0).sampleRate
            freshMic("the microphone changed while the audio was off: a new microphone engine",
                     ["was": Int(format.sampleRate), "now": Int(now)])
            input = mic.inputNode
            format = input.outputFormat(forBus: 0)
            guard input.inputFormat(forBus: 0).sampleRate == format.sampleRate else {
                throw ModelDownloads.Failure("the microphone's format did not settle")
            }
        }
        guard format.sampleRate > 0, format.channelCount > 0 else { throw ModelDownloads.Failure("no microphone input") }
        // a microphone of several channels: the recognizers get the first alone
        guard var mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else {
            throw ModelDownloads.Failure("no mono format")
        }
        // the tap's format may still not match the device (another change than the rate, or between the check and here):
        // macOS throws an Objective-C exception, caught here (ClodexTry) instead of ending Clodex, and tried once more on
        // a new engine (owner's daily check 03.12.2026: the crash of 01:19)
        if let e = tap(input, format, mono) {
            freshMic("the microphone's format did not match the tap: a new microphone engine",
                     ["format": "\(format)", "error": e.reason ?? e.name.rawValue])
            input = mic.inputNode
            format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0,
                  let again = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else {
                throw ModelDownloads.Failure("no microphone input")
            }
            mono = again
            if let e = tap(input, format, mono) { throw ModelDownloads.Failure("the microphone did not take a tap: " + (e.reason ?? e.name.rawValue)) }
        }
        mic.prepare()
        do { try mic.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        listening = true
        self.mono = mono
        settle()   // no Voice Processing coming on: no audio setup change follows
        Log.info("voice", "listening", ["rate": Int(format.sampleRate), "channels": format.channelCount])
        return mono
    }

    /// The microphone's tap: its buffers in mono to the listeners; an Objective-C exception from macOS returned, not raised.
    private func tap(_ input: AVAudioInputNode, _ format: AVAudioFormat, _ mono: AVAudioFormat) -> NSException? {
        ClodexTry {
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
                guard let self else { return }
                var out = buffer
                if buffer.format.channelCount > 1 {
                    guard let one = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
                          let from = buffer.floatChannelData, let to = one.floatChannelData else { return }
                    one.frameLength = buffer.frameLength
                    to[0].update(from: from[0], count: Int(buffer.frameLength))
                    out = one
                }
                // while the dictation listens, it alone hears: the conversation must not take what is dictated (owner 28.11.2026)
                let targets = self.tapsLock.withLock { self.taps["dictation"].map { [$0] } ?? Array(self.taps.values) }
                for tap in targets { tap(out) }
            }
        }
    }

    /// A new microphone engine in place of a stale one, its audio setup watched.
    private func freshMic(_ why: String, _ fields: [String: Any]) {
        if let micWatch { NotificationCenter.default.removeObserver(micWatch) }
        micWatch = nil
        mic.stop()
        mic = AVAudioEngine()
        Log.warn("voice", why, fields)
        watchMic()
    }

    /// One listener done; the microphone stops with the last.
    func stopListening(_ id: String = "conversation") {
        let left = tapsLock.withLock { taps[id] = nil; return taps.count }
        guard listening, left == 0 else { return }
        mic.inputNode.removeTap(onBus: 0)
        mic.stop()
        listening = false
        armUnload()
    }

    var chosenId: String { Self.chosenId }
    var chosen: VoicePack? { Self.chosen }
    var installed: Bool { Self.installed }
    /// Static, as gender (below), read without making the speaker and its audio engine.
    static var chosenId: String { Settings.shared.voice }
    static var chosen: VoicePack? { VoiceStore.find(chosenId) ?? VoiceStore.catalog.first { $0.id == chosenId } }
    static var installed: Bool { VoiceStore.find(chosenId) != nil }
    /// A Piper voice speaks only a language with a pronunciation pack (G2pPacks: Russian and English); another
    /// language, or the time the pack downloads, speaks with macOS's own voice
    /// (owner 27.11.2026: macOS's default voices until then).
    var canSpeak: Bool { Self.canSpeak }
    static var canSpeak: Bool { G2pPacks.supported(chosen?.language ?? Defaults.language) }
    /// Some Piper voice can speak in this build at all (a pronunciation pack for its language): else Use Custom
    /// Synthesis cannot be turned on (owner 28.11.2026: «it is on and does not work — don't let it be turned on»).
    static var synthesisPossible: Bool { (VoiceStore.all() + VoiceStore.catalog).contains { G2pPacks.supported($0.language) } }
    /// The gender of the voice that speaks now (owner 29.11.2026: Clodex speaks of itself in its voice's grammatical
    /// gender): a voice of Clodex's own by its model.json or the catalog, macOS's by the system; nil when not known
    /// (a Personal Voice, Sam, ARU). A voice of many speakers speaks with its default one, whose gender the catalog gives.
    var gender: String? { Self.gender }
    /// Static: the instructions read it in a command-line run too (03.12.2026: `--context-test` in the watching's Codex
    /// sandbox made Speaker.shared, whose audio engine aborted there).
    static var gender: String? {
        if ready, let pack = chosen {
            let known = pack.gender.isEmpty ? VoiceStore.catalog.first { $0.id == pack.id }?.gender ?? "" : pack.gender
            return known.isEmpty ? nil : known
        }
        // macOS's voice of the owner's language: it reads the replies (SystemVoice.voice; owner 02.12.2026: Yuri read
        // Russian while the rules said feminine, by the English system's Samantha)
        let voice = SystemVoice.voice(speaking: Self.ownerLanguage, chosen?.language ?? Defaults.language)
        switch voice?.gender {
        case .male: return "male"
        case .female: return "female"
        default: return nil
        }
    }
    /// The language the owner speaks, which the replies are in: the recognition language when one is set, else the
    /// language of his own latest words to Clodex, else the keyboard layout's, else the system's.
    /// 03.12.2026: the menu counter's request went in English to a Russian-speaking owner and was answered in English:
    /// the recognition language was «system», and the layout was English at the click (it follows whatever he typed
    /// elsewhere), so the layout no longer comes before what he said.
    static var ownerLanguage: String {
        let set = Dictation.savedRecognitionLanguage
        if set.count == 2 { return set }
        return spokenLanguage(Database.shared.query("SELECT text FROM dialog WHERE kind = 'user' ORDER BY id DESC LIMIT 10")
            .compactMap { $0["text"] as? String }) ?? Layouts.language ?? Defaults.language
    }

    /// The language of the latest of these requests (newest first) long enough to tell; the menu's own requests do not
    /// count: they are written in the language chosen here, and would keep a wrong one.
    static func spokenLanguage(_ requests: [String]) -> String? {
        let own = Set(Greeting.COUNTER.values)
        for text in requests where !own.contains(text) && text.filter(\.isLetter).count >= 12 {
            if let found = SystemVoice.detect(text) { return found }
        }
        return nil
    }
    var ready: Bool { Self.ready }
    static var ready: Bool {
        Settings.shared.customSynthesis && canSpeak && installed && PiperVoice.languageFilesMissing(chosen?.spoken ?? [Defaults.language]).isEmpty
    }

    /// Another voice chosen: the loaded one goes, the new one downloads when it is needed.
    func voiceChanged() {
        stop()
        work.async { self.voice = nil; self.voiceId = "" }
        preparing = false
        status = ""
        objectWillChange.send()
    }

    /// What is missing comes by itself: the voice and its language's files.
    func prepare() {
        guard Settings.shared.customSynthesis else { return }
        // a download that failed (a timeout, 27.11.2026) leaves nothing running: prepare again
        if preparing, let pack = chosen, ![ModelDownloads.key(pack), RuStress.KEY].contains(where: ModelDownloads.shared.busy),
           !G2pPacks.needed(pack.spoken).contains(where: { ModelDownloads.shared.busy(G2pPacks.key($0)) }) {
            preparing = false
        }
        guard !preparing, let pack = chosen else { return }
        guard canSpeak else {
            if status.isEmpty { Log.info("voice", "no pronunciation pack in this build: macOS's voice speaks") }
            status = "No pronunciation pack for this language in this build: macOS's own voice speaks."
            return
        }
        let missing = PiperVoice.languageFilesMissing(pack.spoken)
        if installed && missing.isEmpty { return }
        preparing = true
        status = "Downloading the voice \(pack.name)…"
        Log.info("voice", "preparing", ["voice": pack.id, "installed": installed, "missing": missing.joined(separator: ", ")])
        let languageFiles = {
            PiperVoice.downloadLanguageFiles(pack.spoken) { [weak self] in
                DispatchQueue.main.async { self?.checkReady() }
            }
        }
        if installed { languageFiles() } else {
            ModelDownloads.shared.install(pack) { [weak self] got in
                DispatchQueue.main.async {
                    Log.info("voice", got != nil ? "voice downloaded" : "voice download failed", ["voice": pack.id])
                    if got == nil {
                        self?.preparing = false; self?.status = "The voice did not download."
                        Brain.shared.problem("voice", "the voice \(pack.id) did not download")
                    }
                    else { languageFiles(); self?.checkReady() }
                }
            }
        }
        if PiperVoice.languageFilesMissing(pack.spoken).isEmpty { checkReady() }
    }

    private func checkReady() {
        guard ready else {
            if let pack = chosen { status = "Downloading: " + PiperVoice.languageFilesMissing(pack.spoken).joined(separator: ", ") }
            return
        }
        preparing = false
        status = ""
        Log.info("voice", "ready", ["voice": chosenId])
    }

    /// Says the text; done() when the last sound has played. Piper when it is ready, macOS's voice until then.
    func speak(_ text: String, done: @escaping () -> Void) {
        guard ready, let pack = chosen.flatMap({ VoiceStore.find($0.id) }) else {
            prepare()
            if listening && echoCancelled {
                // macOS's voice rendered into buffers and played by this engine, so the echo cancellation hears it
                stop()
                generation += 1
                let g = generation
                pending = 0; cut = 0
                synthDone = false
                finish = done
                speaking = true
                pieces = Self.fragments(Linked.spoken(text))
                renderPiece(0, g)
                return
            }
            stop()
            speaking = true
            finish = done
            pieces = Self.fragments(Linked.spoken(text))
            system.say(pieces, language: chosen?.language ?? Defaults.language, started: { [weak self] i in
                guard let self, self.speaking, self.pieces.indices.contains(i) else { return }
                self.subtitle = self.pieces[i]
                self.donePiece = i - 1
            }) { [weak self] in
                guard let self, self.speaking else { return }
                self.subtitle = ""
                self.speaking = false
                let done = self.finish
                self.finish = nil
                done?()
            }
            return
        }
        stop()
        generation += 1
        let g = generation
        pending = 0; cut = 0
        synthDone = false
        finish = done
        speaking = true
        pieces = Self.fragments(Linked.spoken(text))
        let parts = pieces
        unload?.cancel()
        let started = Date()
        let speed = Float(Settings.shared.speechRate)
        work.async { [self] in
            do {
                if voice == nil || voiceId != pack.id {
                    voice = try PiperVoice.load(dir: VoiceStore.dir(pack))
                    voiceId = pack.id
                    DispatchQueue.main.async { Log.info("voice", "loaded", ["voice": pack.id, "ms": Int(Date().timeIntervalSince(started) * 1000),
                                                                             "rss_mb": Memory.residentMB()]) }
                }
                guard let voice else { throw ModelDownloads.Failure("no voice") }
                voice.speed = speed
                var first = true
                // piece by piece, so the bubble shows the one being said
                for (i, part) in parts.enumerated() where generation == g {
                    _ = voice.synthesize(Self.speakable(part), first: i == 0, alive: { [weak self] in self?.generation == g }) { buffer in
                        let late = first
                        first = false
                        DispatchQueue.main.async {
                            guard self.generation == g else { return }
                            if late { Log.info("voice", "first sound", ["ms": Int(Date().timeIntervalSince(started) * 1000)]) }
                            self.play(buffer, g, piece: i)
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async { Log.warn("voice", "did not speak", ["error": "\(error)"]) }
            }
            DispatchQueue.main.async {
                guard self.generation == g else { return }
                self.synthDone = true
                self.ended(g)
            }
        }
    }

    /// macOS's voice into the engine piece by piece (the echo cancellation hears it; the bubble shows the piece).
    private func renderPiece(_ i: Int, _ g: Int) {
        guard generation == g else { return }
        guard pieces.indices.contains(i) else { synthDone = true; ended(g); return }
        system.render(pieces[i], language: chosen?.language ?? Defaults.language) { [weak self] buffer in
            DispatchQueue.main.async {
                guard let self, self.generation == g else { return }
                if let buffer { self.play(buffer, g, piece: i) } else { self.renderPiece(i + 1, g) }
            }
        }
    }

    private func play(_ buffer: AVAudioPCMBuffer, _ g: Int, piece: Int? = nil, again: Bool = false) {
        if !held.isEmpty && !again { held.append((buffer, g, piece)); return }
        if connected != buffer.format {
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            connected = buffer.format
        }
        if !engine.isRunning {
            do { try engine.start() } catch {
                // 29.11.2026: right after Voice Processing went off the output had no valid format for a moment
                // (-10875) and a whole answer went unheard; its pieces wait and are played once more on a reset engine
                guard !again else { Log.error("voice", "audio did not start again", ["error": "\(error)"]); return }
                Log.warn("voice", "audio did not start: tried again shortly", ["error": "\(error)"])
                held = [(buffer, g, piece)]
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.playHeld() }
                return
            }
        }
        pending += 1
        playing.append(piece ?? -1)
        if playing.count == 1, let piece, pieces.indices.contains(piece) { subtitle = pieces[piece] }
        player.scheduleBuffer(buffer) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.generation == g else { return }
                // macOS stopped the engine (headphones in or out): the buffer was cut, not played. It stays the piece
                // being said, so the audio setup change says the rest again (owner 03.12.2026: headphones put on
                // mid-answer, the answer stopped — every cut buffer counted as played, nothing was left to say again)
                if !self.engine.isRunning, self.speaking {
                    self.cut += 1
                    if self.cut == 1 { self.cutFallback(g) }
                    return
                }
                self.pending -= 1
                if !self.playing.isEmpty { self.donePiece = max(self.donePiece, self.playing.removeFirst()) }
                if let next = self.playing.first, self.pieces.indices.contains(next) { self.subtitle = self.pieces[next] }
                self.ended(g)
            }
        }
        if !player.isPlaying { player.play(); soundAt = Date() }
    }

    /// Buffers cut by a stopped engine, waiting for the audio setup change to say the rest again.
    private var cut = 0

    /// No audio setup change came after the cut (the engine stopped for another reason): the cut buffers count as ended,
    /// so Clodex does not stay «speaking».
    private func cutFallback(_ g: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.generation == g, self.cut > 0 else { return }
            Log.warn("voice", "the engine stopped mid-answer, no audio setup change came: the rest is not said", ["cut": self.cut])
            self.pending -= self.cut
            self.playing.removeFirst(min(self.cut, self.playing.count))
            self.cut = 0
            self.ended(g)
        }
    }

    private func playHeld() {
        let waiting = held.filter { $0.g == generation }
        held = []
        guard !waiting.isEmpty else { return }
        engine.stop()
        engine.reset()
        connected = nil
        for w in waiting { play(w.buffer, w.g, piece: w.piece, again: true) }
        ended(generation)
    }

    private func ended(_ g: Int) {
        guard generation == g, synthDone, pending <= 0, held.isEmpty else { return }
        speaking = false
        subtitle = ""
        let done = finish
        finish = nil
        armUnload()
        done?()
    }

    /// Stops what is being said (a new answer, the conversation's end).
    func stop() {
        generation += 1
        playing = []
        donePiece = -1
        held = []
        subtitle = ""
        player.stop()
        system.stop()
        pending = 0; cut = 0
        synthDone = true
        if speaking { speaking = false; let done = finish; finish = nil; done?() }
    }

    private func armUnload() {
        unload?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.speaking, !self.listening else { return }
            self.work.async { self.voice = nil; self.voiceId = "" }
            self.engine.stop()
            Log.info("voice", "unloaded", ["reason": "unused \(Int(Self.UNLOAD_S / 60)) min"])
        }
        unload = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.UNLOAD_S, execute: item)
    }
}

/// macOS's own voice (AVSpeechSynthesizer): the language's default voice, or the user's choice for it in System
/// Settings → Accessibility → Spoken Content.
final class SystemVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var done: (() -> Void)?

    override init() {
        super.init()
        synth.delegate = self
    }

    private var started: ((Int) -> Void)?
    private var said: [AVSpeechUtterance] = []

    /// Settings → Speech → Speed as AVSpeechUtterance's rate: the default rate times it, within macOS's limits.
    static var rate: Float {
        min(max(AVSpeechUtteranceDefaultSpeechRate * Float(Settings.shared.speechRate), AVSpeechUtteranceMinimumSpeechRate),
            AVSpeechUtteranceMaximumSpeechRate)
    }

    /// The voice for a piece of text in its own language (owner 02.12.2026: Russian text was read by the English
    /// voice of an English system with an accent): the user's choice when it speaks that language, else macOS's default
    /// voice of it; `language` (the chosen voice's or the system's) when the text's language is not clear.
    static func voice(for text: String, _ language: String) -> AVSpeechSynthesisVoice? {
        voice(speaking: detect(text) ?? language, language)
    }

    /// Each piece's voice (owner 03.12.2026: a Russian reply's third sentence was read by a Bulgarian voice: each
    /// sentence's language was told apart, and that sentence alone looked Bulgarian): the whole text's language, unless
    /// a piece is written in another script (an English sentence in a Russian reply keeps its own voice).
    static func voices(for pieces: [String], _ language: String) -> [AVSpeechSynthesisVoice?] {
        languages(of: pieces, language).map { voice(speaking: $0, language) }
    }
    static func languages(of pieces: [String], _ language: String) -> [String] {
        let whole = pieces.joined(separator: " ")
        let main = detect(whole) ?? language, mainScript = script(whole)
        return pieces.map { piece in
            let own = detect(piece) ?? main
            return own != main && script(piece) == mainScript ? main : own
        }
    }
    static func detect(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage.map { String($0.rawValue.prefix(2)) }
    }
    /// A text's main script, roughly: the Unicode block most of its letters are in (all of Latin counts as one).
    static func script(_ text: String) -> Int {
        var count: [Int: Int] = [:]
        for u in text.unicodeScalars where u.properties.isAlphabetic { count[u.value < 0x250 ? 0 : Int(u.value >> 8), default: 0] += 1 }
        return count.max { $0.value < $1.value }?.key ?? -1
    }
    /// `Clodex --voice-language-test`: one language for a reply's sentences of one script, a sentence in another script
    /// keeps its own.
    static func languageTest() -> [String] {
        var failed: [String] = []
        let mixed = languages(of: ["Everything is ready.", "Status: OK, Clodex ativo."], "en")
        if mixed != ["en", "en"] { failed.append("a sentence that alone looks Portuguese in an English reply: \(mixed)") }
        if detect("Status: OK, Clodex ativo.") != "pt" { failed.append("the test's sentence is no longer told Portuguese alone") }
        let greek = languages(of: ["The word means thank you very much.", "Ευχαριστώ πολύ."], "en")
        if greek != ["en", "el"] { failed.append("a Greek sentence in an English reply: \(greek)") }
        // the owner's language from his own latest words: the menu's own request and a word too short are passed over
        let owner = Speaker.spokenLanguage([Greeting.COUNTER["en"]!, "Ja, gut.", "Kannst du mir bitte sagen, was die Sitzung gerade macht?"])
        if owner != "de" { failed.append("the owner's latest own words in German, after the menu's English request: \(owner ?? "none")") }
        if Speaker.spokenLanguage([Greeting.COUNTER["fr"]!]) != nil { failed.append("the menu's own request decided the language") }
        return failed
    }

    /// The voice for this language: the user's choice when it speaks it, else macOS's default voice of it, else
    /// `language`'s (the chosen voice's or the system's).
    static func voice(speaking own: String, _ language: String) -> AVSpeechSynthesisVoice? {
        let chosen = Settings.shared.systemVoice
        if !chosen.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: chosen), voice.language.hasPrefix(own) { return voice }
        return AVSpeechSynthesisVoice(language: own)
            ?? (chosen.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: chosen)) ?? AVSpeechSynthesisVoice(language: language)
    }

    /// The pieces one after another; started(i) as each begins, done() after the last.
    func say(_ pieces: [String], language: String, started: @escaping (Int) -> Void, done: @escaping () -> Void) {
        self.done = done
        self.started = started
        let voices = Self.voices(for: pieces, language)
        said = pieces.indices.map { let u = AVSpeechUtterance(string: Speaker.speakable(pieces[$0])); u.voice = voices[$0]; u.rate = Self.rate; return u }
        said.forEach(synth.speak)
        let named = Array(Set(said.map { $0.voice?.identifier ?? "default" })).sorted().joined(separator: ", ")
        Log.info("voice", "macOS voice", ["chars": pieces.reduce(0) { $0 + $1.count }, "pieces": pieces.count, "voice": named])
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        guard let i = said.firstIndex(where: { $0 === utterance }) else { return }
        DispatchQueue.main.async { self.started?(i) }
    }

    func stop() {
        done = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
    }

    /// The text as audio buffers (to be played by Speaker's engine); nil after the last one.
    func render(_ text: String, language: String, buffer: @escaping (AVAudioPCMBuffer?) -> Void) {
        done = nil
        let utterance = AVSpeechUtterance(string: Speaker.speakable(text))
        utterance.voice = Self.voice(for: text, language)
        utterance.rate = Self.rate
        var ended = false
        synth.write(utterance) { out in
            guard !ended else { return }
            if let pcm = out as? AVAudioPCMBuffer, pcm.frameLength > 0 { buffer(pcm) } else { ended = true; buffer(nil) }
        }
        Log.info("voice", "macOS voice into the engine", ["chars": text.count, "voice": utterance.voice?.identifier ?? "default"])
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard said.last === utterance else { return }   // the last piece ends the speech
        DispatchQueue.main.async { let d = self.done; self.done = nil; d?() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.done = nil }
    }
}
