import SwiftUI

/// Settings → Prompts → Corrector Prompt (owner 30.11.2026: moved from the Corrector tab, which is gone): what the corrector reads
/// before every phrase; Clodex adds to it when the user fixes a word.
struct CorrectorPromptSection: View {
    @State private var prompt = Corrector.prompt
    @State private var saved = Corrector.prompt
    @State private var note = ""

    var body: some View {
        LitSection("Corrector Prompt") {
            TextEditor(text: $prompt)
                .font(.system(size: 13))
                .frame(minHeight: 180)
            HStack {
                Button("Save prompt") {
                    do {
                        try prompt.write(to: Corrector.url, atomically: true, encoding: .utf8)
                        saved = prompt
                        note = "Saved: used from the next phrase."
                    } catch { note = "Not saved: \(error.localizedDescription)" }
                }
                .disabled(prompt == saved)
                Button("Clear") { prompt = "" }
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Text("Your own notes, read before every phrase after Clodex's built-in rules: the names you use, words the recognizer mishears. Clodex adds to it when you fix a word. Whether it runs on every request: the bubble's auto-correct button. Kept in ~/Library/Application Support/Clodex/corrector.md.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { prompt = Corrector.prompt; saved = prompt }
    }
}
