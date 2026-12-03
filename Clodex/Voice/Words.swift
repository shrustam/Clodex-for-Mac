import Foundation

/// The spoken languages' words Clodex listens for, in one place (owner 28.11.2026: no Cyrillic in the code; the
/// language data is the exception, kept in a few files tools/check_public.py lets through).
enum Words {
    /// One word that stops Clodex's speech alone (Conversation.overHim).
    static let STOPPERS: Set<String> = ["да", "нет", "стоп", "хватит", "подожди", "погоди", "тихо", "эй",
                                        "yes", "no", "stop", "wait", "enough", "hey"]
    /// A short yes to «shall I tell them?» (Notices.quickYes).
    static let YES: Set<String> = ["да", "давай", "расскажи", "рассказывай", "говори", "ага", "угу", "конечно", "ну", "ок", "окей",
                                   "yes", "yeah", "sure", "ok", "okay", "go", "tell", "please"]
    /// A text that may hold a question or a decision for the user (SessionWatch.mayAsk: an older stretch without one needs
    /// no model).
    static let QUESTION_MARKERS = ["?", "decide", "decision", "your call", "which one", "confirm", "решени", "решите", "выбер", "подтверд"]

    /// Abbreviations the system voice says as letters (Speaker.speakable): it read the Russian one for AI as the Roman
    /// numeral two.
    static let SAID_AS_LETTERS: [(String, String)] = [("ИИ", "и-и")]

    /// One letter for another the recognizer and the user mix up: «ё» as «е».
    static func fold(_ text: String) -> String {
        text.replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "Ё", with: "Е")
    }
}
