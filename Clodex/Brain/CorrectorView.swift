import SwiftUI

/// Settings → Corrector (owner 27.11.2026): the small model that fixes recognition mistakes, spelling and
/// punctuation — its prompt (edited here; Clodex adds to it too), its model, and whether it runs on every request.
/// It uses the provider chosen on the General tab; the keyboard's triple Shift will use the same prompt.
struct CorrectorView: View {
    @ObservedObject private var settings = Settings.shared
    @State private var prompt = Corrector.prompt
    @State private var saved = Corrector.prompt
    @State private var note = ""

    static let MODELS: [String: [(String, String)]] = [
        "chatgpt_subscription": [("", "Automatic (light)"), ("gpt-6-luna", "gpt-6-luna"), ("gpt-6.1-terra", "gpt-6.1-terra"),
                                 ("gpt-6.2-sol", "gpt-6.2-sol")],
        "claude_subscription": [("", "Automatic (light)"), ("claude-haiku-5-5", "Haiku 5.5"), ("claude-sonnet-5-5", "Sonnet 5.5")],
    ]

    var body: some View {
        Form {
            Section {
                Toggle("Correct every request before sending", isOn: $settings.autoCorrect)
                Text("On: what you said is fixed by the corrector before Clodex gets it. Off: the bubble's Correct button does it when you want.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Model", selection: $settings.correctorModel) {
                    ForEach(Self.MODELS[settings.provider] ?? [("", "Automatic (light)")], id: \.0) { Text($0.1).tag($0.0) }
                }
                Text("Through the provider chosen on the General tab. A light model is enough and answers fast.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Prompt") {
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
