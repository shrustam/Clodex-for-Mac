import SwiftUI

/// Settings → Corrector (owner 27.11.2026): the small model that fixes recognition mistakes, spelling and
/// punctuation — its prompt (edited here; Clodex adds to it too) and whether it runs on every request. Its model is
/// always the provider's light one (owner 28.11.2026: no model choice); the keyboard's left Shift uses the same prompt.
struct CorrectorView: View {
    @ObservedObject private var settings = Settings.shared
    @State private var prompt = Corrector.prompt
    @State private var saved = Corrector.prompt
    @State private var note = ""

    var body: some View {
        Form {
            LitSection("Correcting") {
                Toggle("Correct every request before sending", isOn: $settings.autoCorrect)
                Text("On: what you said is fixed by the corrector before Clodex gets it. Off: the bubble's Correct button does it when you want.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LitSection("Prompt") {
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
                    Button("Restore the default") { prompt = Corrector.DEFAULT }
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                Text("What the corrector reads before every phrase: the names you use, words the recognizer mishears. Clodex adds to it when you fix a word. Kept in ~/Library/Application Support/Clodex/corrector.md.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)
        .onAppear { prompt = Corrector.prompt; saved = prompt }
    }
}
