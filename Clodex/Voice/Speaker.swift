import AVFoundation
import Foundation

/// Clodex's voice (owner 27.11.2026: Piper without GPL, as the assistant's): the shared Piper code (Shared/Speech/Speech —
/// PiperVoice with the own pronunciation packs and RUAccent's stress) synthesizes sentence by sentence, an
/// AVAudioPlayerNode plays them as they come. The voice, its pronunciation pack and RUAccent download by themselves
/// the first time Clodex is to speak (until then the answer is only shown). The microphone's speech is not taken while
/// Clodex speaks (Conversation mutes it), so he does not hear himself.
final class Speaker: ObservableObject {
    static let shared = Speaker()
    static let KEY = "voice"
    static let UNLOAD_S = 600.0

    @Published private(set) var status = ""
    @Published private(set) var speaking = false

    private let work = DispatchQueue(label: "clodex.voice", qos: .userInitiated)
    private var voice: PiperVoice?
    private var voiceId = ""
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var connected: AVAudioFormat?
    private var generation = 0
    private var pending = 0
    private var synthDone = true
    private var finish: (() -> Void)?
    private var unload: DispatchWorkItem?
    private var preparing = false

    private let system = SystemVoice()

    private init() { engine.attach(player) }

    var chosenId: String { Settings.shared.voice }
    var chosen: VoicePack? { VoiceStore.find(chosenId) ?? VoiceStore.catalog.first { $0.id == chosenId } }
    var installed: Bool { VoiceStore.find(chosenId) != nil }
    /// A Piper voice speaks only a language with a pronunciation pack (G2pPacks): a build without the packs' catalog
    /// (the public one, until the packs have a public home), or while they download, speaks with macOS's own voice
    /// (owner 27.11.2026: macOS's default voices until then).
    var canSpeak: Bool { G2pPacks.supported(chosen?.language ?? Defaults.language) }
    var ready: Bool {
        Settings.shared.customSynthesis && canSpeak && installed && PiperVoice.languageFilesMissing(chosen?.language ?? Defaults.language).isEmpty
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
           !G2pPacks.needed([pack.language]).contains(where: { ModelDownloads.shared.busy(G2pPacks.key($0)) }) {
            preparing = false
        }
        guard !preparing, let pack = chosen else { return }
        guard canSpeak else {
            if status.isEmpty { Log.info("voice", "no pronunciation pack in this build: macOS's voice speaks") }
            status = "No pronunciation pack for this language in this build: macOS's own voice speaks."
            return
        }
        let missing = PiperVoice.languageFilesMissing(pack.language)
        if installed && missing.isEmpty { return }
        preparing = true
        status = "Downloading the voice \(pack.name)…"
        Log.info("voice", "preparing", ["voice": pack.id, "installed": installed, "missing": missing.joined(separator: ", ")])
        let languageFiles = {
            PiperVoice.downloadLanguageFiles(pack.language) { [weak self] in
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
        if PiperVoice.languageFilesMissing(pack.language).isEmpty { checkReady() }
    }

    private func checkReady() {
        guard ready else {
            if let pack = chosen { status = "Downloading: " + PiperVoice.languageFilesMissing(pack.language).joined(separator: ", ") }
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
            stop()
            speaking = true
            finish = done
            system.say(text, language: chosen?.language ?? Defaults.language) { [weak self] in
                guard let self, self.speaking else { return }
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
        pending = 0
        synthDone = false
        finish = done
        speaking = true
        unload?.cancel()
        let started = Date()
        work.async { [self] in
            do {
                if voice == nil || voiceId != pack.id {
                    voice = try PiperVoice.load(dir: VoiceStore.dir(pack))
                    voiceId = pack.id
                    DispatchQueue.main.async { Log.info("voice", "loaded", ["voice": pack.id, "ms": Int(Date().timeIntervalSince(started) * 1000),
                                                                             "rss_mb": Memory.residentMB()]) }
                }
                guard let voice else { throw ModelDownloads.Failure("no voice") }
                var first = true
                voice.synthesize(text, alive: { [weak self] in self?.generation == g }) { buffer in
                    let late = first
                    first = false
                    DispatchQueue.main.async {
                        guard self.generation == g else { return }
                        if late { Log.info("voice", "first sound", ["ms": Int(Date().timeIntervalSince(started) * 1000)]) }
                        self.play(buffer, g)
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

    private func play(_ buffer: AVAudioPCMBuffer, _ g: Int) {
        if connected != buffer.format {
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            connected = buffer.format
        }
        if !engine.isRunning { do { try engine.start() } catch { Log.warn("voice", "audio did not start", ["error": "\(error)"]); return } }
        pending += 1
        player.scheduleBuffer(buffer) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.generation == g else { return }
                self.pending -= 1
                self.ended(g)
            }
        }
        if !player.isPlaying { player.play() }
    }

    private func ended(_ g: Int) {
        guard generation == g, synthDone, pending <= 0 else { return }
        speaking = false
        let done = finish
        finish = nil
        armUnload()
        done?()
    }

    /// Stops what is being said (a new answer, the conversation's end).
    func stop() {
        generation += 1
        player.stop()
        system.stop()
        pending = 0
        synthDone = true
        if speaking { speaking = false; let done = finish; finish = nil; done?() }
    }

    private func armUnload() {
        unload?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.speaking else { return }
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

    func say(_ text: String, language: String, done: @escaping () -> Void) {
        self.done = done
        let utterance = AVSpeechUtterance(string: text)
        let chosen = Settings.shared.systemVoice
        utterance.voice = (chosen.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: chosen)) ?? AVSpeechSynthesisVoice(language: language)
        synth.speak(utterance)
        Log.info("voice", "macOS voice", ["chars": text.count, "voice": utterance.voice?.identifier ?? "default"])
    }

    func stop() {
        done = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { let d = self.done; self.done = nil; d?() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.done = nil }
    }
}
