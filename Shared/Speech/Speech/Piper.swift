import AVFoundation
import Foundation

/// A Piper voice (VITS) run by ONNX Runtime with phonemes from the own G2P
/// and the reference server's voices.py run it. Its description is Piper's <model>.onnx.json (phoneme_id_map,
/// audio.sample_rate, inference scales, num_speakers, espeak.voice, vowel_clusters of the voices trained since
/// November 2026). The Android app also takes a sherpa-onnx build's tokens.txt with the model's metadata; these
/// voices all come with their .onnx.json (the catalog, the owner's voices).
final class PiperModel {
    /// The language of the voice's phonemes: the language pack it needs ("ru", "en").
    let onnx: URL
    let lang: String
    let sampleRate: Int
    let noiseScale: Float
    let lengthScale: Float
    let noiseW: Float
    private let speaker: Int64?
    private let ids: [String: [Int64]]
    private let clusters: Set<[String]>
    private let clusterMax: Int
    private let net: OrtNet
    private let lock = NSLock()
    private var unknown = Set<String>()

    struct Failure: Error, CustomStringConvertible { let description: String }

    init(_ onnx: URL, threads: Int32 = 4) throws {
        self.onnx = onnx
        let json = URL(fileURLWithPath: onnx.path + ".json")
        guard let data = try? Data(contentsOf: json),
              let config = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(description: "The voice has no \(json.lastPathComponent).")
        }
        let type = config["phoneme_type"] as? String ?? "espeak"
        guard type == "espeak" else { throw Failure(description: "The voice takes \(type) phonemes; only espeak phonemes are made.") }
        guard let voice = (config["espeak"] as? [String: Any])?["voice"] as? String else {
            throw Failure(description: "The voice's description does not say its language.")
        }
        lang = String(voice.split(separator: "-").first ?? "")
        sampleRate = ((config["audio"] as? [String: Any])?["sample_rate"] as? NSNumber)?.intValue ?? 22050
        let inference = config["inference"] as? [String: Any] ?? [:]
        noiseScale = (inference["noise_scale"] as? NSNumber)?.floatValue ?? 0.667
        lengthScale = (inference["length_scale"] as? NSNumber)?.floatValue ?? 1.0
        noiseW = (inference["noise_w"] as? NSNumber)?.floatValue ?? 0.8
        let speakers = (config["num_speakers"] as? NSNumber)?.intValue ?? 1
        speaker = speakers > 1 ? (config["default_speaker_id"] as? NSNumber)?.int64Value ?? 0 : nil
        var ids: [String: [Int64]] = [:]
        for (k, v) in config["phoneme_id_map"] as? [String: Any] ?? [:] {
            ids[k] = (v as? [NSNumber] ?? []).map(\.int64Value)
        }
        self.ids = ids
        clusters = Set((config["vowel_clusters"] as? [[String]]) ?? [])
        clusterMax = clusters.map(\.count).max() ?? 0
        net = try OrtNet(onnx, coreML: false, threads: threads)
    }

    /// Phonemes the voice does not know, skipped (logged once by the caller).
    var missing: Set<String> { lock.withLock { unknown } }

    /// Adjacent code points the voice knows as one symbol (aɪ in the newer voices) become one item, the longest first.
    func mergeClusters(_ phonemes: [String]) -> [String] {
        if clusters.isEmpty { return phonemes }
        var out: [String] = []
        var i = 0
        outer: while i < phonemes.count {
            var n = min(clusterMax, phonemes.count - i)
            while n >= 2 {
                let part = Array(phonemes[i..<(i + n)])
                if clusters.contains(part) { out.append(part.joined()); i += n; continue outer }
                n -= 1
            }
            out.append(phonemes[i])
            i += 1
        }
        return out
    }

    /// As Piper: ^ _ then each phoneme's ids and _, then $; a phoneme the voice does not know is skipped.
    func ids(_ phonemes: [String]) -> [Int64] {
        let pad = ids["_"] ?? [0]
        var out = (ids["^"] ?? [1]) + pad
        for p in phonemes {
            guard let known = ids[p] else { lock.withLock { _ = unknown.insert(p) }; continue }
            out += known + pad
        }
        return out + (ids["$"] ?? [2])
    }

    /// The voice's samples for the ids (floats as the model gives them).
    func audio(_ input: [Int64], lengthScale: Float? = nil, noiseScale: Float? = nil, noiseW: Float? = nil) throws -> [Float] {
        var given: [String: OrtNet.Tensor] = [
            "input": OrtNet.Tensor(value: .int64(input), shape: [1, Int64(input.count)]),
            "input_lengths": OrtNet.Tensor(value: .int64([Int64(input.count)]), shape: [1]),
            "scales": OrtNet.Tensor(value: .float([noiseScale ?? self.noiseScale, lengthScale ?? self.lengthScale, noiseW ?? self.noiseW]), shape: [3]),
        ]
        if net.inputs.contains("sid") { given["sid"] = OrtNet.Tensor(value: .int64([speaker ?? 0]), shape: [1]) }
        let out = try lock.withLock { try net.run(given, outputs: [net.outputs[0]]) }
        return out[net.outputs[0]]?.floats ?? []
    }
}

/// A Piper VITS voice of the app's own (a folder with its *.onnx and *.onnx.json) run by ONNX Runtime, as the Android app's
/// PiperVoice and the reference server run their voices: numbers and symbols as words (TextNorm), a Russian voice's
/// stress from RUAccent (RuStress), phonemes from the own G2P (G2pPacks; no espeak-ng, GPL). synthesize() hands the
/// sound sentence by sentence while the rest is synthesized; the first sentence clause by clause, so its first sound
/// does not wait for the whole of it (owner's limit: 0.5 s). Not thread-safe: one caller at a time.
final class PiperVoice {
    let dir: URL
    let model: PiperModel
    private let g2p: G2p
    private let stress: ((String) -> String)?
    private var reported = Set<String>()
    /// The speed: 1 — the voice's own, 2 — twice as fast (its length_scale divided by it).
    var speed: Float = 1

    var sampleRate: Int { model.sampleRate }
    var lang: String { model.lang }
    lazy var format: AVAudioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1,
                                                   interleaved: false)!

    /// g2p: the language packs; stress: the Russian text with RUAccent's '+' (nil: the G2P guesses the stress).
    init(dir: URL, model: PiperModel, g2p: G2p, stress: ((String) -> String)?) {
        self.dir = dir
        self.model = model
        self.g2p = g2p
        self.stress = stress
    }

    /// The Piper model in a voice folder, or nil when its description is missing (PiperModel reads it).
    static func piperModel(_ dir: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }.first {
            $0.pathExtension == "onnx" && FileManager.default.fileExists(atPath: $0.path + ".json")
        }
    }

    /// The voice of a folder with the given packs and stress.
    static func load(dir: URL, g2p: G2p, stress: ((String) -> String)?, threads: Int32 = 4) throws -> PiperVoice {
        guard let onnx = piperModel(dir) else { throw PiperModel.Failure(description: "voice files missing in \(dir.lastPathComponent)") }
        let started = Date()
        let model = try PiperModel(onnx, threads: threads)
        Log.info("voice", "voice loaded", ["voice": onnx.lastPathComponent, "ms": Int(Date().timeIntervalSince(started) * 1000)])
        return PiperVoice(dir: dir, model: model, g2p: g2p, stress: stress)
    }

    /// Whether the voice's language pack is there (without it the voice says nothing).
    var speaks: Bool { g2p.available(model.lang) }

    /// The words the voice reads (numbers as words, the Russian stress marked).
    func words(_ text: String) -> String {
        let words = TextNorm.normalize(text, model.lang)
        return model.lang == "ru" ? stress?(words) ?? words : words
    }

    /// The voice's phonemes for text, a sentence at a time (each made when it is taken); none without the
    /// language's pack.
    func phonemes(_ text: String) -> AnySequence<[String]> {
        guard g2p.available(model.lang) else {
            Log.warn("voice", "no pronunciation pack yet", ["lang": model.lang])
            return AnySequence([])
        }
        let m = model
        return AnySequence(g2p.sentences(words(text), model.lang).lazy.map { m.mergeClusters($0) })
    }

    private func audio(_ phonemes: [String]) throws -> [Float] {
        let samples = try model.audio(model.ids(phonemes), lengthScale: model.lengthScale / max(0.25, speed))
        for p in model.missing where !reported.contains(p) {
            reported.insert(p)
            Log.warn("voice", "the voice does not know a phoneme: skipped", ["voice": model.onnx.lastPathComponent, "phoneme": p])
        }
        return samples
    }

    /// A float buffer of the voice's format.
    func buffer(_ samples: [Float]) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, samples.count)))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }

    /// Synthesizes text and hands its sound part by part (float PCM, mono, at the voice's rate) as each is ready,
    /// until alive() turns false. first: the text begins an answer (nothing plays yet) — its first sentence goes
    /// clause by clause: its first clause at once, then as many clauses as are synthesized while the sound already
    /// handed plays (the speed measured on the parts before), as the reference server does; otherwise a sentence goes in
    /// as few parts as fit MAX_PHONEMES. Each sentence at full scale, its later parts never louder than the first; a
    /// sentence ending in "..." (",") is followed by a pause of ELLIPSIS_S. False when nothing was synthesized.
    @discardableResult
    func synthesize(_ text: String, first: Bool = true, alive: () -> Bool = { true }, sentence: (AVAudioPCMBuffer) -> Void) -> Bool {
        let rate = Int64(sampleRate)
        var first = first
        var written: Int64 = 0
        var sentAt: UInt64 = 0
        var workNs: Int64 = 0
        var workN: Int64 = 0
        let began = DispatchTime.now().uptimeNanoseconds
        for phonemes in phonemes(text) {
            if !alive() { break }
            if phonemes.isEmpty { continue }
            // the first sentence clause by clause; a long one in parts of MAX_PHONEMES at most (memory)
            var parts = first ? Self.pieces(phonemes) : Self.chunks(phonemes)
            first = false
            var gain = Float.greatestFiniteMagnitude
            while !parts.isEmpty && alive() {
                var take = 1
                if sentAt != 0 && workN > 0 {
                    let budgetNs = Int64(sentAt) + written * 1_000_000_000 / rate - Int64(DispatchTime.now().uptimeNanoseconds) - Self.READY_MARGIN_NS
                    while take < parts.count &&
                        workNs / workN * Int64(parts.prefix(take + 1).reduce(0) { $0 + $1.count }) <= budgetNs &&
                        parts.prefix(take + 1).reduce(0, { $0 + $1.count + 1 }) - 1 <= Self.MAX_PHONEMES { take += 1 }
                }
                var chunk: [String] = []
                for (k, part) in parts.prefix(take).enumerated() { if k > 0 { chunk.append(" ") }; chunk += part }
                parts.removeFirst(take)
                let s = DispatchTime.now().uptimeNanoseconds
                var samples: [Float]
                do { samples = try audio(chunk) } catch {
                    Log.error("voice", "synthesis failed", ["error": "\(error)"])
                    return written > 0
                }
                workNs += Int64(DispatchTime.now().uptimeNanoseconds - s)
                workN += Int64(chunk.count)
                if !alive() { break }
                if samples.isEmpty { continue }
                // as Piper 1.2 and the reference server: each sentence at full scale, its later parts never louder than the first
                gain = min(gain, 1 / max(0.01, samples.reduce(0) { max($0, abs($1)) }))
                for i in samples.indices { samples[i] = min(1, max(-1, samples[i] * gain)) }
                if sentAt == 0 {
                    sentAt = DispatchTime.now().uptimeNanoseconds
                    Log.info("voice", "first sound", ["ms": Int((sentAt - began) / 1_000_000)])
                }
                sentence(buffer(samples))
                written += Int64(samples.count)
            }
            if phonemes.last == "," && alive() {
                let pause = [Float](repeating: 0, count: Int(Self.ELLIPSIS_S * Double(sampleRate)))
                sentence(buffer(pause))
                written += Int64(pause.count)
            }
        }
        return written > 0
    }

    /// Loads the language pack and the stress in advance so the first answer is not delayed.
    func preload() {
        for phonemes in phonemes("Да.") { _ = try? audio(phonemes); break }
    }

    /// The sound synthesize() hands for text, as 16-bit WAV bytes at the voice's rate (the Mac check, a sample).
    func render(_ text: String) -> Data {
        var pcm = Data()
        synthesize(text) { buffer in
            let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            for x in samples {
                var v = Int16(max(-1, min(1, x)) * 32767).littleEndian
                withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
            }
        }
        return Self.wav(pcm, rate: sampleRate)
    }

    static func wav(_ pcm: Data, rate: Int) -> Data {
        var head = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { head.append(contentsOf: $0) } }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; withUnsafeBytes(of: &x) { head.append(contentsOf: $0) } }
        head.append(contentsOf: Array("RIFF".utf8)); u32(36 + pcm.count); head.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        head.append(contentsOf: Array("data".utf8)); u32(pcm.count)
        return head + pcm
    }

    static let CLAUSE_MIN = 12   // phonemes: «Да,» is too short to be a part of its own
    static let READY_MARGIN_NS: Int64 = 150_000_000
    /// After "..." inside a sentence (owner 23.11.2026; g2p ends that part with "," and no space): longer than
    /// between sentences, where the voice's own tail is the only pause here. the reference server: 1.5 x its sentence pause,
    /// at least this.
    static let ELLIPSIS_S = 0.6
    /// The most phonemes synthesized at once: the voice's memory grows with the length (on an Android phone, 22.11.2026:
    /// 0.75 MB a phoneme), and 100 (about 4 s of speech) keeps it small. A longer sentence is cut at its commas, a
    /// clause longer than that between words.
    static let MAX_PHONEMES = 100

    /// A sentence's clauses (clauses()), those longer than MAX_PHONEMES cut between words.
    static func pieces(_ phonemes: [String]) -> [[String]] {
        clauses(phonemes).flatMap { part -> [[String]] in
            if part.count <= MAX_PHONEMES { return [part] }
            var out: [[String]] = []
            var current: [String] = []
            var word: [String] = []
            func flushWord() {
                if !current.isEmpty && current.count + 1 + word.count > MAX_PHONEMES { out.append(current); current = [] }
                if !current.isEmpty { current.append(" ") }
                current += word
                word = []
            }
            for c in part { if c == " " { flushWord() } else { word.append(c) } }
            if !word.isEmpty { flushWord() }
            if !current.isEmpty { out.append(current) }
            return out
        }
    }

    /// A sentence in as few parts as fit MAX_PHONEMES (the whole sentence when it fits), cut at its clauses.
    static func chunks(_ phonemes: [String]) -> [[String]] {
        if phonemes.count <= MAX_PHONEMES { return [phonemes] }
        var out: [[String]] = []
        var current: [String] = []
        for part in pieces(phonemes) {
            if !current.isEmpty && current.count + 1 + part.count > MAX_PHONEMES { out.append(current); current = [] }
            if !current.isEmpty { current.append(" ") }
            current += part
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// A sentence's phonemes cut after each clause mark (, : ;); parts shorter than CLAUSE_MIN join their
    /// neighbour (the reference server voices.clauses).
    static func clauses(_ phonemes: [String]) -> [[String]] {
        var parts: [[String]] = []
        var current: [String] = []
        for c in phonemes {
            if c == " " && current.isEmpty { continue }  // espeak's space after a comma starts no part
            current.append(c)
            if CLAUSE_END.contains(c) && current.count >= CLAUSE_MIN { parts.append(current); current = [] }
        }
        if !current.isEmpty {
            if !parts.isEmpty && current.count < CLAUSE_MIN { parts[parts.count - 1] += [" "] + current } else { parts.append(current) }
        }
        return parts
    }
    private static let CLAUSE_END: Set<String> = [",", ":", ";"]
}
