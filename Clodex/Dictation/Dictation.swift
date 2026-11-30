import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import Combine
import Speech
import SwiftUI

/// Dictation by Clodex (owner 27.11.2026; 28.11.2026: with macOS's own recognizer too). Replace macOS dictation off:
/// Clodex catches nothing, keeps no model, the system's dictation works. On: the recognizer of Speech (macOS's, or a
/// downloaded model — GigaAM v3…, Use Custom Recognizer) dictates; with a model: the 🎤 key (F5, keyCode 176) is caught by an event tap on its own thread
/// and swallowed; a press starts the microphone at once (16 kHz mono) while the model loads, the iPhone's OnnxSpeech
/// cuts phrases at its pause (END_SILENCE_S, one for all the devices) and each phrase is pasted where the cursor is
/// (the clipboard and ⌘V, the clipboard given back), a space between phrases. Another press or QUIET_STOP_S without a
/// phrase stops; the model leaves memory SpeechModels.UNLOAD_S after its last user (this or a conversation) stopped.
/// Nothing runs in between: no timers, no polling.
final class Dictation: ObservableObject {
    /// The UserDefaults keys this keeps.
    enum Key {
        static let recognitionLanguage = "recognition_language"
        static let enabled = "dictation_enabled"
        static let replaceSystem = "dictation_replace_system"
        static let quietStopS = "dictation_quiet_stop_s"
        static let colorPointer = "dictation_color_pointer"
        static let resume = "resume_dictation"
    }

    static let shared = Dictation()
    static let KEY: Int64 = 176            // 🎤 (F5) of the Apple silicon keyboards
    static let QUIET_STOP_S = 30.0, TAIL_S = 0.7
    static let QUIET_STOP_CHOICES = [10, 30, 60, 300, 600, 0]   // 0: never (owner 28.11.2026: Infinite; 10 min in, 20 s and 2 min out)
    static let defaultRecognitionLanguage = "system"
    static var savedRecognitionLanguage: String {
        UserDefaults.standard.string(forKey: Key.recognitionLanguage) ?? defaultRecognitionLanguage
    }

    @Published var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Key.enabled); Log.info("dictation", enabled ? "on" : "off"); apply() }
    }
    /// Clodex's dictation replaces macOS's (owner 28.11.2026: an explicit setting, with either recognizer): Clodex takes
    /// 🎤 and macOS's dictation shortcut; off — they stay macOS's.
    @Published var replaceSystem: Bool {
        didSet { UserDefaults.standard.set(replaceSystem, forKey: Key.replaceSystem); Log.info("dictation", "replace macOS dictation", ["on": replaceSystem]); apply() }
    }
    /// Seconds of silence that end a dictation (owner 28.11.2026: a setting, QUIET_STOP_S by default).
    @Published var quietStopS: Int {
        didSet { UserDefaults.standard.set(quietStopS, forKey: Key.quietStopS); if recording { armQuietStop() } }
    }
    /// The pointer in Clodex's colors while dictating (owner 28.11.2026), on by default.
    @Published var colorPointer: Bool {
        didSet { UserDefaults.standard.set(colorPointer, forKey: Key.colorPointer); if recording { colorPointer ? PointerColors.dictating() : PointerColors.giveBack() } }
    }
    /// "system" follows the primary macOS language, "" follows the keyboard layout, and a language code fixes the language.
    @Published var recognitionLanguage: String {
        didSet {
            UserDefaults.standard.set(recognitionLanguage, forKey: Key.recognitionLanguage)
            Log.info("dictation", "recognition language", ["language": recognitionLanguage.isEmpty ? "layout" : recognitionLanguage])
            if recording { apply() } else { Conversation.shared.recheckRecognizer() }
        }
    }
    @Published private(set) var recording = false
    /// When the dictation last heard speech (a partial result): Busy holds a restart for a phrase being said.
    private(set) var heardAt = Date.distantPast
    @Published private(set) var loaded = false
    @Published private(set) var loading = false
    @Published private(set) var keyCaught = false
    @Published private(set) var problem: String?

    private let tap = KeyTap()
    private var converter: AVAudioConverter?   // the audio thread's
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    // the work queue's: the model, the samples heard while it loads, the start cue's time not to hear it
    private let work = DispatchQueue(label: "clodex.dictation", qos: .userInitiated)
    private var speech: OnnxSpeech?
    private var speechId = ""
    private var speechTicket = 0   // its hold in SpeechModels
    private var waiting: [Float] = []
    private var muteUntil = 0.0
    // the main thread's
    private var loadedId = ""   // the model in memory, as the main thread knows it
    private var phrases = 0
    private var startedAt = Date()
    private var quietStop: DispatchWorkItem?
    private let paste = Paste()
    private var system: SystemSpeech?   // macOS's recognizer while it dictates
    private var recordingEngine = ""    // the recognizer the dictation started with
    private var speakingWatch: AnyCancellable?

    private init() {
        enabled = UserDefaults.standard.bool(forKey: Key.enabled)
        replaceSystem = UserDefaults.standard.bool(forKey: Key.replaceSystem)
        let saved = UserDefaults.standard.object(forKey: Key.quietStopS) as? Int ?? Int(Self.QUIET_STOP_S)
        // a choice since taken out becomes the next longer one
        quietStopS = Self.QUIET_STOP_CHOICES.contains(saved) ? saved
            : Self.QUIET_STOP_CHOICES.first { $0 > saved } ?? 0
        colorPointer = UserDefaults.standard.object(forKey: Key.colorPointer) as? Bool ?? true
        recognitionLanguage = Self.savedRecognitionLanguage
        // Accessibility given or taken (System Settings posts it): the key's tap again, no polling
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.accessibility.api"), object: nil,
                                                            queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.apply() }
        }
        NotificationCenter.default.addObserver(forName: SpeechStore.changed, object: nil, queue: .main) { [weak self] _ in self?.apply() }
        // a dictation shortcut set in System Settings while Clodex holds macOS's (owner 29.11.2026: Fn twice became Control
        // twice, Clodex kept catching Fn and both dictations started): checked every second while System Settings is in
        // front and when another app comes forward, then taken anew
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                                          queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.watchSettings(app?.bundleIdentifier == "com.apple.systempreferences")
            self?.recheckShortcut()
        }
        // another layout: macOS's recognizer follows its language, so a dictation or conversation hearing with it restarts
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { [weak self] _ in
            Log.info("keyboard", "layout changed", ["language": Layouts.language ?? "?"])   // read anew on the main thread
            if self?.recording == true { self?.apply() } else { Conversation.shared.recheckRecognizer() }
        }
    }

    /// The chosen engine's model when it is a downloaded one.
    var model: SpeechModel? { let m = SpeechStore.chosen(); return m.builtIn ? nil : m }

    /// macOS's own on-device recognizer is the engine (owner 28.11.2026: «macOS | Model on this Mac»; enabled is the
    /// model side), for the dictation as for conversations.
    /// With the custom recognizer on and no model downloaded yet, macOS's recognizer too, as in conversations (owner
    /// 28.11.2026: «without a downloaded model the dictation can work on the default recognizer»; it stayed macOS's).
    var usesSystem: Bool { !enabled || (model == nil && Conversation.systemRecognizer != nil) }
    /// The chosen engine can recognize now: the downloaded model, or macOS's recognizer for the system's language.
    var engineReady: Bool { (enabled && model != nil) || Conversation.systemRecognizer != nil }
    private var engineName: String { usesSystem ? "macOS " + (Conversation.systemRecognizer?.locale.identifier ?? "") : model?.id ?? "" }

    /// The key is caught only while it replaces macOS's dictation with an engine that can recognize; else no tap, no
    /// model, no recording.
    func apply() {
        let on = replaceSystem && engineReady   // the keys only while it replaces macOS's dictation
        // macOS's own dictation shortcut (owner 28.11.2026: Control twice): Clodex's while it replaces macOS's
        if on { DictationShortcut.take() } else { DictationShortcut.giveBack() }
        tap.twice = on ? DictationShortcut.caught.map { CGEventFlags(rawValue: UInt64($0.rawValue)) } : nil
        if on {
            if !tap.running {
                if tap.start(key: Self.KEY, onPress: { [weak self] in DispatchQueue.main.async { self?.toggle() } }) {
                    Log.info("dictation", "key tap on", ["key": Self.KEY, "engine": engineName])
                } else if keyCaught || problem == nil {
                    Log.warn("dictation", "key tap not made: no Accessibility", ["trusted": AXIsProcessTrusted()])
                }
            }
            // owner 28.11.2026: a setting that changes the recognizer while dictating restarts it with the new one (a
            // model chosen, macOS | Custom, the layout's language for macOS's recognizer)
            if recording && engineName != recordingEngine {
                Log.info("dictation", "recognizer changed: restarted", ["from": recordingEngine, "to": engineName])
                stop("recognizer changed", quiet: true)
                DispatchQueue.main.async { self.start() }
            }
            if let model, !loadedId.isEmpty && loadedId != model.id && !recording { unloadModel("another model chosen") }
            if usesSystem && !recording { unloadModel("macOS recognizes") }
        } else {
            if tap.running { tap.stop(); Log.info("dictation", "key tap off") }
            if recording { stop("off") }
            unloadModel(replaceSystem ? "no engine" : "macOS dictation kept")
        }
        keyCaught = tap.running
        DispatchQueue.main.async { Conversation.shared.recheckRecognizer() }
        problem = on && !tap.running ? "Allow Clodex in Accessibility: until then 🎤 starts macOS dictation." : nil
    }

    private var settingsWatch: Timer?

    private func watchSettings(_ front: Bool) {
        settingsWatch?.invalidate()
        settingsWatch = front ? Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.recheckShortcut() } : nil
    }

    /// macOS's dictation shortcut on again while Clodex replaces macOS's dictation: taken anew with the new modifier.
    private func recheckShortcut() {
        guard tap.running, DictationShortcut.pending else { return }
        apply()
    }

    func toggle() { recording ? stop("key") : start() }

    /// After a restart (a build, an update) within 5 minutes: the dictation that was on goes on.
    func resumeAfterRestart() {
        let at = UserDefaults.standard.double(forKey: Key.resume)
        UserDefaults.standard.removeObject(forKey: Key.resume)
        guard at > 0, Date().timeIntervalSince1970 - at < 300, !recording, replaceSystem || enabled else { return }
        Log.info("dictation", "resumed after the restart")
        start()
    }

    /// The app quits: the microphone and the key's tap go, the setting stays; a dictation that was on comes back after
    /// a restart (owner 28.11.2026), the pointer colored again with it.
    func quit() {
        if recording {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Key.resume)
            stop("quit")
        }
        PointerColors.giveBack()
        if tap.running { tap.stop() }
    }

    private func start() {
        guard engineReady else { return }
        if usesSystem {
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: break
            case .notDetermined:
                NSApp.activate()
                SFSpeechRecognizer.requestAuthorization { status in DispatchQueue.main.async { if status == .authorized { self.start() } } }
                return
            default:
                problem = "Allow Clodex to use Speech Recognition: System Settings → Privacy & Security → Speech Recognition."
                Log.warn("dictation", "speech recognition refused")
                Cues.shared.taken()
                return
            }
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            Log.info("dictation", "asking for the microphone")
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { if ok { self.start() } } }
            return
        default:
            problem = "Allow Clodex to use the microphone: System Settings → Privacy & Security → Microphone."
            Log.warn("dictation", "no microphone access")
            Cues.shared.taken()
            return
        }
        // the conversation's engine (Speaker): one microphone with Voice Processing, its cleaned channel in mono
        // (28.11.2026: an engine of its own got the processed device's 3 channels and heard nothing)
        let format: AVAudioFormat
        do { format = try Speaker.shared.startListening("dictation") { [weak self] buffer in self?.heard(buffer) } } catch {
            Log.warn("dictation", "microphone did not start", ["error": "\(error)"])
            Cues.shared.taken()
            return
        }
        recording = true
        recordingEngine = engineName
        if colorPointer { PointerColors.dictating() }   // owner 28.11.2026: the pointer itself, no badge by it
        Conversation.shared.dictationStarted()
        phrases = 0
        startedAt = Date()
        let cue = Cues.shared.listening()
        // owner 30.11.2026: the dictation never hears Clodex's own speech — muted while he speaks and TAIL_S after, as
        // the conversation is (the echo cancelling lets his voice through)
        if speakingWatch == nil {
            speakingWatch = Speaker.shared.$speaking.dropFirst().removeDuplicates().sink { [weak self] on in self?.clodexSpeaks(on) }
        }
        let quiet = Speaker.shared.speaking ? Double.infinity : Date().timeIntervalSince1970 + cue + 0.05
        work.async { self.muteUntil = quiet }
        if usesSystem, let recognizer = Conversation.systemRecognizer {
            let listener = SystemSpeech(recognizer)
            listener.muteUntil = quiet
            listener.onPartial = { [weak self] text in if self?.recording == true { self?.heardAt = Date(); DictationSubtitle.show(text) } }
            listener.onPhrase = { [weak self] text, _, _ in DictationSubtitle.hide(); self?.pasted(text, audio: 0, end: Date().timeIntervalSince1970) }
            listener.begin()
            system = listener
        } else if let model {
            load(model)
        }
        armQuietStop()
        Log.info("dictation", "start", ["engine": engineName, "in memory": loaded || usesSystem, "input": "\(Int(format.sampleRate)) Hz \(format.channelCount) ch"])
    }

    /// Clodex starts or ends speaking: the microphone is not heard meanwhile and Conversation.TAIL_S after.
    private func clodexSpeaks(_ on: Bool) {
        let tail = Date().timeIntervalSince1970 + Conversation.TAIL_S
        func next(_ mute: Double) -> Double { on ? .infinity : mute == .infinity ? tail : max(mute, tail) }
        work.async { self.muteUntil = next(self.muteUntil) }
        if let system { system.muteUntil = next(system.muteUntil) }
        if recording { Log.info("dictation", on ? "muted: Clodex speaks" : "heard again after Clodex's speech") }
    }

    /// quiet: no cue (owner 28.11.2026: switching to the dialog sounds only the dialog's own)
    func stop(_ reason: String, quiet: Bool = false) {
        guard recording else { return }
        Speaker.shared.stopListening("dictation")
        DictationSubtitle.hide()
        PointerColors.giveBack()
        recording = false
        quietStop?.cancel()
        if let system {
            system.finish()   // the phrase still going on is pasted
            self.system = nil
        } else {
            // a phrase still going on ends by the pause: silence after it
            let tail = [Float](repeating: 0, count: Int(Self.TAIL_S * 16000))
            work.async { if let speech = self.speech { speech.feed(tail) } else { self.waiting += tail } }
        }
        if !quiet { Cues.shared.stopped() }
        Conversation.shared.dictationStopped()
        SpeechModels.shared.use("dictation", false)   // the model leaves memory UNLOAD_S after its last user stopped
        Log.info("dictation", "stop", ["reason": reason, "s": Int(Date().timeIntervalSince(startedAt)), "phrases": phrases])
    }

    /// The microphone's buffer (its audio thread) as 16 kHz mono into the model, or kept while it loads.
    private func heard(_ buffer: AVAudioPCMBuffer) {
        if let system { system.append(buffer); return }   // macOS's recognizer takes the microphone's own buffers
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
            if Date().timeIntervalSince1970 < muteUntil { samples = [Float](repeating: 0, count: samples.count) }   // the start cue
            if let speech { speech.feed(samples) } else if waiting.count < 120 * 16000 { waiting += samples }
        }
    }

    /// The model into memory (SpeechModels: once, the conversation's own when it has it already; the samples heard
    /// meanwhile wait).
    private func load(_ model: SpeechModel) {
        SpeechModels.shared.use("dictation", true)
        work.async { [self] in
            guard speech == nil || speechId != model.id || !SpeechModels.shared.held("dictation", speechTicket) else { return }
            speech = nil
            DispatchQueue.main.async { self.loading = true }
            let started = Date()
            do {
                // an unload (SpeechModels) takes it from under the dictation that stopped: loaded again at the next start
                let taken = try SpeechModels.shared.take(model, by: "dictation") { [weak self] ticket in
                    guard let self else { return }
                    self.work.sync {
                        guard self.speechTicket == ticket, self.speech != nil else { return }
                        self.speech = nil; self.speechId = ""; self.waiting = []
                        DispatchQueue.main.async { self.loaded = false; self.loadedId = "" }
                    }
                }
                let s: OnnxSpeech
                do { s = try OnnxSpeech(model, model: taken.model) } catch { SpeechModels.shared.release("dictation", reason: "failed"); throw error }
                s.onPhrase = { [weak self] phrase in DispatchQueue.main.async { DictationSubtitle.hide() }; self?.phrase(phrase) }
                // the phrase being said, by the pointer, as macOS's dictation shows it (owner 28.11.2026); the final
                // phrase is pasted as before
                s.partialEvery = 0.3   // owner 28.11.2026: the words as they come, not once a second
                s.onPartial = { [weak self] text in DispatchQueue.main.async { if self?.recording == true { self?.heardAt = Date(); DictationSubtitle.show(text) } } }
                speech = s
                speechId = model.id
                speechTicket = taken.ticket
                s.feed(waiting)
                waiting = []
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                DispatchQueue.main.async {
                    self.loading = false; self.loaded = true; self.loadedId = model.id
                    Log.info("dictation", "model loaded", ["model": model.id, "ms": ms, "shared": taken.shared, "rss_mb": Memory.residentMB()])
                }
            } catch {
                waiting = []
                DispatchQueue.main.async {
                    self.loading = false
                    self.problem = "\(model.name) did not load: \(error)"
                    Log.error("dictation", "model did not load", ["model": model.id, "error": "\(error)"])
                    self.stop("model failed")
                }
            }
        }
    }

    /// The dictation lets go of its model now (another chosen, macOS recognizes, off): it leaves memory unless a
    /// conversation holds it (SpeechModels).
    private func unloadModel(_ reason: String) {
        work.async { [self] in
            waiting = []
            guard speech != nil else { return }
            speech = nil
            speechId = ""
            SpeechModels.shared.release("dictation", reason: reason)
            DispatchQueue.main.async {
                self.loaded = false
                self.loadedId = ""
                Log.info("dictation", "model released", ["reason": reason])
            }
        }
    }

    private func armQuietStop() {
        quietStop?.cancel()
        let seconds = quietStopS
        guard seconds > 0 else { return }   // Infinite: only the key stops it
        let item = DispatchWorkItem { [weak self] in self?.stop("\(seconds) s without speech") }
        quietStop = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(seconds), execute: item)
    }

    /// A dictated piece goes on the text: its first letter small (owner 28.11.2026: every piece began with a capital),
    /// unless its first word is all capitals or mixed (MCP, iPhone) or the English «I».
    static func lowerFirst(_ text: String) -> String {
        guard let first = text.first, first.isUppercase else { return text }
        let word = text.prefix { $0.isLetter || $0 == "'" || $0 == "’" }
        if word == "I" || word.hasPrefix("I'") || word.hasPrefix("I’") { return text }
        if word.dropFirst().contains(where: { $0.isUppercase }) { return text }
        return first.lowercased() + text.dropFirst()
    }

    /// The recognizer ends every phrase with a full stop; a dictated piece goes on without it (owner 28.11.2026).
    /// Kept: «?», «!», an ellipsis and an abbreviation with a dot inside its last word (e.g., U.S.).
    static func dropLastDot(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("."), !trimmed.hasSuffix("..") else { return text }
        let body = trimmed.dropLast()
        let lastWord = body.split(separator: " ").last ?? ""
        if lastWord.contains(".") { return text }
        return String(body)
    }

    /// A phrase recognized (the main thread): pasted, a space before all but the first of a recording.
    private func phrase(_ phrase: Phrase) {
        guard enabled else { return }
        pasted(phrase.text, audio: Double(phrase.audio.count) / 16000, end: phrase.end)
    }

    private func pasted(_ said: String, audio: Double, end: Double) {
        let text = (phrases > 0 ? " " : "") + Self.lowerFirst(Self.dropLastDot(said))
        phrases += 1
        if recording { armQuietStop() }
        let result = paste.insert(text)
        Log.info("dictation", "phrase", ["audio_s": String(format: "%.1f", audio), "engine": engineName,
                                         "after_end_ms": Int((Date().timeIntervalSince1970 - end) * 1000),
                                         "chars": text.count, "paste": result])
    }
}

/// The text in by the clipboard and ⌘V (keyCode 9: the same key in the Russian layout), not typed letter by letter
/// (a keyboard switcher would watch typed letters). What the clipboard held comes back after RESTORE_S unless
/// someone changed it meanwhile; phrases close together keep the first one's saved content. Our text is marked
/// org.nspasteboard.TransientType: clipboard managers skip it.
final class Paste {
    static let RESTORE_S = 0.5
    static let TRANSIENT = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private var saved: [NSPasteboardItem] = []
    private var ours = -1
    private var restore: DispatchWorkItem?

    func insert(_ text: String) -> String {
        let board = NSPasteboard.general
        guard CGPreflightPostEventAccess() || AXIsProcessTrusted() else { return "no Accessibility for ⌘V" }
        if board.changeCount != ours {   // not ours: what the person had
            saved = (board.pasteboardItems ?? []).map { item in
                let copy = NSPasteboardItem()
                for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
                return copy
            }
        }
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: Self.TRANSIENT)
        guard board.writeObjects([item]) else { return "clipboard refused" }
        ours = board.changeCount
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
        restore?.cancel()
        let item2 = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if board.changeCount == ours {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
                Log.info("dictation", "clipboard given back", ["items": saved.count])
            } else {
                Log.info("dictation", "clipboard changed meanwhile: not given back")
            }
            saved = []
            ours = -1
        }
        restore = item2
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.RESTORE_S, execute: item2)
        return "⌘V sent"
    }
}

/// An active event tap for one key, on its own thread and run loop (not the main thread: a busy window must not delay
/// the keyboard). macOS turns a slow tap off: it is turned on again at once.
final class KeyTap {
    private var port: CFMachPort?
    private var loop: CFRunLoop?
    private var key: Int64 = 0
    private var onPress: (() -> Void)?
    private var seen = Set<Int64>()   // the special keys and system events logged once each (what 🎤 sends, if not 176)
    private(set) var running = false
    /// macOS's dictation shortcut «a modifier twice» taken over (DictationShortcut): its flag, and the taps so far.
    var twice: CGEventFlags?
    private var downAt: Double?, lastUp = 0.0, taps = 0, clean = true, swallowing = false
    static let TAP_MAX = 0.3, GAP = 0.45

    func start(key: Int64, onPress: @escaping () -> Void) -> Bool {
        guard !running else { return true }
        self.key = key
        self.onPress = onPress
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << 14)   // 14: NSSystemDefined
            | (1 << CGEventType.flagsChanged.rawValue)   // macOS's «modifier twice» dictation shortcut
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: CGEventMask(mask), callback: keyTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.port = port
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "clodex.key-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        running = true
        return true
    }

    func stop() {
        guard running, let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let loop { CFRunLoopStop(loop) }
        self.port = nil
        loop = nil
        running = false
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            Log.warn("dictation", "key tap turned on again", ["why": type == .tapDisabledByTimeout ? "timeout" : "user input"])
            return Unmanaged.passUnretained(event)
        }
        if type == .flagsChanged, let twice {
            // a clean tap of the shortcut's modifier alone; two within GAP start or stop the dictation
            // the second press is swallowed, down and up: macOS sees one tap and does not start its own dictation too
            // (28.11.2026: with its shortcut turned off in the settings it still started, and both pasted)
            let now = ProcessInfo.processInfo.systemUptime
            let mods = event.flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn])
            if mods == twice {
                if now - lastUp > Self.GAP { taps = 0 }
                downAt = now; clean = true
                swallowing = taps == 1
                return swallowing ? nil : Unmanaged.passUnretained(event)
            } else if mods.isEmpty, let down = downAt {
                downAt = nil
                let swallowed = swallowing
                swallowing = false
                if clean && now - down <= Self.TAP_MAX {
                    taps += 1; lastUp = now
                    if taps == 2 { taps = 0; Log.info("dictation", "shortcut caught", ["twice": twice.rawValue]); onPress?() }
                } else { taps = 0 }
                return swallowed ? nil : Unmanaged.passUnretained(event)
            } else { downAt = nil; taps = 0; swallowing = false }
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown { clean = false; taps = 0 }
        if type == .keyDown || type == .keyUp {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if code == key {
                if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    Log.info("dictation", "key caught and swallowed", ["key": code])
                    onPress?()
                }
                return nil
            }
            if type == .keyDown && code >= 160 && seen.insert(code).inserted {   // the top row's special keys only
                Log.info("dictation", "special key seen", ["key": code])
            }
        } else if type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 {
            let code = Int64((ns.data1 & 0xFFFF0000) >> 16)
            if seen.insert(1000 + code).inserted { Log.info("dictation", "system key seen", ["code": code]) }
        }
        return Unmanaged.passUnretained(event)
    }
}

private func keyTapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                            _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<KeyTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}

/// The process's memory as Activity Monitor shows it (the physical footprint), in MB.
enum Memory {
    static func residentMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_000_000) : -1
    }
}

/// The dictation's phrase being said, in a small glass bubble by the mouse pointer that follows it and takes no clicks
/// (owner 28.11.2026: macOS's own dictation shows the words as they come; ours showed only the final phrase).
/// The pointer in Clodex's colors while it dictates (owner 28.11.2026): the system's arrow and I-beam images are
/// registered anew, recolored — cyan for dark, the user's orange for light — through the WindowServer's private cursor
/// API, as Mousecape does (on macOS 26+ the names end in S: ArrowS, IBeamS; the old names are taken and ignored). The
/// shown cursor takes a new image only when its kind changes, so the kind flips for a moment (SetsCursorInBackground).
/// The originals are kept in memory and on disk until put back, so a crash mid-dictation is undone at the next launch
/// (else only a logout would). Not macOS's Accessibility pointer colors: that domain needs Full Disk Access, and
/// strings there crashed the owner's system (28.11.2026).
enum PointerColors {
    private static let NAMES = ["com.apple.coregraphics.ArrowS", "com.apple.coregraphics.IBeamS"]
    private struct Cursor { let name: String; let size: CGSize; let hot: CGPoint; let frames: Int; let duration: CGFloat; let images: [CGImage] }
    private static var originals: [Cursor] = []
    private static var dir: URL { Paths.root.appendingPathComponent("pointer", isDirectory: true) }

    private static var watch: Timer?

    static func dictating() {
        let cid = CGSMainConnectionID()
        if originals.isEmpty {
            // the originals saved before (a crash left Clodex's colors on), else the system's — never Clodex's own
            originals = load()
            if originals.isEmpty {
                originals = NAMES.compactMap { copy(cid, $0) }.filter { !ours($0) }
                save(originals)
            }
        }
        color(cid)
        Log.info("dictation", "pointer colored", ["cursors": originals.count])
        // owner 28.11.2026: colored the whole dictation — a display change or macOS itself may put the system's back
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            guard let arrow = copy(cid, NAMES[0]), !ours(arrow) else { return }
            color(cid)
            Log.info("dictation", "pointer colored again")
        }
    }

    private static func color(_ cid: Int32) {
        for c in originals {
            let colored = c.images.compactMap(recolor)
            guard colored.count == c.images.count else { continue }
            register(cid, Cursor(name: c.name, size: c.size, hot: c.hot, frames: c.frames, duration: c.duration, images: colored))
        }
        redraw(cid)
    }

    /// Whether a cursor already wears Clodex's colors: its opaque pixels near the cyan.
    private static func ours(_ c: Cursor) -> Bool {
        guard let image = c.images.first, let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
              bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let px = data.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
        var cyan = 0, opaque = 0
        for i in 0..<(image.width * image.height) where px[i * 4 + 3] > 230 {
            opaque += 1
            if px[i * 4 + 2] > 150 && px[i * 4] < 110 { cyan += 1 }
        }
        return opaque > 0 && cyan * 4 > opaque
    }

    /// How the pointer looks while dictating, for Settings (owner 28.11.2026: the arrow alone, small): recolored and
    /// cut to its drawn part.
    static func preview() -> NSImage? {
        // the system's own arrow, as the dictation recolors it, at its largest scale (NSCursor's image is another one)
        guard let arrow = (originals.first ?? copy(CGSMainConnectionID(), NAMES[0])),
              let cg = arrow.images.max(by: { $0.width < $1.width }),
              let colored = ours(arrow) ? cg : recolor(cg) else { return nil }   // while dictating it is colored already
        let w = colored.width, h = colored.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = ctx.data else { return nil }
        ctx.draw(colored, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 20 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } }
        guard maxX >= minX, let full = ctx.makeImage(),
              let cut = full.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else { return nil }
        let scale = CGFloat(w) / arrow.size.width
        return NSImage(cgImage: cut, size: CGSize(width: CGFloat(cut.width) / scale, height: CGFloat(cut.height) / scale))
    }

    /// The system's own images back: from memory, else from the disk (a crash left them colored).
    static func giveBack() {
        watch?.invalidate()
        watch = nil
        let list = originals.isEmpty ? load() : originals
        guard !list.isEmpty else { return }
        let cid = CGSMainConnectionID()
        list.forEach { register(cid, $0) }
        redraw(cid)
        originals = []
        try? FileManager.default.removeItem(at: dir)
        Log.info("dictation", "pointer given back", ["cursors": list.count])
    }

    private static func copy(_ cid: Int32, _ name: String) -> Cursor? {
        var size = CGSize.zero, hot = CGPoint.zero, frames = 0, duration: CGFloat = 0
        var images: Unmanaged<CFArray>?
        guard CGSCopyRegisteredCursorImages(cid, name, &size, &hot, &frames, &duration, &images) == .success,
              let list = images?.takeRetainedValue() as? [CGImage], !list.isEmpty else { return nil }
        return Cursor(name: name, size: size, hot: hot, frames: frames, duration: duration, images: list)
    }

    private static func register(_ cid: Int32, _ c: Cursor) {
        var seed: Int32 = 0
        let error = CGSRegisterCursorWithImages(cid, c.name, true, true, c.size, c.hot, c.frames, c.duration, c.images as CFArray, &seed)
        if error != .success { Log.warn("dictation", "pointer not registered", ["name": c.name, "error": error.rawValue]) }
    }

    /// The shown cursor changes kind for a moment, so the newly registered image is drawn.
    private static func redraw(_ cid: Int32) {
        _ = CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        NSCursor.iBeam.set()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NSCursor.arrow.set()
            let at = CGEvent(source: nil)?.location ?? .zero
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
    }

    /// Dark (the fill) to Clodex's cyan, light (the outline) to the user's orange; the alpha kept.
    private static func recolor(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        let dark = (0.17, 0.70, 0.81), light = (0.94, 0.54, 0.17)
        for i in 0..<(w * h) {
            let a = Double(px[i * 4 + 3]) / 255
            if a == 0 { continue }
            let t = min(max((Double(px[i * 4]) + Double(px[i * 4 + 1]) + Double(px[i * 4 + 2])) / 3 / 255 / a, 0), 1)
            px[i * 4] = UInt8(min(255, (dark.0 + (light.0 - dark.0) * t) * a * 255))
            px[i * 4 + 1] = UInt8(min(255, (dark.1 + (light.1 - dark.1) * t) * a * 255))
            px[i * 4 + 2] = UInt8(min(255, (dark.2 + (light.2 - dark.2) * t) * a * 255))
        }
        return ctx.makeImage()
    }

    private static func save(_ list: [Cursor]) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var meta: [[String: Any]] = []
        for (k, c) in list.enumerated() {
            for (i, image) in c.images.enumerated() {
                let rep = NSBitmapImageRep(cgImage: image)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(k)-\(i).png"))
            }
            meta.append(["name": c.name, "w": c.size.width, "h": c.size.height, "x": c.hot.x, "y": c.hot.y,
                         "frames": c.frames, "duration": c.duration, "images": c.images.count])
        }
        try? JSON.data(["cursors": meta]).write(to: dir.appendingPathComponent("cursors.json"))
    }

    private static func load() -> [Cursor] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("cursors.json")),
              let list = JSON.object(data)?["cursors"] as? [[String: Any]] else { return [] }
        return list.enumerated().compactMap { k, m in
            func n(_ key: String) -> Double { (m[key] as? NSNumber)?.doubleValue ?? 0 }
            let images = (0..<Int(n("images"))).compactMap { i -> CGImage? in
                NSImage(contentsOf: dir.appendingPathComponent("\(k)-\(i).png"))?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            guard let name = m["name"] as? String, images.count == Int(n("images")), !images.isEmpty else { return nil }
            return Cursor(name: name, size: CGSize(width: n("w"), height: n("h")), hot: CGPoint(x: n("x"), y: n("y")),
                          frames: Int(n("frames")), duration: CGFloat(n("duration")), images: images)
        }
    }
}

/// Clodex is never the active app (a menu-bar app whose panels do not activate it), and macOS shows only the active
/// app's pointer changes: without this the dialog's corner kept the arrow (owner 30.11.2026: «the resize pointer still
/// does not show on the corner»). Asked for at launch and again whenever the corner is hovered.
enum BackgroundPointer {
    static func allow(_ on: Bool = true) {
        let cid = CGSMainConnectionID()
        let error = CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
        if error != .success { Log.warn("dialog", "background pointer refused", ["error": error.rawValue]) }
    }

    /// Whether the pointer macOS shows now is the given one (by its hot spot and size, within a point: the system's
    /// copy of the resize pointer is 23×22 with its spot at 11.5, NSCursor's 22×22 at 11).
    static func shown(_ cursor: NSCursor) -> Bool {
        guard let now = NSCursor.currentSystem else { return false }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 1 }
        return near(now.hotSpot.x, cursor.hotSpot.x) && near(now.hotSpot.y, cursor.hotSpot.y)
            && near(now.image.size.width, cursor.image.size.width) && near(now.image.size.height, cursor.image.size.height)
    }

    /// Checks (--cursor-test): from this inactive process the resize pointer is not shown unless allowed (the fault),
    /// and is once allowed (a moving mouse makes the front app take it back: run with the mouse still). The arrow put back.
    static func selfTest() -> [String] {
        _ = NSApplication.shared   // a command-line run: the window server's connection made as the app's is
        let resize = NSCursor.frameResize(position: .bottomRight, directions: .all)
        func d(_ c: NSCursor?) -> String { c.map { "spot \($0.hotSpot) size \($0.image.size)" } ?? "none" }
        allow(false)
        resize.set()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let before = shown(resize)
        allow()
        // the front app puts its own pointer back on each move of the mouse: tried a few times
        var ok = false, seen = ""
        for _ in 0..<10 where !ok {
            resize.set()
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            ok = shown(resize)
            seen = d(NSCursor.currentSystem)
        }
        NSCursor.arrow.set()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        var failed: [String] = []
        if NSRunningApplication.current.isActive { failed.append("the test process is active: it proves nothing") }
        print("not allowed: \(before ? "shown" : "not shown"); allowed: \(ok ? "shown" : "not shown") (resize \(d(resize)); shown \(seen))")
        if !ok { failed.append("the resize pointer set from an inactive app is not the one shown") }
        if !shown(NSCursor.arrow) { failed.append("the arrow not put back") }
        return failed
    }
}

// the WindowServer's cursor calls (SkyLight, re-exported by CoreGraphics), as Mousecape's CGSCursor.h
@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSRegisterCursorWithImages") private func CGSRegisterCursorWithImages(_ cid: Int32, _ name: UnsafePointer<CChar>, _ global: Bool, _ instant: Bool, _ size: CGSize, _ hot: CGPoint, _ frames: Int, _ duration: CGFloat, _ images: CFArray, _ seed: UnsafeMutablePointer<Int32>) -> CGError
@_silgen_name("CGSCopyRegisteredCursorImages") private func CGSCopyRegisteredCursorImages(_ cid: Int32, _ name: UnsafePointer<CChar>, _ size: UnsafeMutablePointer<CGSize>, _ hot: UnsafeMutablePointer<CGPoint>, _ frames: UnsafeMutablePointer<Int>, _ duration: UnsafeMutablePointer<CGFloat>, _ images: UnsafeMutablePointer<Unmanaged<CFArray>?>) -> CGError
@_silgen_name("CGSSetConnectionProperty") private func CGSSetConnectionProperty(_ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> CGError

/// Clodex's icon in a small circle with the user's orange rim, turning by the pointer while the corrector works
/// (owner 28.11.2026: the animation is the corrector's; the dictation colors the pointer itself).
struct ClodexIcon: View {
    let side: CGFloat
    var spinning = false

    var body: some View {
        TimelineView(.animation(paused: !spinning)) { time in
            let turn = spinning ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2 * 360 : 0
            ZStack {
                Circle().fill(Color.black)
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon).resizable().scaledToFill().frame(width: side + 6, height: side + 6)
                }
            }
            .frame(width: side, height: side)
            .clipShape(Circle())
            .rotationEffect(.degrees(turn))
            .overlay(Circle().stroke(BubbleColor.user, lineWidth: 1.5))
        }
    }
}

enum DictationSubtitle {
    private static var idle: DispatchWorkItem?
    private static var panel: NSPanel?
    private static var host: NSHostingView<AnyView>?
    private static var follow: Timer?

    static func show(_ text: String) {
        let p = panel ?? {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = .popUpMenu
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel = p
            return p
        }()
        let view = AnyView(
            Text(text).font(.system(size: 13)).foregroundStyle(BubbleColor.accent).lineLimit(2).truncationMode(.head)
                .frame(maxWidth: 420, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .glassBubble(radius: 10, tint: BubbleColor.clodexTint, bar: BubbleColor.cyan)
                .padding(8).environment(\.colorScheme, .light))
        if let host { host.rootView = view } else { let h = NSHostingView(rootView: view); host = h; p.contentView = h }
        p.setContentSize(host?.fittingSize ?? NSSize(width: 200, height: 40))
        place(p)
        p.orderFrontRegardless()
        // owner 28.11.2026: it hides by itself when no new words come (FloatingUI.BUBBLE_HIDE_S)
        idle?.cancel()
        let item = DispatchWorkItem { hide() }
        idle = item
        DispatchQueue.main.asyncAfter(deadline: .now() + FloatingUI.BUBBLE_HIDE_S, execute: item)
        if follow == nil { follow = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in if let panel { place(panel) } } }
    }

    /// Below and right of the pointer, clear of its arrow, kept on the screen.
    private static func place(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let area = NSScreen.screens.first { $0.frame.contains(mouse) }?.visibleFrame ?? .infinite
        let x = min(mouse.x + 14, area.maxX - p.frame.width)
        let y = max(mouse.y - p.frame.height - 12, area.minY)
        p.setFrameOrigin(NSPoint(x: x, y: y))
    }

    static func hide() {
        follow?.invalidate()
        follow = nil
        panel?.orderOut(nil)
    }
}

/// macOS's own on-device recognizer for the dictation (owner 28.11.2026) and the conversation: one growing
/// transcription per request; a pause of PAUSE_S ends a phrase and a fresh request starts. append may be called from
/// any thread (the request is under the lock); everything else runs on the main thread.
final class SystemSpeech {
    static let PAUSE_S = 1.0
    var onPartial: ((String) -> Void)?
    /// The phrase with when it began and when it last grew (unix s).
    var onPhrase: ((String, Double, Double) -> Void)?
    var muteUntil = 0.0   // the start cue is not heard
    private let recognizer: SFSpeechRecognizer
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var text = ""
    private var started = 0.0, grew = 0.0
    private var pause: DispatchWorkItem?
    /// Listening: between begin() and finish() or cancel().
    private(set) var running = false

    init(_ recognizer: SFSpeechRecognizer) { self.recognizer = recognizer }

    func begin() { running = true; next() }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard Date().timeIntervalSince1970 >= muteUntil else { return }
        lock.withLock { request }?.append(buffer)
    }

    /// The phrase being said is given as a phrase, and nothing more is heard.
    func finish() {
        running = false
        endPhrase()
        task?.cancel()
        lock.withLock { request?.endAudio(); request = nil }
    }

    /// Nothing more is heard, and the phrase being said is dropped.
    func cancel() {
        running = false
        pause?.cancel()
        text = ""
        task?.cancel(); task = nil
        lock.withLock { request?.endAudio(); request = nil }
    }

    private func next() {
        task?.cancel()
        let old = lock.withLock { request }
        old?.endAudio()
        guard running else { return }
        let fresh = SFSpeechAudioBufferRecognitionRequest()
        fresh.shouldReportPartialResults = true
        fresh.requiresOnDeviceRecognition = true
        fresh.addsPunctuation = true
        lock.withLock { request = fresh }
        text = ""
        task = recognizer.recognitionTask(with: fresh) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.lock.withLock({ self.request }) === fresh else { return }
                if let result {
                    let now = Date().timeIntervalSince1970
                    if self.text.isEmpty { self.started = now }
                    self.text = result.bestTranscription.formattedString
                    self.grew = now
                    self.onPartial?(self.text)
                    self.armPause()
                    if result.isFinal { self.endPhrase(); self.next() }
                } else if error != nil, self.running {
                    self.next()   // the recognizer gave up (a long silence): a fresh request
                }
            }
        }
    }

    private func armPause() {
        pause?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.endPhrase(); self?.next() }
        pause = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.PAUSE_S, execute: item)
    }

    private func endPhrase() {
        pause?.cancel()
        let said = text.trimmingCharacters(in: .whitespaces)
        text = ""
        if !said.isEmpty { onPhrase?(said, started, grew) }
    }
}
