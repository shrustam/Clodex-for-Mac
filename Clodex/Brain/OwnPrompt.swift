import Foundation

/// A prompt of the user's own (Settings → Prompts): a file in Clodex's folder, read after a built-in part that comes
/// with each update. The Assistant, Corrector, Watching and Dispatcher prompts are read and saved by this one type
/// (owner 02.12.2026: «every prompt alike»; review 02.12.2026: four copies differed — the corrector's had two inline
/// saves, no log, an empty file kept instead of removed).
struct OwnPrompt {
    let title: String           // «Assistant Prompt»: the log's name and the refusal's
    let file: String
    let max: Int?               // nil: no limit (the corrector's notes grow with each word the owner fixes)
    /// Lines of a built-in default, current or earlier, that a user's file may still hold: dropped from it once, so they
    /// are neither shown as the user's own nor given twice.
    var builtIn: () -> [String] = { [] }

    /// A self-test's own folder instead of Clodex's: the running app reads these files on each turn (02.12.2026: the
    /// build's test wrote its rule into the user's assistant.md while Clodex ran).
    nonisolated(unsafe) static var testFolder: URL?
    var url: URL { (Self.testFolder ?? Paths.root).appendingPathComponent(file) }

    /// The user's own lines.
    var text: String {
        guard let file = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        let old = Set(builtIn().flatMap { $0.components(separatedBy: "\n") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        let own = old.isEmpty ? file.trimmingCharacters(in: .whitespacesAndNewlines)
            : file.components(separatedBy: "\n").filter { !old.contains($0.trimmingCharacters(in: .whitespaces)) }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if own != file.trimmingCharacters(in: .whitespacesAndNewlines) { try? write(own) }
        return own
    }

    /// Saved whole; empty removes the file. Throws when it is longer than max.
    func save(_ text: String) throws {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let max, clean.count > max {
            throw SelfSettings.Failure(description: "the \(title) is at most \(max) characters: merge and shorten it")
        }
        Log.info("settings", title.lowercased(), ["chars_before": self.text.count, "chars": clean.count])
        try write(clean)
    }

    private func write(_ clean: String) throws {
        if !clean.isEmpty { try (clean + "\n").write(to: url, atomically: true, encoding: .utf8) }
        else if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
