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
    /// A short «next» while going through the notices (Notices.quickNext): the next one's telling made ready is said at
    /// once (owner 03.12.2026: «don't think so long over each next notice»).
    static let NEXT: Set<String> = ["дальше", "далее", "следующее", "следующую", "следующий", "следующая", "следующие", "продолжай", "еще",
                                    "next", "continue", "further", "on"]
    /// Words that may go with NEXT and change nothing («а дальше», «and next»).
    static let FILLERS: Set<String> = ["а", "и", "так", "and", "so"]
    /// The phrases --quick-next-test checks Notices.isNext on, and whether each is a plain «next».
    static let NEXT_SAMPLES: [(phrase: String, next: Bool)] = [
        ("Дальше.", true), ("да, дальше", true), ("расскажи дальше", true), ("А дальше?", true), ("Следующее", true),
        ("давай ещё", true), ("next", true), ("go on", true), ("ok, next please", true),
        ("дальше по проекту Clodex", false), ("да давай дальше расскажи пожалуйста", false), ("да", false),
        ("что дальше делать", false), ("tell me about the next project", false), ("", false)]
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
