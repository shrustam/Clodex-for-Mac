import Foundation

/// RUAccent's three ONNX models, behind a protocol for the tests (the Mac check replays RUAccent's own logits).
protocol RuAccentModels {
    /// The character model: one word's ids -> logits per position [n][3] (NO, STRESS_PRIMARY, STRESS_SECONDARY).
    func accent(_ ids: [Int64]) throws -> [[Float]]
    /// The yo model: one sentence's ids -> logits per token [n][3] (NO_YO, PUNCT, YO).
    func yo(_ ids: [Int64]) throws -> [[Float]]
    /// The homograph model: a batch of pairs (text, variant), padded with 0 -> logits [batch][2].
    func omograph(_ ids: [[Int64]], _ mask: [[Int64]]) throws -> [[Float]]
}

/// Russian stress marks for the assistant's Piper voices: "+" before each stressed vowel, as the reference server on the server and the device
/// puts them (the reference server's stress.py; the owner's voices are trained on them). A copy of the phone app's
/// RuAccent.kt: change them together.
///
/// A port of RUAccent 1.5.8.3 in its tiny mode (github.com/Den4ikAI/ruaccent, MIT, Copyright 2026 Denis Petrov; models
/// and dictionaries ruaccent/accentuator, MIT): yo words by a dictionary and a token model, homographs by the tiny2.1
/// model choosing among the dictionary's variants, the stress of other words by a dictionary or, for words it lacks,
/// by a character model. Kept as RUAccent does it, its quirks too (a batch of homographs paired two by two, the
/// sentence's yo labels indexed by RUAccent's own words), so the stresses are those of the device and of the voices'
/// training (the phone app's tools/ruaccent_fixtures.py records RUAccent's model calls and results). Then stress.py's rules:
/// the first word of each sentence lowered for RUAccent, and its marks merged into the original text word by word
/// (RUAccent drops characters it does not know).
///
/// Not thread-safe (one voice speaks at a time).
final class RuAccent {
    struct Dictionary {
        let accents: [String: String]
        let omographs: [String: [String]]
        let yoWords: [String: String]
        let yoHomographs: [String: String]
        let omographVocab: WordPiece
        let yoVocab: WordPiece
        let charVocab: [String: Int]
    }

    private let models: RuAccentModels
    private let dictionary: Dictionary

    init(_ models: RuAccentModels, _ dictionary: Dictionary) {
        self.models = models
        self.dictionary = dictionary
    }

    /// text with "+" before stressed vowels (a "+" already in the text wins for its word).
    func accent(_ text: String) throws -> String {
        if !RuAccentText.WORD.has(text) { return text }
        return RuAccentText.merge(text, try processAll(RuAccentText.lowerSentenceStarts(text)))
    }

    /// RUAccent's process_all in tiny mode.
    func processAll(_ raw: String) throws -> String {
        let text = RuAccentText.normalize(raw)
        var out = ""
        for sentence in RuAccentText.sentences(text) {
            let (found, between) = RuAccentText.words(sentence)
            if found.isEmpty { out += between.joined(); continue }
            var words = try yo(found, sentence)
            words = try omographs(words)
            words = try stress(words)
            for i in words.indices { out += between[i] + words[i] }
            out += between.last!
        }
        return out
    }

    private func yo(_ words: [String], _ sentence: String) throws -> [String] {
        var words = words
        let lower = sentence.lowercased()
        let labels = lower.unicodeScalars.contains("е") ? try yoLabels(lower) : nil
        for i in words.indices {
            let word = words[i]
            let low = word.lowercased()
            words[i] = RuAccentText.fixCapital(word, dictionary.yoWords[low] ?? word)
            if let labels, i < labels.count, labels[i] == "YO" {
                words[i] = RuAccentText.fixCapital(word, dictionary.yoHomographs[low] ?? word)
            }
        }
        return words
    }

    /// The yo model's label of each word of a sentence (a word: a BERT pre-token; scores averaged over its pieces).
    private func yoLabels(_ sentence: String) throws -> [String] {
        let tokens = dictionary.yoVocab.encode(sentence)
        let ids = [Int64(dictionary.yoVocab.cls)] + tokens.map { Int64($0.id) } + [Int64(dictionary.yoVocab.sep)]
        let logits = try models.yo(ids)
        var labels: [String] = []
        var sum: [Double]?
        var count = 0
        func close() {
            guard let s = sum else { return }
            var best = 0
            for k in s.indices where s[k] / Double(count) > s[best] / Double(count) { best = k }
            labels.append(Self.YO_LABELS[best])
        }
        for (i, token) in tokens.enumerated() {
            let scores = RuAccentText.softmax(i + 1 < logits.count ? logits[i + 1] : [0, 0, 0])
            if sum == nil || !token.subword {
                close()
                sum = [Double](repeating: 0, count: scores.count)
                count = 0
            }
            for k in scores.indices { sum![k] += scores[k] }
            count += 1
        }
        close()
        return labels
    }

    private func omographs(_ words: [String]) throws -> [String] {
        var words = words
        var positions: [Int] = []
        var hypotheses: [String] = []
        var counts: [Int] = []
        var texts: [String] = []
        for (i, word) in words.enumerated() {
            guard let variants = dictionary.omographs[word] else { continue }
            positions.append(i)
            counts.append(variants.count)
            hypotheses += variants
            var marked = words
            marked[i] = " <w>\(word)</w> "
            // delete_spaces_before_punc: only its "~" -> "-" changes the tokens
            let joined = marked.joined(separator: " ").replacingOccurrences(of: "~", with: "-")
            for _ in variants { texts.append(joined) }
        }
        if positions.isEmpty { return words }
        let chosen = counts.allSatisfy({ $0 % 2 == 0 }) ? try pairs(texts, hypotheses) : try grouped(texts, hypotheses)
        for (k, position) in positions.enumerated() where k < chosen.count { words[position] = chosen[k] }
        return words
    }

    /// classify's batch: all pairs at once, then each two hypotheses in a row compared (its softmax spans the whole
    /// batch, so the larger logit of "true" wins).
    private func pairs(_ texts: [String], _ hypotheses: [String]) throws -> [String] {
        let rows = texts.indices.map { pair(texts[$0], hypotheses[$0]) }
        let (ids, mask) = padded(rows)
        let logits = try models.omograph(ids, mask)
        return (0..<(hypotheses.count / 2)).map { p in
            let a = logits[2 * p][1]
            let b = logits[2 * p + 1][1]
            return b > a ? hypotheses[2 * p + 1] : hypotheses[2 * p]
        }
    }

    /// classify one by one: the hypotheses grouped by their word, each pair (group's first text, hypothesis) alone.
    private func grouped(_ texts: [String], _ hypotheses: [String]) throws -> [String] {
        var out: [String] = []
        var start = 0
        for group in RuAccentText.groupWords(hypotheses) {
            let text = texts[start]
            start += group.count
            var best = -1.0
            var pick = group[0]
            for h in group {
                let row = pair(text, h)
                let logits = try models.omograph([row], [[Int64](repeating: 1, count: row.count)])[0]
                let p = RuAccentText.softmax(logits)[1]
                if p > best { best = p; pick = h }
            }
            out.append(pick)
        }
        return out
    }

    private func pair(_ text: String, _ hypothesis: String) -> [Int64] {
        let v = dictionary.omographVocab
        let ids = [v.cls] + v.encode(text).map(\.id) + [v.sep] + v.encode(hypothesis).map(\.id) + [v.sep]
        return ids.prefix(Self.MAX_LENGTH).map { Int64($0) }
    }

    private func padded(_ rows: [[Int64]]) -> ([[Int64]], [[Int64]]) {
        let n = rows.map(\.count).max() ?? 0
        let ids = rows.map { $0 + [Int64](repeating: 0, count: n - $0.count) }
        let mask = rows.map { [Int64](repeating: 1, count: $0.count) + [Int64](repeating: 0, count: n - $0.count) }
        return (ids, mask)
    }

    private func stress(_ words: [String]) throws -> [String] {
        var words = words
        for (i, word) in words.enumerated() {
            if word.contains("+") { continue }
            let lower = word.lowercased()
            // RUAccent lays its letters (о: +о) over the dictionary
            let known = Self.LETTERS[lower] ?? dictionary.accents[lower] ?? lower
            words[i] = known == lower && !RuAccentText.hasPunctuation(lower) && RuAccentText.vowels(lower) > 1
                ? try putAccent(word) : RuAccentText.copyPluses(word, known)
        }
        return words
    }

    /// The character model's stress of a word missing from the dictionary.
    private func putAccent(_ word: String) throws -> String {
        let lower = word.lowercased()
        let unk = dictionary.charVocab["[unk]"] ?? 1
        let ids = [Int64(dictionary.charVocab["[bos]"] ?? 2)] + lower.unicodeScalars.map { Int64(dictionary.charVocab[String($0)] ?? unk) }
            + [Int64(dictionary.charVocab["[eos]"] ?? 3)]
        let logits = try models.accent(ids)
        var text = word.unicodeScalars.map { String($0) }
        for i in logits.indices {
            let scores = RuAccentText.softmax(logits[i])
            var label = 0
            for k in scores.indices where scores[k] > scores[label] { label = k }
            if label != 1 || scores[label] < 0.55 { continue }
            // RUAccent marks text[i - 1]: the bos position (i = 0) marks the last letter, the eos one nothing
            let at = i == 0 ? text.count - 1 : i - 1
            if text.indices.contains(at) { text[at] = "+" + text[at] }
        }
        return text.joined()
    }

    private static let YO_LABELS = ["NO_YO", "PUNCT", "YO"]
    private static let LETTERS = ["о": "+о"]
    private static let MAX_LENGTH = 512

    struct Failure: Error, CustomStringConvertible { let description: String }

    /// The files under dir (Resources/shared/tts_ruaccent.json keeps RUAccent's own layout).
    static func dictionary(_ dir: URL) throws -> Dictionary {
        func gz(_ name: String) throws -> [String: Any] {
            let data = try Gzip.inflate(Data(contentsOf: dir.appendingPathComponent("dictionary/\(name)")))
            var reader = FlatJson(data)
            return try reader.read()
        }
        func strings(_ name: String) throws -> [String: String] { try gz(name).compactMapValues { $0 as? String } }
        var omographs = try gz("omographs.json.gz").compactMapValues { $0 as? [String] }
        omographs["коса"] = ["к+оса", "кос+а"]   // RUAccent adds it after loading
        let charLines = try WordPiece.lines(dir.appendingPathComponent("nn/nn_accent/vocab.txt"))
        var charVocab: [String: Int] = [:]
        for (i, line) in charLines.enumerated() { charVocab[line] = i }
        return Dictionary(accents: try strings("accents_nn.json.gz"), omographs: omographs, yoWords: try strings("yo_words.json.gz"),
                          yoHomographs: try strings("yo_homographs.json.gz"),
                          omographVocab: try WordPiece.load(dir.appendingPathComponent("nn/nn_omograph/tiny2.1/vocab.txt"), added: ["<w>", "</w>"]),
                          yoVocab: try WordPiece.load(dir.appendingPathComponent("nn/nn_yo_homograph_resolver/vocab.txt")),
                          charVocab: charVocab)
    }
}

/// RUAccent's text handling, pure. Strings by code point (Kotlin's chars: all of it is in the BMP).
enum RuAccentText {
    /// stress.py's WORD: a Russian word with its "+" marks.
    static let WORD = re("[А-Яа-яЁё+]+")
    private static let SENTENCE_START = re(#"(^|[.!?…]\s+|\n)([\s«"'(\[—–-]*)([А-ЯЁ][а-яё]+)"#)
    private static let VOWELS = Set("аеёиоуыэюяАЕЁИОУЫЭЮЯ".unicodeScalars)
    private static let PUNCTUATION = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".unicodeScalars)
    private static let KEPT = Set("—.,!?:;'(){}[]«»„“”-".unicodeScalars)

    private static func string<S: Sequence>(_ scalars: S) -> String where S.Element == Unicode.Scalar {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// stress.py lower_sentence_starts: RUAccent finds a homograph in its lower case dictionary only as written, so
    /// the first word of a sentence goes lower case (not the whole text: the dictionary has names).
    static func lowerSentenceStarts(_ text: String) -> String {
        SENTENCE_START.replace(text) { m in m.group(1) + m.group(2) + m.group(3).lowercased() }
    }

    private static func latinOrRussian(_ v: UInt32) -> Bool {
        (0x61...0x7A).contains(v) || (0x41...0x5A).contains(v) || (0x30...0x39).contains(v) ||
            (0x430...0x44F).contains(v) || (0x410...0x42F).contains(v) || v == 0x451 || v == 0x401
    }

    /// RUAccent drops every character but Latin and Russian letters, digits, spaces and some punctuation.
    static func normalize(_ text: String) -> String {
        string(text.unicodeScalars.filter { latinOrRussian($0.value) || space($0) || KEPT.contains($0) })
    }

    /// Python's \s as the phone app takes it: Java's isWhitespace or isSpaceChar.
    static func space(_ c: Unicode.Scalar) -> Bool {
        let v = c.value
        if (9...13).contains(v) || (0x1C...0x1F).contains(v) { return true }
        switch c.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    /// RUAccent's \w after normalize.
    private static func word(_ c: Unicode.Scalar) -> Bool { latinOrRussian(c.value) || c == "_" }

    private static func upper(_ c: Unicode.Scalar) -> Bool { c.properties.isUppercase }

    /// split_by_words: the words (runs of letters and digits, runs of other non-space characters) and the text between
    /// them (one more than the words; " - " is a "~" word, as RUAccent writes it).
    static func words(_ sentence: String) -> ([String], [String]) {
        let s = Array(sentence.replacingOccurrences(of: " - ", with: " ~ ").unicodeScalars)
        var words: [String] = []
        var between: [String] = []
        var last = 0
        var i = 0
        while i < s.count {
            let c = s[i]
            if space(c) { i += 1; continue }
            let start = i
            if word(c) { while i < s.count && word(s[i]) { i += 1 } }
            else { while i < s.count && !word(s[i]) && !space(s[i]) { i += 1 } }
            between.append(string(s[last..<start]))
            words.append(string(s[start..<i]))
            last = i
        }
        between.append(string(s[last...]))
        return (words, between)
    }

    /// RUAccent splits its text into sentences by razdel; a simpler split here, which only changes the context the
    /// models see: after . ! ? … (and closing quotes or brackets) followed by a space and no lower case letter, not
    /// after a single capital (initials) or a common abbreviation.
    static func sentences(_ text: String) -> [String] {
        let t = Array(text.unicodeScalars)
        let ends = Set(".!?…".unicodeScalars), closing = Set(".!?…»”)]\"'".unicodeScalars), joining = Set(",;:—-–".unicodeScalars)
        var out: [String] = []
        var start = 0
        var i = 0
        while i < t.count {
            if !ends.contains(t[i]) { i += 1; continue }
            var end = i + 1
            while end < t.count && closing.contains(t[end]) { end += 1 }
            var next = end
            while next < t.count && space(t[next]) { next += 1 }
            if next == end || next >= t.count { i = end; continue }
            let following = t[next]
            var b = i
            while b > start && word(t[b - 1]) { b -= 1 }
            let before = Array(t[b..<i])
            let join = following.properties.isLowercase || joining.contains(following) ||
                (t[i] == "." && ((before.count == 1 && upper(before[0])) || ABBREVIATIONS.contains(string(before).lowercased())))
            if !join {
                out.append(string(t[start..<next]))
                start = next
            }
            i = end
        }
        if start < t.count { out.append(string(t[start...])) }
        return out
    }

    private static let ABBREVIATIONS: Set<String> = ["т", "е", "д", "п", "др", "г", "гг", "ул", "см", "им", "тел", "стр", "св", "тыс",
        "млн", "млрд", "руб", "коп", "мин", "сек", "проф", "акад", "зам", "зав", "ред", "англ", "рус", "лат", "кв", "км"]

    /// Kotlin's uppercaseChar / lowercaseChar: one character to one (ß stays ß).
    private static func cased(_ c: Unicode.Scalar, upper: Bool) -> Unicode.Scalar {
        let s = upper ? String(c).uppercased() : String(c).lowercased()
        return s.unicodeScalars.count == 1 ? s.unicodeScalars.first! : c
    }

    static func fixCapital(_ source: String, _ target: String) -> String {
        let s = Array(source.unicodeScalars), t = Array(target.unicodeScalars)
        if s.count != t.count { return target }
        return string(t.indices.map { cased(t[$0], upper: upper(s[$0])) })
    }

    static func vowels(_ text: String) -> Int { text.unicodeScalars.filter { VOWELS.contains($0) }.count }

    static func hasPunctuation(_ text: String) -> Bool { text.unicodeScalars.contains { PUNCTUATION.contains($0) } }

    /// _process_accent's copy of the dictionary's "+" marks into the word, literally (for one mark: before the same
    /// letter; RUAccent's loop shifts later marks).
    static func copyPluses(_ word: String, _ stressed: String) -> String {
        let letters = word.unicodeScalars.map { String($0) }
        var fixed = letters
        var j = 0
        for (index, c) in stressed.unicodeScalars.enumerated() where c == "+" {
            fixed = Array(fixed.prefix(index + j)) + ["+"] + Array(letters.dropFirst(index))
            j += 1
        }
        return fixed.joined()
    }

    /// RUAccent's group_words: hypotheses of one word in a row, long runs cut in pairs (or threes for some words).
    static func groupWords(_ words: [String]) -> [[String]] {
        guard let first = words.first else { return [] }
        var result: [[String]] = []
        var group = [first]
        var base = first.replacingOccurrences(of: "+", with: "")
        func chunked(_ list: [String], _ n: Int) -> [[String]] {
            stride(from: 0, to: list.count, by: n).map { Array(list[$0..<min($0 + n, list.count)]) }
        }
        func flush() {
            if SPECIAL.contains(base) && group.count > 3 { result += chunked(group, 3) }
            else if group.count > 3 && group.count % 2 == 0 { result += chunked(group, 2) }
            else { result.append(group) }
        }
        for word in words.dropFirst() {
            let b = word.replacingOccurrences(of: "+", with: "")
            if b == base { group.append(word) } else { flush(); group = [word]; base = b }
        }
        flush()
        return result
    }

    private static let SPECIAL: Set<String> = ["балчуга", "вертела", "волоки", "волоку", "воронью", "выбродите", "вывозите", "выносите",
        "выноситесь", "выходите", "железы", "начала", "округа", "перепела", "развитая", "развитого", "развитое", "развитой",
        "развитом", "развитому", "развитою", "развитую", "развитые", "развитым", "развитыми", "развитых", "сторожа",
        "сторожи", "сторожу", "удало", "начался", "началась", "началось", "бутиках", "ожила", "создало", "коротки",
        "проклята", "роженица", "роженицы", "рожениц", "роженице", "роженицам", "роженицу", "роженицей", "роженицею",
        "роженицами", "роженицах", "пристава", "приставов", "приставам", "приставами", "приставах", "пережитое",
        "пережитого", "пережитые", "пережитых", "пережитому", "пережитым", "пережитыми", "пережитом", "нипоняла"]

    static func softmax(_ logits: [Float]) -> [Double] {
        guard let max = logits.max() else { return [] }
        let e = logits.map { exp(Double($0) - Double(max)) }
        let sum = e.reduce(0, +)
        return e.map { $0 / sum }
    }

    private static func plain(_ word: String) -> String {
        word.replacingOccurrences(of: "+", with: "").lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    /// stress.py merge_accents: RUAccent's "+" (and ё) put into the original text word by word, the words aligned by
    /// their letters as difflib aligns them; a word with its own "+" is kept.
    static func merge(_ original: String, _ accented: String) -> String {
        let source = WORD.all(original)
        let target = WORD.all(accented).map(\.value)
        var replace: [Int: String] = [:]
        for (i, j, size) in matchingBlocks(source.map { plain($0.value) }, target.map(plain)) {
            for k in 0..<size { replace[i + k] = target[j + k] }
        }
        let ns = original as NSString
        var out = ""
        var last = 0
        for (i, m) in source.enumerated() {
            var word = m.value
            if let new = replace[i], !word.contains("+") { word = withCase(word, new) }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + word
            last = NSMaxRange(m.range)
        }
        return out + ns.substring(from: last)
    }

    private static func withCase(_ word: String, _ accented: String) -> String {
        let w = Array(word.unicodeScalars)
        var out = String.UnicodeScalarView()
        var k = 0
        for c in accented.unicodeScalars {
            if c == "+" { out.append(c); continue }
            let o = k < w.count ? w[k] : c
            k += 1
            out.append(cased(c, upper: upper(o)))
        }
        return String(out)
    }

    /// difflib.SequenceMatcher(None, a, b, autojunk=False).get_matching_blocks() without the final sentinel.
    static func matchingBlocks(_ a: [String], _ b: [String]) -> [(Int, Int, Int)] {
        var b2j: [String: [Int]] = [:]
        for (j, x) in b.enumerated() { b2j[x, default: []].append(j) }
        var blocks: [(Int, Int, Int)] = []
        var queue: [(Int, Int, Int, Int)] = [(0, a.count, 0, b.count)]
        while let (alo, ahi, blo, bhi) = queue.popLast() {
            var bi = alo, bj = blo, best = 0
            var lengths: [Int: Int] = [:]
            for i in alo..<ahi {
                var next: [Int: Int] = [:]
                for j in b2j[a[i]] ?? [] {
                    if j < blo { continue }
                    if j >= bhi { break }
                    let k = (lengths[j - 1] ?? 0) + 1
                    next[j] = k
                    if k > best { bi = i - k + 1; bj = j - k + 1; best = k }
                }
                lengths = next
            }
            if best > 0 {
                blocks.append((bi, bj, best))
                if alo < bi && blo < bj { queue.append((alo, bi, blo, bj)) }
                if bi + best < ahi && bj + best < bhi { queue.append((bi + best, ahi, bj + best, bhi)) }
            }
        }
        return blocks.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
    }

    /// "+" before a Russian vowel -> the vowel and U+0301, the stress mark espeak-ng reads in Russian text. ё needs
    /// none; a "+" elsewhere ("2+2") stays.
    static func acute(_ text: String) -> String {
        let t = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < t.count {
            let c = t[i]
            if c == "+", i + 1 < t.count, VOWELS.contains(t[i + 1]) {
                out.append(t[i + 1])
                if t[i + 1] != "ё" && t[i + 1] != "Ё" { out.append("\u{0301}") }
                i += 2
                continue
            }
            out.append(c)
            i += 1
        }
        return String(out)
    }
}

/// Exact text as a dictionary key: Swift's String compares canonically equivalent texts as equal (й and и + ̆),
/// Kotlin's and Hugging Face's vocabularies keep them apart.
struct ExactKey: Hashable {
    let scalars: [UInt32]
    init(_ text: String) { scalars = text.unicodeScalars.map(\.value) }
    init<S: Sequence>(scalars: S) where S.Element == Unicode.Scalar { self.scalars = scalars.map(\.value) }
}

/// A BERT WordPiece tokenizer as Hugging Face's BertNormalizer (clean_text, Chinese characters spaced, no lower case,
/// no accent stripping), BertPreTokenizer and WordPiece ("##", 100 characters a word) run it. added: tokens found in
/// the raw text first (RUAccent's <w> and </w>), their ids after the vocabulary's.
final class WordPiece {
    struct Token { let id: Int; let subword: Bool }

    private let vocab: [ExactKey: Int]
    private let added: [(String, Int)]
    let cls: Int
    let sep: Int
    private let unk: Int

    init(_ vocab: [ExactKey: Int], added: [(String, Int)] = []) {
        self.vocab = vocab
        self.added = added
        cls = vocab[ExactKey("[CLS]")] ?? 0
        sep = vocab[ExactKey("[SEP]")] ?? 0
        unk = vocab[ExactKey("[UNK]")] ?? 0
    }

    func encode(_ text: String) -> [Token] {
        var out: [Token] = []
        var rest = text as NSString
        while rest.length > 0 {
            var hit: (location: Int, key: String, id: Int)?
            for (key, id) in added {
                let r = rest.range(of: key, options: .literal)
                if r.location == NSNotFound { continue }
                if hit == nil || r.location < hit!.location || (r.location == hit!.location && key.utf16.count > hit!.key.utf16.count) {
                    hit = (r.location, key, id)
                }
            }
            guard let found = hit else { plain(rest as String, &out); break }
            plain(rest.substring(to: found.location), &out)
            out.append(Token(id: found.id, subword: false))
            rest = rest.substring(from: found.location + (found.key as NSString).length) as NSString
        }
        return out
    }

    private func plain(_ text: String, _ out: inout [Token]) {
        for word in preTokens(normalize(text)) { pieces(word, &out) }
    }

    private func normalize(_ text: String) -> [Unicode.Scalar] {
        var s: [Unicode.Scalar] = []
        s.reserveCapacity(text.unicodeScalars.count)
        for c in text.unicodeScalars {
            if c.value == 0 || c.value == 0xFFFD || control(c) { continue }
            if whitespace(c) { s.append(" ") }
            else if chinese(c.value) { s.append(" "); s.append(c); s.append(" ") }
            else { s.append(c) }
        }
        return s
    }

    private func control(_ c: Unicode.Scalar) -> Bool {
        if c == "\t" || c == "\n" || c == "\r" { return false }
        if c.value > 0xFFFF { return true }   // Kotlin's two surrogate chars, each dropped
        switch c.properties.generalCategory {
        case .control, .format, .unassigned, .privateUse, .surrogate: return true
        default: return false
        }
    }

    private func whitespace(_ c: Unicode.Scalar) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == "\r" || c.properties.generalCategory == .spaceSeparator
    }

    private func chinese(_ cp: UInt32) -> Bool {
        (0x4E00...0x9FFF).contains(cp) || (0x3400...0x4DBF).contains(cp) || (0xF900...0xFAFF).contains(cp) ||
            (0x20000...0x2A6DF).contains(cp) || (0x2A700...0x2B73F).contains(cp) || (0x2B740...0x2B81F).contains(cp) ||
            (0x2B920...0x2CEAF).contains(cp) || (0x2F800...0x2FA1F).contains(cp)
    }

    private func punctuation(_ c: Unicode.Scalar) -> Bool {
        let v = c.value
        if (33...47).contains(v) || (58...64).contains(v) || (91...96).contains(v) || (123...126).contains(v) { return true }
        switch c.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
             .finalPunctuation, .otherPunctuation: return true
        default: return false
        }
    }

    private func preTokens(_ text: [Unicode.Scalar]) -> [[Unicode.Scalar]] {
        var out: [[Unicode.Scalar]] = []
        var word: [Unicode.Scalar] = []
        for c in text {
            if RuAccentText.space(c) { if !word.isEmpty { out.append(word); word = [] } }
            else if punctuation(c) { if !word.isEmpty { out.append(word); word = [] }; out.append([c]) }
            else { word.append(c) }
        }
        if !word.isEmpty { out.append(word) }
        return out
    }

    private static let HASHES: [Unicode.Scalar] = ["#", "#"]

    private func pieces(_ word: [Unicode.Scalar], _ out: inout [Token]) {
        if word.count > 100 { out.append(Token(id: unk, subword: false)); return }
        var found: [Token] = []
        var start = 0
        while start < word.count {
            var end = word.count
            var id: Int?
            while start < end {
                let piece = ExactKey(scalars: (start > 0 ? Self.HASHES : []) + word[start..<end])
                id = vocab[piece]
                if id != nil { break }
                end -= 1
            }
            guard let got = id else { out.append(Token(id: unk, subword: false)); return }
            found.append(Token(id: got, subword: start > 0))
            start = end
        }
        out += found
    }

    /// A file's lines as Kotlin's readLines gives them (\n, \r\n or \r; no empty last line after the final break).
    static func lines(_ file: URL) throws -> [String] {
        let text = try String(contentsOf: file, encoding: .utf8)
        var out: [String] = []
        text.enumerateLines { line, _ in out.append(line) }
        return out
    }

    static func load(_ file: URL, added: [String] = []) throws -> WordPiece {
        var vocab: [ExactKey: Int] = [:]
        for (i, line) in try lines(file).enumerated() { vocab[ExactKey(line)] = i }
        let size = vocab.count
        return WordPiece(vocab, added: added.enumerated().map { ($0.element, size + $0.offset) })
    }
}

/// A reader of RUAccent's dictionaries: one JSON object whose values are strings or lists of strings (110 000 entries
/// read in one pass over the UTF-8 bytes).
private struct FlatJson {
    private let s: [UInt8]
    private var i = 0

    init(_ data: Data) { s = [UInt8](data) }

    struct Failure: Error, CustomStringConvertible { let description: String }

    mutating func read() throws -> [String: Any] {
        var map: [String: Any] = [:]
        map.reserveCapacity(1 << 17)
        try expect(UInt8(ascii: "{"))
        if try peek() == UInt8(ascii: "}") { return map }
        while true {
            let key = try string()
            try expect(UInt8(ascii: ":"))
            map[key] = try peek() == UInt8(ascii: "[") ? try list() : try string()
            if try next() == UInt8(ascii: "}") { return map }
        }
    }

    private mutating func list() throws -> [String] {
        try expect(UInt8(ascii: "["))
        var out: [String] = []
        if try peek() == UInt8(ascii: "]") { i += 1; return out }
        while true {
            out.append(try string())
            if try next() == UInt8(ascii: "]") { return out }
        }
    }

    private mutating func string() throws -> String {
        try expect(UInt8(ascii: "\""))
        var out: [UInt8] = []
        var units: [UInt16] = []   // \u escapes, a surrogate pair kept together
        func flushUnits() {
            if units.isEmpty { return }
            out += Array(String(decoding: units, as: UTF16.self).utf8)
            units.removeAll()
        }
        while true {
            guard i < s.count else { throw Failure(description: "dictionary: unexpected end") }
            let c = s[i]
            i += 1
            if c == UInt8(ascii: "\"") { flushUnits(); return String(decoding: out, as: UTF8.self) }
            if c == UInt8(ascii: "\\") {
                let e = s[i]
                i += 1
                if e == UInt8(ascii: "u") {
                    let hex = String(decoding: s[i..<(i + 4)], as: UTF8.self)
                    units.append(UInt16(hex, radix: 16) ?? 0xFFFD)
                    i += 4
                    continue
                }
                flushUnits()
                switch e {
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                default: out.append(e)
                }
                continue
            }
            flushUnits()
            out.append(c)
        }
    }

    private mutating func peek() throws -> UInt8 {
        while i < s.count, [0x20, 0x09, 0x0A, 0x0D].contains(s[i]) { i += 1 }
        guard i < s.count else { throw Failure(description: "dictionary: unexpected end") }
        return s[i]
    }

    private mutating func next() throws -> UInt8 { let c = try peek(); i += 1; return c }

    private mutating func expect(_ c: UInt8) throws {
        guard try next() == c else { throw Failure(description: "dictionary: '\(Character(Unicode.Scalar(c)))' expected at \(i)") }
    }
}

/// gzip without zlib's header file: the member's header skipped, its raw DEFLATE inflated by Foundation.
enum Gzip {
    static func inflate(_ data: Data) throws -> Data {
        let b = [UInt8](data)
        guard b.count > 18, b[0] == 0x1F, b[1] == 0x8B, b[2] == 8 else { throw RuAccent.Failure(description: "not a gzip file") }
        let flags = b[3]
        var at = 10
        if flags & 4 != 0 { at += 2 + Int(b[at]) + Int(b[at + 1]) << 8 }          // FEXTRA
        if flags & 8 != 0 { while at < b.count && b[at] != 0 { at += 1 }; at += 1 }  // FNAME
        if flags & 16 != 0 { while at < b.count && b[at] != 0 { at += 1 }; at += 1 } // FCOMMENT
        if flags & 2 != 0 { at += 2 }                                                // FHCRC
        let deflated = Data(b[at..<(b.count - 8)])
        return try (deflated as NSData).decompressed(using: .zlib) as Data
    }
}

/// RUAccent's three ONNX models on the CPU (ONNX Runtime; they are small: 0.8, 14 and 42 MB).
final class OnnxAccentModels: RuAccentModels {
    private let accentNet: OrtNet
    private let omographNet: OrtNet
    private let yoNet: OrtNet

    init(_ dir: URL) throws {
        accentNet = try OrtNet(dir.appendingPathComponent("nn/nn_accent/model.onnx"), coreML: false, threads: 2)
        omographNet = try OrtNet(dir.appendingPathComponent("nn/nn_omograph/tiny2.1/model.onnx"), coreML: false, threads: 2)
        yoNet = try OrtNet(dir.appendingPathComponent("nn/nn_yo_homograph_resolver/model.onnx"), coreML: false, threads: 2)
    }

    /// The first output as rows of its last dimension.
    private func run(_ net: OrtNet, _ ids: [[Int64]], _ mask: [[Int64]]) throws -> [[Float]] {
        let shape: [Int64] = [Int64(ids.count), Int64(ids.first?.count ?? 0)]
        var given: [String: OrtNet.Tensor] = [:]
        for name in net.inputs {
            switch name {
            case "input_ids": given[name] = OrtNet.Tensor(value: .int64(ids.flatMap { $0 }), shape: shape)
            case "attention_mask": given[name] = OrtNet.Tensor(value: .int64(mask.flatMap { $0 }), shape: shape)
            default: given[name] = OrtNet.Tensor(value: .int64([Int64](repeating: 0, count: ids.count * Int(shape[1]))), shape: shape)
            }
        }
        guard let out = try net.run(given, outputs: [net.outputs[0]])[net.outputs[0]], let width = out.shape.last, width > 0 else { return [] }
        let values = out.floats
        let w = Int(width)
        return stride(from: 0, to: values.count, by: w).map { Array(values[$0..<min($0 + w, values.count)]) }
    }

    private func ones(_ ids: [Int64]) -> [[Int64]] { [[Int64](repeating: 1, count: ids.count)] }

    func accent(_ ids: [Int64]) throws -> [[Float]] { try run(accentNet, [ids], ones(ids)) }
    func yo(_ ids: [Int64]) throws -> [[Float]] { try run(yoNet, [ids], ones(ids)) }
    func omograph(_ ids: [[Int64]], _ mask: [[Int64]]) throws -> [[Float]] { try run(omographNet, ids, mask) }
}
