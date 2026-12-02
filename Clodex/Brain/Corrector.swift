import AppKit
import Foundation

/// The corrector (owner 27.11.2026): a small model fixes the speech model's mistakes, spelling and punctuation by its
/// own prompt — a note the owner and Clodex edit (Application Support/Clodex/corrector.md), read anew for every phrase.
enum Corrector {
    static let DEFAULT = """
        Fix the speech recognizer's mistakes, spelling, grammar and punctuation in the owner's text, and make it clear: \
        where a thought is put clumsily or ambiguously, say it more plainly and precisely. Keep the meaning, every fact, \
        name and number, the owner's voice and language; add nothing and leave nothing out. Reply with the text only.
        Keep every line break and paragraph exactly where it is: never join lines or paragraphs into one.
        Names the owner uses: Claude, Codex, Clodex, Mac. Write them so, in Latin letters, in any grammatical form and even when the recognizer heard similar words.
        Clodex for Mac — this app: when the recognizer gives «Codex for Mac» or similar, write «Clodex for Mac» (OpenAI's app is just «Codex»).
        Clodex's own buttons, tabs and settings have English names (Correct, Prompts, Developer, Watch Clodex): write them so, in Latin letters.
        """
    static let own = OwnPrompt(title: "Corrector Prompt", file: "corrector.md", max: nil)
    static var url: URL { own.url }

    /// The user's own notes (corrector.md), read after the built-in DEFAULT, as the Assistant Prompt follows Clodex's
    /// own rules (owner 30.11.2026: «the general rules built in and hidden, the settings show only mine»; a corrector.md
    /// holding a whole old default kept the built-in lines from ever reaching the user).
    static var prompt: String { own.text }

    /// What the corrector reads: the built-in rules, then the user's own notes.
    static var full: String {
        let mine = prompt
        return DEFAULT.trimmingCharacters(in: .whitespacesAndNewlines) + (mine.isEmpty ? "" : "\n" + mine)
    }

    /// The prompt and the owner's stop words: the one that sent the text is cut off before the corrector, but one said
    /// earlier and misheard stays (29.11.2026: «over» heard as another short word was turned into a new question).
    static var instructions: String {
        full + "\nThe owner ends a request with a stop word ("
            + StopWords.words.joined(separator: ", ") + "): a last one-word sentence that sounds like one of them, misheard, is that word — leave it out."
            + "\nThe conversation's last lines may come first, after «Context:», only to understand what the owner answers; correct and return only the text after «Text:»."
    }

    /// The dialog's last lines for the corrector (owner 29.11.2026: «give the corrector a little of the conversation, so it
    /// understands the questions and answers» — an answer to a question was corrected into another meaning).
    static func recentDialog() -> String {
        Database.shared.query("SELECT kind, text FROM dialog WHERE kind IN ('user', 'assistant') ORDER BY id DESC LIMIT 4", [])
            .reversed().map { r in
                ((r["kind"] as? String) == "user" ? "Owner: " : "Clodex: ")
                    + String((r["text"] as? String ?? "").replacingOccurrences(of: "\n", with: " ").prefix(300))
            }.joined(separator: "\n")
    }

    /// The owner's words as the recognizer heard them, for each correction of the last 30 minutes whose corrected text
    /// is in the message and differs from what was heard (owner 29.11.2026: «executors should get the original request
    /// too, from before the corrector»); "" — none.
    static func heard(in message: String) -> String {
        let since = Int64(Date().addingTimeInterval(-1800).timeIntervalSince1970 * 1000)
        func plain(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let text = plain(message)
        let lines = Database.shared.query("""
            SELECT original, corrected FROM corrections
            WHERE source = 'conversation' AND error = '' AND at >= ? AND original != corrected ORDER BY id
            """, [since]).compactMap { r -> String? in
            guard let original = r["original"] as? String, let corrected = r["corrected"] as? String,
                  !plain(corrected).isEmpty, text.contains(plain(corrected)) else { return nil }
            return "«\(original.trimmingCharacters(in: .whitespacesAndNewlines))»"
        }
        return lines.isEmpty ? "" : "\nThe owner's words as the speech recognizer heard them, before Clodex's correction: " + lines.joined(separator: "; ")
    }

    /// The least reasoning first (owner 28.11.2026: the corrector as fast as the model allows); the one a model accepts is
    /// kept for it, a refused one (400 about the effort) gives way to the next.
    static let EFFORTS = ["none", "minimal", "low"]

    /// Each correction kept with its text before (owner 28.11.2026: «to look at the corrections later»): table corrections.
    static func correct(_ text: String, source: String = "conversation", context: String = "") async throws -> String {
        let started = Date()
        do {
            var fixed = try await run(context.isEmpty ? text : "Context:\n" + context + "\n\nText:\n" + text)
            if !context.isEmpty, fixed.hasPrefix("Text:") { fixed = String(fixed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines) }
            if let foreign = foreignScript(text, fixed) {
                record(source, text, fixed, started: started, error: "foreign script \(foreign): the text kept")
                throw ModelApi.ServiceError(description: "The correction brought in letters of another script", body: "", code: 0)
            }
            if let word = translated(text, fixed, known: instructions) {
                record(source, text, fixed, started: started, error: "translated into «\(word)»: the text kept")
                throw ModelApi.ServiceError(description: "The correction translated a word", body: "", code: 0)
            }
            record(source, text, fixed, started: started, error: "")
            return fixed
        } catch {
            record(source, text, "", started: started, error: "\(error)")
            throw error
        }
    }

    /// A script the correction brought in that the text does not have, Latin aside (names are written in it): a model's
    /// glitch, the text is kept (29.11.2026: a name in a Cyrillic phrase came back half in Arabic letters).
    static func foreignScript(_ text: String, _ fixed: String) -> String? {
        func scripts(_ s: String) -> Set<String> {
            Set(s.unicodeScalars.filter(\.properties.isAlphabetic).map { c -> String in
                switch c.value {
                case 0...0x24F, 0x1E00...0x1EFF: return "Latin"
                case 0x370...0x3FF, 0x1F00...0x1FFF: return "Greek"
                case 0x400...0x52F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF, 0xA640...0xA69F: return "Cyrillic"
                case 0x530...0x58F: return "Armenian"
                case 0x10A0...0x10FF, 0x1C90...0x1CBF: return "Georgian"
                case 0x590...0x5FF, 0xFB1D...0xFB4F: return "Hebrew"
                case 0x600...0x6FF, 0x750...0x77F, 0x8A0...0x8FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: return "Arabic"
                default: return String(format: "U+%04X", c.value & ~0xFF)
                }
            })
        }
        return scripts(fixed).subtracting(scripts(text)).subtracting(["Latin"]).sorted().first
    }

    /// A plain Latin word the correction brought into a text of another script (03.12.2026: the Russian for «I think» came back as «think»):
    /// a translation, the text kept. A name stays allowed — capitalized or mixed case (Claude, iPhone), with a digit, one
    /// the text had already, or one the corrector's rules and dictionary (known) name.
    static func translated(_ text: String, _ fixed: String, known: String) -> String? {
        let latin = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        func words(_ s: String) -> [String] { s.components(separatedBy: latin.inverted).filter { !$0.isEmpty } }
        // only a text mostly of another script: in a Latin text a new Latin word is an ordinary correction
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        guard !letters.isEmpty, letters.filter({ latin.contains($0) }).count * 2 < letters.count else { return nil }
        let had = Set(words(text).map { $0.lowercased() }), rules = known.lowercased()
        return words(fixed).first { w in
            w == w.lowercased() && w.count >= 3 && !had.contains(w) && rules.range(of: "\\b\(w)\\b", options: .regularExpression) == nil
        }
    }

    static func selfTest() -> [String] {
        let cyrillic = "\u{0434}\u{0430}"   // two Cyrillic letters
        return [(cyrillic, cyrillic + " A\u{0648}\u{0631}", "Arabic"), (cyrillic, cyrillic + ", Claude", nil),
                ("ich sage", "Ich sage.", nil), ("\u{05E9}\u{05DC} Clodex", "\u{05E9}\u{05DC}, Clodex", nil),
                ("hello", "hello \u{4F60}\u{597D}", "U+4F00")]
            .compactMap { (a: String, b: String, want: String?) in
                foreignScript(a, b) == want ? nil : "foreignScript(\(a) → \(b)) = \(foreignScript(a, b) ?? "nil"), not \(want ?? "nil")"
            } + translatedTest()
    }

    /// «I think» for its Russian kept out; a name (Claude for its Cyrillic spelling), a known button, a mix already said kept.
    static func translatedTest() -> [String] {
        let think = "\u{042F} \u{0434}\u{0443}\u{043C}\u{0430}\u{044E}, \u{0435}\u{043C}\u{0443} \u{043D}\u{0443}\u{0436}\u{043D}\u{044B} \u{043F}\u{0440}\u{0438}\u{043C}\u{0435}\u{0440}\u{044B}"   // «I think he needs examples»
        let fixedThink = "\u{042F} think, \u{0435}\u{043C}\u{0443} \u{043D}\u{0443}\u{0436}\u{043D}\u{044B} \u{043F}\u{0440}\u{0438}\u{043C}\u{0435}\u{0440}\u{044B}"
        let claude = "\u{0441}\u{043A}\u{0430}\u{0436}\u{0438} \u{041A}\u{043B}\u{043E}\u{0434}\u{0443}"   // «tell Claude», its Cyrillic spelling
        let fixedClaude = "\u{0441}\u{043A}\u{0430}\u{0436}\u{0438} Claude"
        let button = "\u{043D}\u{0430}\u{0436}\u{043C}\u{0438} \u{0430}\u{043F}\u{0434}\u{0435}\u{0439}\u{0442}"   // «press update»
        let fixedButton = "\u{043D}\u{0430}\u{0436}\u{043C}\u{0438} update"
        let mixed = "\u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} commit \u{0438} push"
        var failed: [String] = []
        if translated(think, fixedThink, known: "") != "think" { failed.append("translated: «think» for a Russian word kept") }
        if translated(claude, fixedClaude, known: "") != nil { failed.append("translated: Claude taken for a translation") }
        if translated(button, fixedButton, known: "Buttons: update, settings") != nil { failed.append("translated: a known button taken for a translation") }
        if translated(mixed, mixed + ".", known: "") != nil { failed.append("translated: words already said in English taken for a translation") }
        if translated("I thinks so", "I think so.", known: "") != nil { failed.append("translated: a Latin text's own fix held") }
        return failed
    }

    private static func record(_ source: String, _ original: String, _ corrected: String, started: Date, error: String) {
        Database.shared.run("INSERT INTO corrections (at, source, original, corrected, ms, error) VALUES (?, ?, ?, ?, ?, ?)",
                            [Int64(started.timeIntervalSince1970 * 1000), source, original, corrected,
                             Int64(Date().timeIntervalSince(started) * 1000), String(error.prefix(300))])
    }

    private static func run(_ text: String) async throws -> String {
        try await QuickModel.text(system: instructions, user: text, source: "corrector", timeout: 30, warm: true, effort: .corrector)
    }
}
