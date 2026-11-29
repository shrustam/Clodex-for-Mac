import Accelerate
import Foundation

/// Kaldi's fbank as kaldi-native-fbank computes it for the speech models (the reference reference features, sherpa-onnx):
/// 16 kHz, frames of 25 ms every 10 ms, snip_edges false (the first frame centred on the first shift, reflected at the
/// edges), a Hann window, no pre-emphasis, no DC removal, a 400-point DFT (not rounded to a power of two), the power
/// spectrum on `bins` triangular mel bands from low to high Hz, the natural log floored at FLT_EPSILON.
struct Fbank {
    static let RATE = 16000, LENGTH = 400, SHIFT = 160
    let bins: Int
    private let window: [Double]
    /// The DFT as one matrix product: [LENGTH × bins of the spectrum], row t the cosines (sines) of sample t.
    private let cosTable: [Double], sinTable: [Double]
    private let banks: [(first: Int, weights: [Double])]

    init(bins: Int = 64, low: Double = 0, high: Double = 8000) {
        self.bins = bins
        let n = Self.LENGTH
        window = (0..<n).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n - 1)) }
        let half = n / 2 + 1
        var c = [Double](repeating: 0, count: half * n), s = c
        for k in 0..<half { for t in 0..<n { let a = 2 * Double.pi * Double(k * t % n) / Double(n); c[t * half + k] = cos(a); s[t * half + k] = sin(a) } }
        cosTable = c; sinTable = s
        func mel(_ f: Double) -> Double { 1127 * log(1 + f / 700) }
        let lowMel = mel(low), highMel = mel(high), delta = (highMel - lowMel) / Double(bins + 1)
        let binHz = Double(Self.RATE) / Double(n)
        banks = (0..<bins).map { b in
            let left = lowMel + Double(b) * delta, centre = left + delta, right = centre + delta
            var first = -1, weights: [Double] = []
            for i in 0..<half {
                let m = mel(binHz * Double(i))
                guard m > left && m < right else { continue }
                if first < 0 { first = i }
                weights.append(m <= centre ? (m - left) / (centre - left) : (right - m) / (right - centre))
            }
            return (max(0, first), weights)
        }
    }

    /// [frames][bins] of 16 kHz samples in -1…1, as they are (checked on the Mac 25.11.2026: scaled by 32768, GigaAM
    /// heard a garbled, shortened question for a longer one; as they are — the phrase exactly).
    func features(_ samples: [Float]) -> [[Float]] {
        let n = samples.count
        guard n > 0 else { return [] }
        let frames = (n + Self.SHIFT / 2) / Self.SHIFT
        let half = Self.LENGTH / 2 + 1
        var out: [[Float]] = []
        out.reserveCapacity(frames)
        // the frames' DFTs a block at a time as two matrix products (29.11.2026: the plain sums took a fifth of every
        // recognition, the partial results of a long phrase over and over); the same sums in another order
        let block = 256
        var x = [Double](repeating: 0, count: block * Self.LENGTH)
        var re = [Double](repeating: 0, count: block * half), im = re
        for first in stride(from: 0, to: frames, by: block) {
            let count = min(block, frames - first)
            for r in 0..<count {
                let start = (first + r) * Self.SHIFT + Self.SHIFT / 2 - Self.LENGTH / 2
                for t in 0..<Self.LENGTH {
                    var i = start + t
                    if i < 0 { i = -i - 1 }
                    if i >= n { i = 2 * n - 1 - i }
                    i = min(max(i, 0), n - 1)
                    x[r * Self.LENGTH + t] = Double(samples[i]) * window[t]
                }
            }
            vDSP_mmulD(x, 1, cosTable, 1, &re, 1, vDSP_Length(count), vDSP_Length(half), vDSP_Length(Self.LENGTH))
            vDSP_mmulD(x, 1, sinTable, 1, &im, 1, vDSP_Length(count), vDSP_Length(half), vDSP_Length(Self.LENGTH))
            for r in 0..<count {
                let row = r * half
                out.append(banks.map { bank in
                    var e = 0.0
                    for (j, w) in bank.weights.enumerated() {
                        let k = row + bank.first + j
                        e += (re[k] * re[k] + im[k] * im[k]) * w
                    }
                    return Float(log(max(e, Double(Float.ulpOfOne))))
                })
            }
        }
        return out
    }
}

/// A NeMo transducer of sherpa-onnx's layout (encoder, decoder with LSTM states, joiner, tokens.txt): GigaAM v3 and
/// Parakeet, the models of the catalog (Settings → Speech → More models). Greedy decoding with at most 10 tokens a
/// step, as sherpa and the reference reference transcribe.
final class Transducer {
    let encoder: OrtNet, decoder: OrtNet, joiner: OrtNet
    let tokens: [String]
    let blank: Int
    let fbank: Fbank
    private let stateDim: Int

    /// One model in memory for all its users (Clodex for the Mac: a conversation and the dictation at once loaded it
    /// twice, owner 28.11.2026): the same folder gives the same instance while anyone holds it.
    private final class Weak { weak var value: Transducer?; init(_ v: Transducer) { value = v } }
    private static var loaded: [String: Weak] = [:]
    private static let loadedLock = NSLock()
    static func shared(dir: URL, names: [String]) throws -> Transducer {
        try loadedLock.withLock {
            let key = dir.standardizedFileURL.path + "|" + names.joined(separator: ",")
            if let t = loaded[key]?.value { return t }
            let t = try Transducer(dir: dir, names: names)
            loaded[key] = Weak(t)
            return t
        }
    }
    private let running = NSLock()   // its users take turns

    init(dir: URL, names: [String]) throws {
        func file(_ i: Int) -> URL { dir.appendingPathComponent(names[i]) }
        // on the CPU: GigaAM v3's int8 encoder on Core ML failed every run (26.11.2026)
        encoder = try OrtNet(file(0), coreML: false, threads: 4)
        decoder = try OrtNet(file(1), coreML: false, threads: 1)
        joiner = try OrtNet(file(2), coreML: false, threads: 1)
        let lines = try String(contentsOf: file(3), encoding: .utf8).split(separator: "\n")
        var table = [String](repeating: "", count: lines.count)
        for line in lines {
            let parts = line.split(separator: " ")
            if parts.count >= 2, let id = Int(parts.last!), id < table.count { table[id] = parts.dropLast().joined(separator: " ") }
            else if parts.count == 1, let id = Int(parts[0]), id < table.count { table[id] = " " }
        }
        tokens = table
        blank = table.count - 1
        let bins = Int(encoder.inputShapes.first?[1] ?? 64)
        fbank = Fbank(bins: bins > 0 ? bins : 64)
        stateDim = Int(decoder.inputShapes.count > 2 ? decoder.inputShapes[2].last ?? 320 : 320)
    }

    private func decode(_ y: Int, _ h: [Float], _ c: [Float]) throws -> (d: [Float], h: [Float], c: [Float]) {
        let inputs = decoder.inputs
        let out = try decoder.run([inputs[0]: .init(value: .int32([Int32(y)]), shape: [1, 1]),
                                   inputs[1]: .init(value: .int32([1]), shape: [1]),
                                   inputs[2]: .init(value: .float(h), shape: [1, 1, Int64(stateDim)]),
                                   inputs[3]: .init(value: .float(c), shape: [1, 1, Int64(stateDim)])])
        let o = decoder.outputs
        return (out[o[0]]!.floats, out[o[2]]!.floats, out[o[3]]!.floats)
    }

    /// The text of 16 kHz samples.
    func transcribe(_ samples: [Float]) throws -> String {
        running.lock()
        defer { running.unlock() }
        let feats = fbank.features(samples)
        guard !feats.isEmpty else { return "" }
        let bins = fbank.bins, frames = feats.count
        var input = [Float](repeating: 0, count: bins * frames)   // [1, bins, frames]
        for t in 0..<frames { for b in 0..<bins { input[b * frames + t] = feats[t][b] } }
        let enc = try encoder.run([encoder.inputs[0]: .init(value: .float(input), shape: [1, Int64(bins), Int64(frames)]),
                                   encoder.inputs[1]: .init(value: .int64([Int64(frames)]), shape: [1])])
        let encoded = enc[encoder.outputs[0]]!
        let dim = Int(encoded.shape[1]), steps = Int(min(encoded.shape[2], enc[encoder.outputs[1]]!.ints.first ?? encoded.shape[2]))
        let e = encoded.floats
        var h = [Float](repeating: 0, count: stateDim), c = h
        var (d, nh, nc) = try decode(blank, h, c)
        h = nh; c = nc
        var ids: [Int] = []
        for t in 0..<steps {
            let column = (0..<dim).map { e[$0 * Int(encoded.shape[2]) + t] }
            for _ in 0..<10 {
                let logits = try joiner.run([joiner.inputs[0]: .init(value: .float(column), shape: [1, Int64(dim), 1]),
                                             joiner.inputs[1]: .init(value: .float(d), shape: [1, Int64(d.count), 1])])[joiner.outputs[0]]!.floats
                var best = 0
                for i in 1..<logits.count where logits[i] > logits[best] { best = i }
                if best == blank { break }
                ids.append(best)
                (d, h, c) = try decode(best, h, c)
            }
        }
        return ids.map { tokens[$0] }.joined().replacingOccurrences(of: "▁", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
