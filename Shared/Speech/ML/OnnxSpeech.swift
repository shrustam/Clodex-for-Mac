import AVFoundation
import Foundation

/// Speech recognition with a downloaded model (GigaAM v3, Parakeet… of Settings → Speech), as the reference reference recognizer:
/// Silero VAD on 32 ms pieces finds the speech; a phrase ends after END_SILENCE_S without it or at MAX_PHRASE_S; it is
/// transcribed whole, and while it goes on every PARTIAL_S for the growing bubble. END_SILENCE_S is the phones' (their Silero
/// minSilenceDuration 0.5 s at the same threshold 0.5; owner 27.11.2026: a shorter pause cuts speech into shorter phrases and a
/// smaller bubble, the same pause on the iPhone and on Android; 1 s until
/// then; the reference 0.3 s is for its NPU's answer time). A request of several phrases is glued (GLUE_PAUSE_S 1.5 s).
final class OnnxSpeech {
    static let END_SILENCE_S = 0.5, PARTIAL_S = 1.0, MAX_PHRASE_S = 25.0, PREROLL_S = 0.32, SPEECH: Float = 0.5
    private let model: Transducer
    private let vad: OrtNet
    private var h = [Float](repeating: 0, count: 128), c = [Float](repeating: 0, count: 128)
    static let VAD_RESET_S = 2.0
    private var quietRun = 0.0, reset = false   // seconds without speech; Silero's state reset in this pause
    private var pending: [Float] = []           // samples not yet given to the VAD
    private var preroll: [Float] = []
    private var phrase: [Float] = []
    private var speaking = false
    private var silence = 0.0
    private var startedAt = 0.0
    private var lastPartial = 0.0
    private let queue = DispatchQueue(label: "speech.onnx", qos: .userInitiated)
    private let decoding = DispatchQueue(label: "speech.onnx-decode", qos: .userInitiated)
    private var busy = false
    private var generation = 0   // a phrase's end: a partial result decoded before it is not given after it
    var onPartial: ((String) -> Void)?
    /// How often the phrase being said is decoded for a partial result (PARTIAL_S unless the app wants it livelier;
    /// a decode still running skips the next).
    var partialEvery = PARTIAL_S
    var onPhrase: ((Phrase) -> Void)?
    let name: String

    convenience init(_ speech: SpeechModel) throws {
        try self.init(speech, model: Transducer.shared(dir: SpeechStore.dir(speech), names: speech.names))
    }

    /// Over a model already in memory (Clodex for the Mac: its SpeechModels cache, one for a conversation and the
    /// dictation); the VAD and the phrase's state are this instance's own.
    init(_ speech: SpeechModel, model: Transducer) throws {
        self.model = model
        guard let url = Bundle.main.url(forResource: "models", withExtension: nil)?.appendingPathComponent("silero_vad.onnx") else {
            throw OrtNet.Failure(description: "no silero_vad.onnx")
        }
        vad = try OrtNet(url, coreML: false, threads: 1)
        name = speech.name
    }

    /// The phrase being said is dropped, unsaid (Clodex for the Mac: its dictation took the microphone meanwhile).
    func drop() {
        queue.async { [self] in pending = []; preroll = []; phrase = []; speaking = false; silence = 0 }
    }

    /// 16 kHz mono samples of the microphone.
    func feed(_ samples: [Float]) {
        queue.async { [self] in
            pending += samples
            while pending.count >= 512 {
                let piece = Array(pending.prefix(512))
                pending.removeFirst(512)
                step(piece)
            }
        }
    }

    private func step(_ piece: [Float]) {
        let prob: Float
        do {
            let out = try vad.run(["x": .init(value: .float(piece), shape: [1, 512]),
                                   "h": .init(value: .float(h), shape: [2, 1, 64]), "c": .init(value: .float(c), shape: [2, 1, 64])])
            prob = out["prob"]?.floats.first ?? 0
            h = out["new_h"]?.floats ?? h
            c = out["new_c"]?.floats ?? c
        } catch { return }
        // Silero's state starts anew after VAD_RESET_S without speech, once a pause (the reference SttService VAD_RESET_S,
        // hg 2059): after his voice and the metronome through the echo cancellation its h/c went «deaf» for over 10 s —
        // a short one-word yes 3 s after his speech gave 2 frames over 0.5 instead of 10–12
        quietRun = prob >= Self.SPEECH ? 0 : quietRun + 512.0 / 16000
        if quietRun >= Self.VAD_RESET_S && !reset {
            h = [Float](repeating: 0, count: 128); c = h
            reset = true
        } else if prob >= Self.SPEECH { reset = false }
        let now = Date().timeIntervalSince1970
        if !speaking {
            preroll += piece
            if preroll.count > Int(Self.PREROLL_S * 16000) { preroll.removeFirst(preroll.count - Int(Self.PREROLL_S * 16000)) }
            guard prob >= Self.SPEECH else { return }
            speaking = true
            phrase = preroll
            preroll = []
            silence = 0
            startedAt = now - Double(phrase.count) / 16000
            lastPartial = now
            return
        }
        phrase += piece
        silence = prob >= Self.SPEECH ? 0 : silence + 512.0 / 16000
        let long = Double(phrase.count) / 16000 >= Self.MAX_PHRASE_S
        if silence >= Self.END_SILENCE_S || long {
            let samples = phrase, start = startedAt, end = now - silence
            speaking = false
            generation += 1
            phrase = []
            decoding.async { [self] in
                let text = (try? model.transcribe(samples)) ?? ""
                if !text.isEmpty { DispatchQueue.main.async { self.onPhrase?(Phrase(text: text, start: start, end: end, startExact: true, audio: samples)) } }
            }
        } else if now - lastPartial >= partialEvery && !busy && onPartial != nil {   // Clodex for the Mac: phrases only
            lastPartial = now
            busy = true
            let samples = phrase, mine = generation
            decoding.async { [self] in
                let text = (try? model.transcribe(samples)) ?? ""
                queue.async {
                    busy = false
                    // the phrase ended meanwhile: this partial is older than its phrase (it showed again by the pointer)
                    if !text.isEmpty && generation == mine { DispatchQueue.main.async { self.onPartial?(text) } }
                }
            }
        }
    }
}
