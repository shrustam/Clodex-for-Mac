import Foundation

/// Clodex's stop words (owner 27.11.2026): a word said at the end of a phrase that sends what was said to the model —
/// trigger words under Clodex's name, compared the
/// same way: whole words, without case and punctuation (a few letters folded, as the shared trigger words do). The
/// list is the setting stop_words ("a; b"); the first one shows in the bubble's hint. By default the system language's
/// word first, then «over» for every language (owner 29.11.2026: Russian «приём; over»); add the way your speech model
/// spells it. Only the phrase's last word counts (ends; owner 28.11.2026).
enum StopWords {
    static let KEY = "stop_words"
    /// A new install's stop words: the system language's (Greeting.STOP_WORDS) first, then «over» for every language.
    static var DEFAULT: String { Greeting.stopWord == "over" ? "over" : Greeting.stopWord + "; over" }

    /// A setting kept as the earlier default, the language's word alone, becomes the new default: «over» is added.
    static func migrate() {
        guard let kept = UserDefaults.standard.string(forKey: KEY)?.trimmingCharacters(in: .whitespaces),
              kept == Greeting.stopWord, kept != DEFAULT else { return }
        UserDefaults.standard.set(DEFAULT, forKey: KEY)
        Log.info("stopwords", "over added to the default", [:])
    }

    static func tokens(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { !$0.isEmpty }
    }

    static var words: [String] {
        let raw = UserDefaults.standard.string(forKey: KEY) ?? DEFAULT
        let list = raw.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !tokens($0).isEmpty }
        return list.isEmpty ? ["over"] : list
    }

    static var first: String { words.first ?? "over" }
    static var variants: [[String]] { words.map(tokens).filter { !$0.isEmpty } }

    /// The phrase ends with a stop word (or is one alone).
    static func ends(_ text: String) -> Bool {
        let said = tokens(text)
        return variants.contains { v in said.count >= v.count && Array(said.suffix(v.count)) == v }
    }

    /// Split at the last stop word said anywhere in the text: what goes to the model and what stays (said right after,
    /// with no pause the speech model would cut at: "…right away. Over, and another thing" sends "…right away"), or nil.
    static func split(_ text: String) -> (send: String, rest: String)? {
        let folded = text.replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "Ё", with: "Е")
        var best: Range<String.Index>?
        for v in variants {
            let pattern = "(?<![\\p{L}\\p{N}])" + v.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "[^\\p{L}\\p{N}]+")
                + "(?![\\p{L}\\p{N}])[^\\p{L}\\p{N}]*"
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for m in re.matches(in: folded, range: NSRange(folded.startIndex..., in: folded)) {
                if let r = Range(m.range, in: folded), best == nil || r.lowerBound > best!.lowerBound { best = r }
            }
        }
        guard let best else { return nil }
        // the found range is in the folded text: back into the original by the characters' places (an «ё» the
        // recognizer wrote decomposed, «е» + a combining mark, folds into a shorter string; its indices crashed Clodex,
        // 28.11.2026)
        let lower = Self.place(best.lowerBound, of: folded, in: text), upper = Self.place(best.upperBound, of: folded, in: text)
        let head = String(text[..<lower]).replacingOccurrences(of: "[\\s,;:—–-]+$", with: "", options: .regularExpression)
        let tail = String(text[upper...])
        return (head.trimmingCharacters(in: .whitespaces), tail.trimmingCharacters(in: .whitespaces))
    }

    /// An index of the folded text as the same character's index in the original (folding keeps one character for one).
    private static func place(_ index: String.Index, of folded: String, in text: String) -> String.Index {
        let offset = folded.distance(from: folded.startIndex, to: index)
        return text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) ?? text.endIndex
    }

    /// The phrase without its trailing stop word, punctuation before it dropped ("Do it so, over." → "Do it so").
    static func strip(_ text: String) -> String {
        let folded = text.replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "Ё", with: "Е")
        for v in variants.sorted(by: { $0.count > $1.count }) {
            let pattern = "(?<![\\p{L}\\p{N}])" + v.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "[^\\p{L}\\p{N}]+")
                + "[^\\p{L}\\p{N}]*$"
            if let range = folded.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                let head = String(text[..<Self.place(range.lowerBound, of: folded, in: text)])
                return head.replacingOccurrences(of: "[\\s,;:—–-]+$", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Checks (--stopwords-test) with «приём» and «over»: a decomposed «ё» (е + U+0308) must not crash or shift the split.
    static func selfTest() -> [String] {
        var failed: [String] = []
        let saved = UserDefaults.standard.string(forKey: KEY)
        UserDefaults.standard.set("приём; over", forKey: KEY)
        defer { if let saved { UserDefaults.standard.set(saved, forKey: KEY) } else { UserDefaults.standard.removeObject(forKey: KEY) } }
        let decomposed = "Ещ\u{0435}\u{0308} раз, при\u{0435}\u{0308}м, и ещ\u{0435}\u{0308}"
        if let cut = split(decomposed) {
            if cut.send != "Ещ\u{0435}\u{0308} раз" || cut.rest != "и ещ\u{0435}\u{0308}" { failed.append("decomposed split: \(cut)") }
        } else { failed.append("decomposed: no stop word found") }
        if split("Сделай так, приём.")?.send != "Сделай так" { failed.append("plain split") }
        if strip("Do it so, over.") != "Do it so" { failed.append("strip over") }
        if strip("Ещ\u{0435}\u{0308} раз, приём") != "Ещ\u{0435}\u{0308} раз" { failed.append("strip decomposed") }
        return failed
    }
}
