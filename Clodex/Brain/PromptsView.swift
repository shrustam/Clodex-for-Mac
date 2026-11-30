import SwiftUI

/// Settings → Prompts (owner 30.11.2026: «a Prompts tab: the Assistant Prompt and the corrector's prompt there, and
/// the monitoring prompt»): the three texts the user can change — what Clodex's model, the corrector and a watching
/// session read.
struct PromptsView: View {
    var body: some View {
        Form {
            AssistantPromptSection()
            CorrectorPromptSection()
            WatchPromptSection()
        }
        .formStyle(.grouped)
    }
}

/// Settings → Prompts → Watching Prompt: what the session that watches Clodex does with each event (WatchPrompt).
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
                Button("Restore the default") { prompt = WatchPrompt.DEFAULT }
                    .disabled(prompt == WatchPrompt.DEFAULT)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Text("What the session you choose in the menu's «Watch Clodex» does with each line of your conversation, each corrector fix and each notable log line: what to look for, what to fix itself, what never to do. \(prompt.count) of \(WatchPrompt.MAX) characters."
                 + (prompt == WatchPrompt.DEFAULT ? " This is the default prompt." : " Kept in ~/Library/Application Support/Clodex/watch.md."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { prompt = WatchPrompt.text; saved = prompt }
    }
}
