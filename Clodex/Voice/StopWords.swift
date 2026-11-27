import Foundation

/// Clodex's stop words (owner 27.11.2026): a word said at the end of a phrase that sends what was said to the model —
/// the assistant's trigger words (its Voice/Prompts.swift TriggerWords, the phone app's TriggerWord) under Clodex's name, compared the
/// same way: whole words, without case and punctuation (a few letters folded, as the shared trigger words do). The
/// list is the setting stop_words ("a; b"); the first one shows in the bubble's hint. "over" by default; add the way
/// your speech model spells it in your language.
enum StopWords {
    static let KEY = "stop_words"
    static let DEFAULT = "over"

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
        let head = String(text[..<best.lowerBound]).replacingOccurrences(of: "[\\s,;:—–-]+$", with: "", options: .regularExpression)
        let tail = String(text[best.upperBound...])
        return (head.trimmingCharacters(in: .whitespaces), tail.trimmingCharacters(in: .whitespaces))
    }

    /// The phrase without its trailing stop word, punctuation before it dropped ("Do it so, over." → "Do it so").
    static func strip(_ text: String) -> String {
        let folded = text.replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "Ё", with: "Е")
        for v in variants.sorted(by: { $0.count > $1.count }) {
            let pattern = "(?<![\\p{L}\\p{N}])" + v.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "[^\\p{L}\\p{N}]+")
                + "[^\\p{L}\\p{N}]*$"
            if let range = folded.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                let head = String(text[..<range.lowerBound])
                return head.replacingOccurrences(of: "[\\s,;:—–-]+$", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
