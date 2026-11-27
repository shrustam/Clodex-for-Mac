import Foundation

/// The model of a language pack: one word's character ids in, the best symbol id at each output step out
/// (DeepPhonemizer forward transformer, CTC; OrtG2pModel runs it).
protocol G2pModel: AnyObject {
    func best(_ ids: [Int64]) throws -> [Int]
}

/// Own G2P instead of espeak-ng (GPL): words to the espeak phonemes the Piper voices are trained on. A copy of the phone app's
/// G2p.kt (the phone app/g2p), itself a copy of the reference server's g2p.py (its tests/g2p_golden_*.tsv is the shared check):
/// change them together.
///
/// A language pack is a folder <lang>/:
///   pack.json      {"lang", "version", "source", "license", "attribution"}
///   model.json     the model's symbols;  model.onnx  int8, one word at a time
///   lexicon.tsv    word<TAB>phonemes: only the words the model gets wrong or decides by a thin margin
///   context.json   frequent words whose form depends on the next word's class ({"word": {"V": .., "*": ..}})
///   endings.json   [[end, new, class, ...]]: a word's end before the next word's first phoneme class (English)
///   pairs.json     word pairs espeak says as one word ({"in the": {"V": .., "*": ..}}, by the class after the pair)
/// A word is looked up in context.json, then lexicon.tsv, else the model says it. Russian words come with '+'
/// before the stressed vowel (RUAccent), as the Russian model was trained.
///
/// Strings are handled by code point (Kotlin's chars: every letter and phoneme here is in the BMP), never by Swift's
/// Characters, which glue combining marks to the letter before them.
final class G2pPack {
    let info: [String: Any]
    let lang: String
    private let repeats: Int
    private let start: Int64
    private let end: Int64
    private let chars: [Unicode.Scalar: Int64]
    private let symbols: [Int: String]
    private let special: Set<String>
    private let net: G2pModel
    private var lexicon: [String: String] = [:]
    private let context: [String: [String: String]]
    private let endings: [(String, String, String)]
    let pairs: [String: [String: String]]
    private var cache: [String: String] = [:]
    private let lock = NSLock()

    struct Failure: Error, CustomStringConvertible { let description: String }

    init(_ folder: URL, model: (URL) throws -> G2pModel) throws {
        func json(_ name: String) throws -> Any {
            try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name)))
        }
        guard let info = try json("pack.json") as? [String: Any], let lang = info["lang"] as? String else {
            throw Failure(description: "\(folder.lastPathComponent): no pack.json")
        }
        self.info = info
        self.lang = lang
        guard let cfg = try json("model.json") as? [String: Any] else { throw Failure(description: "\(lang): bad model.json") }
        repeats = (cfg["char_repeats"] as? NSNumber)?.intValue ?? 1
        start = (cfg["start"] as? NSNumber)?.int64Value ?? 0
        end = (cfg["end"] as? NSNumber)?.int64Value ?? 0
        var chars: [Unicode.Scalar: Int64] = [:]
        for (k, v) in cfg["text"] as? [String: Any] ?? [:] where k.utf16.count == 1 {
            if let c = k.unicodeScalars.first, let id = v as? NSNumber { chars[c] = id.int64Value }
        }
        self.chars = chars
        var symbols: [Int: String] = [:]
        for (k, v) in cfg["phonemes"] as? [String: Any] ?? [:] { if let i = Int(k), let s = v as? String { symbols[i] = s } }
        self.symbols = symbols
        special = Set(cfg["special"] as? [String] ?? [])
        net = try model(folder.appendingPathComponent("model.onnx"))
        let text = try String(contentsOf: folder.appendingPathComponent("lexicon.tsv"), encoding: .utf8)
        var lexicon: [String: String] = [:]
        lexicon.reserveCapacity(200_000)
        text.enumerateLines { line, _ in
            if let tab = line.firstIndex(of: "\t") {
                let word = String(line[..<tab])
                if !word.isEmpty { lexicon[word] = String(line[line.index(after: tab)...]) }
            } else if !line.isEmpty { lexicon[line] = "" }
        }
        self.lexicon = lexicon
        func table(_ name: String) throws -> [String: [String: String]] {
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) else { return [:] }
            return (try json(name) as? [String: [String: String]]) ?? [:]
        }
        context = try table("context.json")
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("endings.json").path),
           let list = try json("endings.json") as? [[Any]] {
            endings = list.compactMap { e in
                guard e.count >= 3, let end = e[0] as? String, let new = e[1] as? String, let cls = e[2] as? String else { return nil }
                return (end, new, cls)
            }
        } else {
            endings = []
        }
        pairs = try table("pairs.json")
    }

    var hasEndings: Bool { !endings.isEmpty }

    func model(_ word: String) throws -> String {
        var ids: [Int64] = [start]
        for c in word.unicodeScalars { if let id = chars[c] { for _ in 0..<repeats { ids.append(id) } } }
        ids.append(end)
        let best = try net.best(ids)
        var out = ""
        var prev = -1
        for i in best {
            // CTC: collapse repeats, then drop the blank (0)
            if i != prev && i != 0, let s = symbols[i], !special.contains(s) { out += s }
            prev = i
        }
        return out
    }

    /// The word said on its own.
    func alone(_ word: String) throws -> String {
        let key = word.lowercased()
        if let hit = lock.withLock({ cache[key] }) { return hit }
        var said = try lexicon[key] ?? model(lang == "ru" ? Self.ruStressed(key) : key)
        if lang == "ru" { said = Self.ruSoft(key, said) }
        lock.withLock {
            if cache.count >= Self.CACHE { cache.removeAll() }
            cache[key] = said
        }
        return said
    }

    /// The context class a word gives the word before it.
    func wordClass(_ word: String?) -> String {
        guard let word else { return "#" }
        let first = word.replacingOccurrences(of: "+", with: "").unicodeScalars.first.map { String($0).lowercased() } ?? ""
        if Spelling.spelled(word, lang) {  // by its first letter's sound: an MCP (ˈɛm), в МВД (эм)
            if lang == "ru" { return first.unicodeScalars.first.map { Spelling.RU_SPELL_VOWEL.contains($0) } == true ? "V" : Self.RU_CLASS[first] ?? "S" }
            return Self.phonemeClass(Spelling.spell(word, "en"))
        }
        if lang == "ru" { return Self.RU_CLASS[first] ?? "S" }
        return first.unicodeScalars.first.map { Self.EN_VOWELS.unicodeScalars.contains($0) } == true ? "V" : "C"
    }

    /// The word before nextWord (nil: the clause ends).
    func inContext(_ word: String, _ nextWord: String?, _ nextPhonemes: String?) throws -> String {
        if let entry = context[word.lowercased()], !entry.isEmpty {
            let said = Self.pick(entry, wordClass(nextWord))
            return lang == "ru" ? Self.ruSoft(word.lowercased(), said) : said  // день: dʲˈen before a consonant
        }
        let said = try alone(word)
        if !endings.isEmpty {
            let k = Self.phonemeClass(nextPhonemes)
            let s = Array(said.unicodeScalars)
            for (ending, new, cls) in endings where cls == k {
                let e = Array(ending.unicodeScalars)
                if s.count >= e.count && Array(s.suffix(e.count)) == e {
                    return String(String.UnicodeScalarView(s.dropLast(e.count))) + new
                }
            }
        }
        return said
    }

    static let CACHE = 20_000
    // next word's class by its first letter (context.json keys); "#": no next word in the clause
    private static let RU_CLASS: [String: String] = {
        var out: [String: String] = [:]
        for c in "аеёиоуыэюя".unicodeScalars { out[String(c)] = "V" }
        for c in "лмнрй".unicodeScalars { out[String(c)] = "S" }
        for c in "бвгджз".unicodeScalars { out[String(c)] = "D" }
        for c in "пфктшсхцчщ".unicodeScalars { out[String(c)] = "T" }
        return out
    }()
    private static let EN_VOWELS = "aeiou"
    static let IPA_VOWELS = Set("aeiouæɑɐɒɔəɛɜɪʊʌɚᵻøœɨɯɤyʉ".unicodeScalars)
    private static let RU_VOWELS = Set("аеёиоуыэюя".unicodeScalars)

    /// An entry's form for a class; an empty form counts as none (Python's `or`).
    static func pick(_ entry: [String: String], _ cls: String) -> String {
        if let form = entry[cls], !form.isEmpty { return form }
        return entry["*"] ?? ""
    }

    /// The Russian model reads words with RUAccent's '+'. A word of two or more syllables without '+' or ё gets
    /// '+' on its second to last vowel: a guess, but the model says an unstressed long word badly.
    static func ruStressed(_ word: String) -> String {
        let s = Array(word.unicodeScalars)
        if s.contains("+") || s.contains("ё") || s.contains("-") { return word }  // э-э-э, че-то: as the model knows them
        let vowels = s.indices.filter { RU_VOWELS.contains(s[$0]) }
        if vowels.count < 2 { return word }
        let i = vowels[vowels.count - 2]
        return String(String.UnicodeScalarView(s[..<i])) + "+" + String(String.UnicodeScalarView(s[i...]))
    }

    private static let RU_SOFT: [(Unicode.Scalar, Unicode.Scalar)] = [("л", "ɭ"), ("н", "n")]
    private static let RU_CONSONANTS = Set("бвгджзйклмнпрстфхцчшщ".unicodeScalars)
    private static let RU_HARD_R = re(#"rɪ\^?"#)
    private static let RU_FINAL_SOFT = ["вь": "f", "фь": "f", "пь": "p", "бь": "p"]

    /// espeak drops the softness of ль and нь at a word's end and before a consonant (ноль -> nˈoɭ, день -> dʲˈen,
    /// только -> tˈoɭkʌ), the model learned it, and the voices say them hard. ʲ goes back after such a sound: the
    /// k-th л (н) of the word is the k-th ɭ (n) of its phonemes, when their numbers match (else as it is).
    static func ruSoft(_ stressed: String, _ phonemes: String) -> String {
        let word = Array(stressed.replacingOccurrences(of: "+", with: "").unicodeScalars)
        var out = Array(phonemes.unicodeScalars)
        for (letter, sound) in RU_SOFT {
            let at = word.indices.filter { word[$0] == letter }
            let found = out.indices.filter { out[$0] == sound }
            if at.isEmpty || at.count != found.count { continue }
            for k in at.indices.reversed() {
                let i = at[k]
                let j = found[k]
                let soft = i + 1 < word.count && word[i + 1] == "ь" && (i + 2 == word.count || (i + 2 < word.count && RU_CONSONANTS.contains(word[i + 2])))
                if soft && (j + 1 >= out.count || out[j + 1] != "ʲ") { out.insert("ʲ", at: j + 1) }
            }
        }
        var said = String(String.UnicodeScalarView(out))
        // рь is espeak's rɪ^ or rɪ (дверь -> dvʲˈerɪ^, dvʲˈerɪ; горький -> ɡˈorɪ^kʲij): rʲ, when there are as many of each
        let plain = String(String.UnicodeScalarView(word))
        let softR = plain.components(separatedBy: "рь").count - 1
        if softR > 0 && softR == RU_HARD_R.all(said).count { said = RU_HARD_R.replace(said) { _ in "rʲ" } }
        // вь, пь, бь at the end lose their softness (кровь -> krˈof, степь -> sʲtʲˈep, голубь -> ɡʌɭˈup)
        if word.count >= 2, let hard = RU_FINAL_SOFT[String(String.UnicodeScalarView(word.suffix(2)))],
           said.unicodeScalars.last.map(String.init) == hard { said += "ʲ" }
        return said
    }

    static func phonemeClass(_ phonemes: String?) -> String {
        guard let phonemes, !phonemes.isEmpty else { return "#" }
        let first = phonemes.unicodeScalars.first { $0 != "ˈ" && $0 != "ˌ" }
        return first.map { IPA_VOWELS.contains($0) } == true ? "V" : "C"
    }
}

/// One clause: its words, the mark espeak puts after it and whether a sentence ends with it.
struct Clause: Equatable {
    var words: [String]
    var mark: String
    var end: Bool
}

/// Packs by language, loaded on first use from folder(lang) (nil: none for that language). sentences() splits
/// text into sentences and clauses as espeak-ng does for Piper: a clause is its words' phonemes joined by spaces,
/// then its mark; , : ; add a space; . ! ? end a sentence; a dash makes a clause of its own. "..." inside a sentence
/// ends it with a comma and no space (owner 23.11.2026: espeak gave it no mark, so the words around it ran together);
/// the voice says the part with an unfinished tone and pauses after it (PiperVoice, the reference server voices.py). At the
/// end of the text or a sentence it adds nothing.
final class G2p {
    private let folder: (String) -> URL?
    private let model: (URL) throws -> G2pModel
    private var packs: [String: G2pPack] = [:]
    private let lock = NSLock()

    init(folder: @escaping (String) -> URL?, model: @escaping (URL) throws -> G2pModel) {
        self.folder = folder
        self.model = model
    }

    func available(_ lang: String) -> Bool {
        folder(lang).map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("pack.json").path) } ?? false
    }

    /// The language's pack, loaded now if need be (seconds); nil without one or when it does not load.
    func pack(_ lang: String) -> G2pPack? {
        lock.withLock {
            if let pack = packs[lang] { return pack }
            guard available(lang), let dir = folder(lang) else { return nil }
            do {
                let started = Date()
                let pack = try G2pPack(dir, model: model)
                packs[lang] = pack
                Log.info("g2p", "pack loaded", ["lang": lang, "ms": Int(Date().timeIntervalSince(started) * 1000)])
                return pack
            } catch {
                Log.warn("g2p", "pack did not load", ["lang": lang, "error": "\(error)"])
                return nil
            }
        }
    }

    /// Drops the loaded packs (a pack was downloaded again or deleted).
    func forget() { lock.withLock { packs.removeAll() } }

    private func script(_ word: String) -> String { Self.CYRILLIC.has(word) ? "ru" : "en" }

    func clauses(_ text: String) -> [Clause] {
        var out: [Clause] = []
        var words: [String] = []
        var trailing = false  // the last clause's mark is an ellipsis
        for m in Self.TOKEN.all(text) {
            if let w = m.named("word") { words += Spelling.splitScripts(w.replacingOccurrences(of: "’", with: "'")); continue }
            var mark = ""
            var end = false
            var ellipsis = false
            if let s = m.named("end") {
                let first = s.unicodeScalars.first!
                if first == "!" || first == "?" { mark = String(first); end = true }
                else if s.hasPrefix("..") || first == "…" { mark = "…"; end = true; ellipsis = true }
                else { mark = "."; end = true }
            } else if let c = m.named("clause") {
                mark = c
            } else if m.named("dash") != nil {
                // «Привет», — сказал: the dash after a comma (or after a clause without a mark) adds nothing
                if words.isEmpty, let last = out.last, last.mark.isEmpty || Self.CLAUSE_MARKS.contains(last.mark) { continue }
                mark = ";"
            } else if m.named("para") != nil {
                end = true
            }
            if !words.isEmpty {
                out.append(Clause(words: words, mark: mark, end: end))
                trailing = ellipsis
            } else if end && trailing {
                out[out.count - 1].mark = ""  // "... ." ends the sentence: the ellipsis adds nothing
                out[out.count - 1].end = true
                trailing = false
            } else if end, let last = out.last, !last.end {
                out[out.count - 1].end = true  // "…, ." ends the sentence, its mark is not said
            }
            words = []
        }
        if !words.isEmpty { out.append(Clause(words: words, mark: "", end: true)) }
        else if trailing { out[out.count - 1].mark = ""; out[out.count - 1].end = true }  // the text ends with "..."
        return out
    }

    /// One word before nxt (a word of the same language or nil); loud: the sentence is shouted. An English hyphenated
    /// word is said as espeak says it: its parts with no space between (twenty-three -> twˈɛntiθɹˈiː).
    private func word(_ pack: G2pPack, _ word: String, _ nxt: String?, _ loud: Bool) throws -> String {
        let lang = pack.lang
        if Spelling.spelled(word, lang, shouted: loud) { return Spelling.spell(word, lang) }
        if word.contains("-") && (lang == "en" || word.components(separatedBy: "-").contains { Spelling.spelled($0, lang, shouted: loud) }) {
            let parts = word.components(separatedBy: "-").filter { !$0.isEmpty }
            let said = try parts.indices.map { k in try self.word(pack, parts[k], k + 1 < parts.count ? parts[k + 1] : nxt, loud) }
            return said.joined(separator: lang == "en" ? "" : " ")  // ИИ-агент: by parts
        }
        if lang == "en" && !loud {
            if let m = Spelling.PLURAL.first(word), let caps = m.named("caps"), Spelling.spelled(caps, lang) {  // APIs, API's
                return Spelling.spell(caps, lang, plural: true)
            }
            if let m = Spelling.CAPITAL_TAIL.first(word), let head = m.named("head"), let caps = m.named("caps"),
               Spelling.spelled(caps, lang) {  // OpenAI, ChatGPT, macOS; iOS whole
                let plural = !(m.named("s") ?? "").isEmpty
                if head.unicodeScalars.count == 1 { return Spelling.spell(head + caps, lang, plural: plural) }
                return try self.word(pack, head, nil, false) + " " + Spelling.spell(caps, lang, plural: plural)
            }
        }
        let first = nxt?.components(separatedBy: "-")[0] ?? ""
        let nextPhonemes = first.isEmpty || !pack.hasEndings ? nil
            : Spelling.spelled(first, lang) ? Spelling.spell(first, lang) : try pack.alone(first)
        return try pack.inContext(word, nxt, nextPhonemes)
    }

    private func phonemes(_ words: [String], _ lang: String, _ loud: Bool) throws -> String {
        let main = pack(lang)
        var said: [String] = []
        var i = 0
        while i < words.count {
            let w = words[i]
            let script = script(w)
            let pack = script == lang ? main : self.pack(script)
            let nxt = i + 1 < words.count && self.script(words[i + 1]) == script ? words[i + 1] : nil
            guard let pack else { i += 1; continue }
            if let nxt, let pair = pack.pairs["\(w.lowercased()) \(nxt.lowercased())"] {  // espeak says the two words as one (in the -> ɪnðə)
                let after = i + 2 < words.count && self.script(words[i + 2]) == script ? words[i + 2] : nil
                said.append(G2pPack.pick(pair, pack.wordClass(after)))
                i += 2
                continue
            }
            said.append(try word(pack, pack === main ? w : w.replacingOccurrences(of: "+", with: ""), nxt, loud))
            i += 1
        }
        return said.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Phonemes per sentence (lists of NFD code points), as piper's EspeakPhonemizer.phonemize returns them, made
    /// one sentence at a time as they are taken (the first is ready before the rest is read). Russian text comes with
    /// RUAccent's '+'. A word the model fails on (ONNX Runtime) ends the sentences there, logged.
    func sentences(_ text: String, _ lang: String) -> AnySequence<[String]> {
        let clauses = clauses(text)
        return AnySequence { () -> AnyIterator<[String]> in
            var k = 0
            var done = false
            return AnyIterator {
                if done { return nil }
                var current = ""
                // a sentence's capitals are words when it is shouted (Spelling.shouted): all its words first
                func shouted() -> Bool {
                    guard k < clauses.count else { return false }
                    let last = clauses[k...].firstIndex { $0.end } ?? clauses.count - 1
                    return Spelling.shouted(clauses[k...last].flatMap(\.words))
                }
                var loud = shouted()
                while k < clauses.count {
                    let clause = clauses[k]
                    k += 1
                    do {
                        current += try self.phonemes(clause.words, lang, loud) + (clause.mark == "…" ? "," : clause.mark)
                    } catch {
                        Log.warn("g2p", "phonemes failed", ["error": "\(error)"])
                        done = true
                        return nil
                    }
                    if Self.CLAUSE_MARKS.contains(clause.mark) { current += " " }
                    if clause.end, let sentence = Self.codePoints(current) { return sentence }
                    if clause.end { current = ""; loud = shouted() }
                }
                done = true
                return Self.codePoints(current)
            }
        }
    }

    private static func codePoints(_ sentence: String) -> [String]? {
        if sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        return sentence.decomposedStringWithCanonicalMapping.unicodeScalars.map { String($0) }
    }

    private static let CLAUSE_MARKS: Set<String> = [",", ":", ";"]
    private static let CYRILLIC = re("[А-Яа-яЁё]")
    // a token: a word (letters of either script, '+', inner hyphens and apostrophes) or punctuation
    private static let TOKEN = re(#"(?<word>[+A-Za-zА-Яа-яЁё]+(?:['’-][+A-Za-zА-Яа-яЁё]+)*)"# +
        #"|(?<end>[.!?…]+(?![A-Za-zА-Яа-яЁё0-9]))|(?<clause>[,:;])|(?<dash>\s[-–—]\s|[–—])|(?<para>\n\s*\n)"#)
}

/// A language pack's model on the CPU (ONNX Runtime): input "text" [1, n], logits [1, steps, symbols].
final class OrtG2pModel: G2pModel {
    private let net: OrtNet
    private let lock = NSLock()

    init(_ file: URL) throws { net = try OrtNet(file, coreML: false, threads: 1) }

    func best(_ ids: [Int64]) throws -> [Int] {
        let out = try lock.withLock { try net.run(["text": OrtNet.Tensor(value: .int64(ids), shape: [1, Int64(ids.count)])]) }
        guard let logits = out[net.outputs[0]], logits.shape.count == 3, case .float(let values) = logits.value else { return [] }
        let steps = Int(logits.shape[1])
        let width = Int(logits.shape[2])
        return (0..<steps).map { t in
            var best = 0
            var top = values[t * width]
            for k in 1..<width where values[t * width + k] > top { top = values[t * width + k]; best = k }
            return best
        }
    }
}

/// Abbreviations are said by their letters (owner 28.11.2026: "MCP" was "мэкп", "TTS" "титс", "МГУ" "мгу"), as
/// the reference server g2p.py (hg a13d4108e21d) and espeak, whose phonemes the voices learned, did: the model reads lower case
/// words, so a word in capitals lost its sign. A word of two or more capitals (a "+" aside) is spelled when it is
///   - not in SAID_AS_WORDS (НАТО, ООН, NASA, JSON; short common words written in capitals: НЕ, NOT),
///   - and of up to four letters, or longer with fewer than two vowels (ГИБДД, HTTPS); longer ones are words (ЮНЕСКО),
///   - and not in a shouted sentence (ВНИМАНИЕ: НЕ ТРОГАЙ ЭТОТ ФАЙЛ); there only a word without vowels is spelled.
/// Spelled as espeak: every letter's sound, ˌ on every letter but the last (МВД -> ˌɛmvˌɛdˈɛ); English links its
/// letters (API -> ˌeɪpˌiːʲˈaɪ, URL -> jˌuːˌɑːɹɹˈɛl). Also APIs, OpenAI, ChatGPT, macOS, iOS, ИИ-агент (G2p.word).
enum Spelling {
    static let LETTER_SOUNDS: [String: [Unicode.Scalar: String]] = [
        "en": ["a": "ˈeɪ", "b": "bˈiː", "c": "sˈiː", "d": "dˈiː", "e": "ˈiː", "f": "ˈɛf", "g": "dʒˈiː", "h": "ˈeɪtʃ",
               "i": "ˈaɪ", "j": "dʒˈeɪ", "k": "kˈeɪ", "l": "ˈɛl", "m": "ˈɛm", "n": "ˈɛn", "o": "ˈoʊ", "p": "pˈiː",
               "q": "kjˈuː", "r": "ˈɑːɹ", "s": "ˈɛs", "t": "tˈiː", "u": "jˈuː", "v": "vˈiː", "w": "dˈʌbəljˌuː",
               "x": "ˈɛks", "y": "wˈaɪ", "z": "zˈiː"],
        "ru": ["а": "ˈɑ", "б": "bˈɛ", "в": "vˈɛ", "г": "ɡˈɛ", "д": "dˈɛ", "е": "jˈe", "ё": "jˈɵ", "ж": "ʒˈɛ", "з": "zˈɛ",
               "и": "ˈi", "й": "ˈij", "к": "kˈɑ", "л": "ˈɛɭʲ", "м": "ˈɛm", "н": "ˈɛn", "о": "ˈo", "п": "pˈɛ", "р": "ˈɛr",
               "с": "ˈɛs", "т": "tˈɛ", "у": "ˈu", "ф": "ˈɛf", "х": "xˈɑ", "ц": "tsˈɛ", "ч": "tʃʲˈe", "ш": "ʃˈɑ",
               "щ": "ɕˈɑ", "ъ": "", "ы": "ˈy", "ь": "", "э": "ˈɛ", "ю": "ˈju", "я": "ˈja"],
    ]
    static let VOWELS: [String: Set<Unicode.Scalar>] = ["en": Set("aeiouy".unicodeScalars), "ru": Set("аеёиоуыэюя".unicodeScalars)]
    /// Russian letters whose names start with a vowel (эль, эм, эн, эр, эс, эф): the next word's class "V".
    static let RU_SPELL_VOWEL = Set("аеёиоуыэюяйлмнрсф".unicodeScalars)
    // abbreviations said as words, then common words a text writes in capitals for emphasis (НЕ, NOT)
    static let ACRONYM_WORDS: [String: Set<String>] = [
        "en": words("""
            NASA NATO NASDAQ UNICEF LASER RADAR SCUBA AIDS GIF JPEG JSON YAML TOML AJAX REST CRUD RAM ROM SIM PIN
            LAN WAN FIFA UEFA OPEC ISIS SARS MIDI WASM DOS SPAM IKEA LEGO LOL
            """),
        "ru": words("ВУЗ МИД ГОСТ ЦУМ ГУМ МХАТ НАТО ТАСС ОМОН ЗАГС СМИ ООН РАН НИИ ЖЭК ВОЗ ГЭС ТЭЦ ОПЕК ВАК НЭП ГАИ СНИЛС"),
    ]
    static let COMMON_WORDS: [String: Set<String>] = [
        "en": words("""
            NOT YES NO ALL AND THE FOR BUT NEW NOW OLD GET PUT POST HEAD TODO NOTE NULL TRUE STOP GO DO ON OFF IN
            OUT UP MY YOU WE IS ARE WAS BE OR IF SO TO OF AT BY AN AS HI WOW WHY HOW WHO WHAT WHEN NEXT BACK HOME HELP MENU
            SAVE OPEN EDIT VIEW FILE SEND DONE MORE LESS MAX MIN SET RUN END KEY BIG HOT TOP BEST FREE SALE LIVE ONLY VERY
            MUST THIS THAT WITH FROM HAVE WILL CAN FIX BUG LOG TAB APP WEB WARN FAIL PASS
            """),
        "ru": words("""
            НЕ НИ НА НО ДА ОН ОНА ОНО ОНИ МЫ ВЫ ТЫ ЭТО ЭТОТ ЭТА ЭТИ ЧТО КАК ВСЁ ВСЕ ТАК ТУТ ТАМ ГДЕ КТО НЕТ ЕСТЬ
            БЫЛ БЫЛА ДЛЯ ПРО ПРИ ОТ ДО ИЗ ЗА ПО ОБ ВОТ УЖЕ ЕЩЁ ЕЩЕ САМ ЕГО ЕЁ ИХ МНЕ МОЙ ВАШ НАШ ТОЖЕ ЛИ ЖЕ БЫ ИЛИ ЕСЛИ
            СТОП ДАЖЕ ВСЕМ ВАС НАС ТЕБЯ МЕНЯ ОЙ АХ ОХ УРА ЖДИ ИДИ
            """),
    ]
    static let SAID_AS_WORDS: [String: Set<String>] = ACRONYM_WORDS.merging(COMMON_WORDS) { $0.union($1) }
    private static let CAPITALS = ["en": re("^[A-Z]{2,}$"), "ru": re("^[А-ЯЁ]{2,}$")]
    static let PLURAL = re("^(?<caps>[A-Z]{2,})'?s$")
    static let CAPITAL_TAIL = re("^(?<head>[a-z]+|(?:[A-Z][a-z]+)+)(?<caps>[A-Z]{2,})(?<s>'?s)?$")
    private static let SCRIPT_PARTS = re("[A-Za-z]+(?:['-][A-Za-z]+)*|[+А-Яа-яЁё]+(?:['-][+А-Яа-яЁё]+)*")
    private static let LATIN = re("[A-Za-z]")
    private static let CYRILLIC = re("[А-Яа-яЁё]")

    private static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
    }

    private static func plain(_ word: String) -> String { word.replacingOccurrences(of: "+", with: "") }

    private static func vowels(_ word: String, _ lang: String) -> Int {
        let set = VOWELS[lang] ?? []
        return word.lowercased().unicodeScalars.filter { set.contains($0) }.count
    }

    /// A capital word said as a word by its look: five letters or more, two vowels or more (ЮНЕСКО, ВНИМАНИЕ).
    private static func longWord(_ word: String, _ lang: String) -> Bool {
        let w = plain(word)
        return w.unicodeScalars.count >= 5 && vowels(w, lang) >= 2
    }

    /// Whether a word in capitals is said by its letters.
    static func spelled(_ word: String, _ lang: String, shouted: Bool = false) -> Bool {
        let w = plain(word)
        guard let caps = CAPITALS[lang], caps.has(w) else { return false }
        if vowels(w, lang) == 0 { return true }  // МВД, HTTPS: no vowel, nothing to say as a word
        if shouted || SAID_AS_WORDS[lang]?.contains(w) == true { return false }
        return !longWord(w, lang)
    }

    private static func langOf(_ word: String) -> String { CYRILLIC.has(word) ? "ru" : "en" }

    /// Python's str.isupper: a cased letter, and no lower case one.
    private static func isUpper(_ word: String) -> Bool {
        let cased = word.unicodeScalars.filter { $0.properties.isUppercase || $0.properties.isLowercase }
        return !cased.isEmpty && cased.allSatisfy { $0.properties.isUppercase }
    }

    /// A sentence written in capitals (ВНИМАНИЕ: НЕ ТРОГАЙ ЭТОТ ФАЙЛ, КУПИ ХЛЕБ И МОЛОКО): its capital words are
    /// words. Three or more of its words, over half, are capital words of two letters or more, and one of them is a
    /// common word, or two are long words, or one is and a one-letter word is a capital too (И, В). A list of
    /// abbreviations (МВД, США и ЮНЕСКО) and a sentence with a few (В МВД и США сообщили) are not shouted.
    static func shouted(_ words: [String]) -> Bool {
        let all = words.map(plain)
        let caps = all.filter { $0.unicodeScalars.count > 1 && isUpper($0) }
        if caps.count < 3 || 2 * caps.count <= all.count { return false }
        if caps.contains(where: { COMMON_WORDS[langOf($0)]?.contains($0) == true }) { return true }
        let long = caps.filter { longWord($0, langOf($0)) }.count
        return long >= 2 || long == 1 && all.contains { $0.unicodeScalars.count == 1 && isUpper($0) }
    }

    /// Letters as espeak spelled them: МВД -> ˌɛmvˌɛdˈɛ; plural: the plural ending after the last letter (APIs).
    static func spell(_ letters: String, _ lang: String, plural: Bool = false) -> String {
        let table = LETTER_SOUNDS[lang] ?? [:]
        let lower = plain(letters).lowercased().unicodeScalars
        let sounds = lower.compactMap { table[$0] }.filter { !$0.isEmpty }
        var out = ""
        for (k, var sound) in sounds.enumerated() {
            if k < sounds.count - 1 { sound = sound.replacingOccurrences(of: "ˈ", with: "ˌ") }
            if lang == "en", let first = sound.unicodeScalars.first(where: { $0 != "ˈ" && $0 != "ˌ" }), G2pPack.IPA_VOWELS.contains(first) {
                if ends(out, "iː") { out += "ʲ" } else if ends(out, "ɑːɹ") { out += "ɹ" }
            }
            out += sound
        }
        if plural, !sounds.isEmpty, let last = lower.last {
            out += "sxh".unicodeScalars.contains(last) ? "ᵻz" : last == "f" ? "s" : "z"
        }
        return out
    }

    private static func ends(_ text: String, _ suffix: String) -> Bool {
        let t = Array(text.unicodeScalars), s = Array(suffix.unicodeScalars)
        return t.count >= s.count && Array(t.suffix(s.count)) == s
    }

    /// A word of both scripts goes by parts, each to its own pack: GPT-ч+етыре, iPhone'ы (the Russian pack dropped
    /// the Latin letters).
    static func splitScripts(_ word: String) -> [String] {
        guard LATIN.has(word) && CYRILLIC.has(word) else { return [word] }
        return SCRIPT_PARTS.all(word).map(\.value)
    }
}
