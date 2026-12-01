import SwiftUI

/// Settings → Prompts (owner 30.11.2026: «a Prompts tab: the Assistant Prompt and the corrector's prompt there, and
/// the monitoring prompt»; the dispatcher's, owner 01.12.2026): the texts the user can change — what Clodex's model,
/// the corrector, a watching session and the dispatcher read.
struct PromptsView: View {
    var body: some View {
        Form {
            AssistantPromptSection()
            CorrectorPromptSection()
            WatchPromptSection()
            DispatcherPromptSection()
        }
        .formStyle(.grouped)
    }
}

/// Settings → Prompts → Watching Prompt: the user's own rules for the session that watches Clodex, read after Clodex's
/// built-in ones (WatchPrompt).
struct WatchPromptSection: View {
    @State private var prompt = WatchPrompt.text
    @State private var saved = WatchPrompt.text
    @State private var note = ""

    var body: some View {
        LitSection("Watching Prompt") {
            TextEditor(text: $prompt)
                .font(.system(size: 13))
                .frame(minHeight: 180)
            HStack {
                Button("Save prompt") {
                    do {
                        try WatchPrompt.save(prompt)
                        prompt = WatchPrompt.text
                        saved = prompt
                        note = "Saved: used from the next watching."
                    } catch { note = "Not saved: \(error)" }
                }
                .disabled(prompt == saved)
                Button("Clear") { prompt = "" }
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Text("Your own rules for the session you choose in the menu's «Watch Clodex», read after Clodex's built-in ones (they come with each update): what it may fix itself, where to commit, what else to look for. \(prompt.count) of \(WatchPrompt.MAX) characters. Kept in ~/Library/Application Support/Clodex/watch.md.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { prompt = WatchPrompt.text; saved = prompt }
    }
}
