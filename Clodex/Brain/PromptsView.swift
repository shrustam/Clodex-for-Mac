import AppKit
import SwiftUI

/// Settings → Prompts (owner 30.11.2026: «a Prompts tab: the Assistant Prompt and the corrector's prompt there, and
/// the monitoring prompt»; the dispatcher's, owner 01.12.2026): the texts the user can change — what Clodex's model,
/// the corrector, a watching session and the dispatcher read. One at a time, chosen above (owner 02.12.2026: «the page
/// is too long; a switch to choose the prompt, the built-in one not shown, every prompt alike»): each is only the
/// user's own part, read after Clodex's built-in rules, which come with each update and are not shown.
struct PromptsView: View {
    @AppStorage("prompts_tab") private var chosen = PromptKind.all[0].id
    @ObservedObject private var highlight = Highlight.shared

    private var kind: PromptKind { PromptKind.all.first { $0.id == chosen } ?? PromptKind.all[0] }

    var body: some View {
        Form {
            Section {
                Picker("Prompt", selection: $chosen) {
                    ForEach(PromptKind.all) { Text($0.short).tag($0.id) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            PromptEditor(kind: kind).id(kind.id)
        }
        .formStyle(.grouped)
        // Clodex points at a prompt by its title (show_settings): that one is chosen, then it blinks
        .onChange(of: highlight.section) { _, now in pick(now) }
        .onAppear { pick(highlight.section) }
    }

    private func pick(_ section: String?) {
        if let k = PromptKind.all.first(where: { $0.title == section }) { chosen = k.id }
    }
}

/// A prompt of the Prompts tab: what it is for, where it is kept, how it is read and saved.
struct PromptKind: Identifiable {
    let id: String
    let short: String           // the picker's word
    let title: String           // the section's title, also what show_settings names
    let about: String           // who reads it and when
    let example: String         // shown in an empty editor
    let url: () -> URL          // the file the text is read from and saved to
    let max: Int?
    let read: () -> String
    let save: (String) throws -> String   // what is kept now

    static let all: [PromptKind] = [
        PromptKind(id: "assistant", short: "Assistant", title: "Assistant Prompt",
                   about: "Clodex reads them before every answer: how to speak, what to call you, what to remember. Clodex adds to them when you ask for a lasting change («answer shorter»), after your yes.",
                   example: "e.g. «Call me Alex. Answer in two sentences at most.»",
                   url: { AssistantPrompt.url }, max: AssistantPrompt.MAX,
                   read: { AssistantPrompt.text },
                   save: { try AssistantPrompt.save($0); return AssistantPrompt.text }),
        PromptKind(id: "corrector", short: "Corrector", title: "Corrector Prompt",
                   about: "The corrector reads them before every phrase it fixes: the names you use, words the recognizer mishears. Clodex adds to them when you fix a word. Whether it runs on every request: the bubble's auto-correct button.",
                   example: "e.g. «Names: Alex, Clodex. “cloud ex” is Clodex.»",
                   url: { Corrector.url }, max: nil,
                   read: { Corrector.prompt },
                   save: { text in
                       let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                       try (clean.isEmpty ? "" : clean + "\n").write(to: Corrector.url, atomically: true, encoding: .utf8)
                       return Corrector.prompt }),
        PromptKind(id: "watching", short: "Watching", title: "Watching Prompt",
                   about: "The session you choose in the menu's «Watch Clodex» reads them at the start of each watching: what it may fix itself, where to commit, what else to look for.",
                   example: "e.g. «Fix small mistakes yourself; ask before changing the prompts.»",
                   url: { WatchPrompt.url }, max: WatchPrompt.MAX,
                   read: { WatchPrompt.text },
                   save: { try WatchPrompt.save($0); return WatchPrompt.text }),
        PromptKind(id: "dispatcher", short: "Dispatcher", title: "Dispatcher Prompt",
                   about: "The dispatcher reads them with every request Clodex sends it: which session leads which project, what goes where.",
                   example: "e.g. «Website tasks go to the session in ~/Projects/Site.»",
                   url: { DispatcherPrompt.url }, max: DispatcherPrompt.MAX,
                   read: { DispatcherPrompt.text },
                   save: { try DispatcherPrompt.save($0); return DispatcherPrompt.text }),
    ]
}

/// The chosen prompt: the editor, Save and Revert, one line on who reads it, its length and its file — the same for
/// every prompt. Read again when shown, and when Clodex comes to the front with nothing typed here unsaved: Clodex
/// changes the Assistant and Corrector prompts by voice, and the file can be edited outside (owner 02.12.2026: «a link
/// to the file itself»; the file opens in the Mac's editor for its kind).
struct PromptEditor: View {
    let kind: PromptKind
    @State private var text = ""
    @State private var saved = ""
    @State private var note = ""
    @State private var failed = false

    var body: some View {
        LitSection(kind.title) {
            TextEditor(text: $text)
                .font(.system(size: 13))
                .frame(minHeight: 260)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("No rules of your own yet, " + kind.example)
                            .font(.system(size: 13)).foregroundStyle(.tertiary).padding(.top, 1).padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
            HStack {
                Button("Save") { save() }.keyboardShortcut("s").disabled(text == saved)
                Button("Revert") { text = saved; note = "" }.disabled(text == saved)
                Text(note).font(.caption).foregroundStyle(failed ? Color.red : Color.secondary)
                Spacer()
                Text(kind.max.map { "\(text.count) of \($0)" } ?? "\(text.count) characters")
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(kind.max.map { text.count > $0 } == true ? Color.red : Color.secondary)
            }
            Text("Your own rules, read after Clodex's built-in ones (those come with each update). " + kind.about)
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Text("File:").font(.caption).foregroundStyle(.secondary)
                Button((kind.url().path as NSString).abbreviatingWithTildeInPath) { openFile() }
                    .buttonStyle(.link).font(.caption)
                    .help("Open it in your text editor; Clodex reads it again when you come back")
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([kind.url()]) }
                    .buttonStyle(.link).font(.caption)
                    .disabled(!FileManager.default.fileExists(atPath: kind.url().path))
            }
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if text == saved { reload() }
        }
    }

    private func reload() { text = kind.read(); saved = text }

    /// The file in the Mac's editor; an empty one is made first, so there is something to open.
    private func openFile() {
        let url = kind.url()
        if !FileManager.default.fileExists(atPath: url.path) { try? "".write(to: url, atomically: true, encoding: .utf8) }
        NSWorkspace.shared.open(url)
    }

    private func save() {
        do {
            text = try kind.save(text)
            saved = text
            failed = false
            note = "✓ Saved"
        } catch {
            failed = true
            note = "Not saved: \(error)"
        }
    }
}
