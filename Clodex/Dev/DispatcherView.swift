import AppKit
import SwiftUI

/// Settings → Dispatcher (owner 01.12.2026: in place of the Executors tab — «only the dispatcher chooses and
/// distributes»): the Claude chat that chooses where each task and fix goes, and the agents' hook.
struct DispatcherView: View {
    @ObservedObject private var settings = Settings.shared
    @State private var sessions: [AgentSession] = []
    @State private var created = ""

    var body: some View {
        Form {
            LitSection("Dispatcher") {
                SessionPicker(label: "Dispatcher", sessions: sessions.filter { $0.kind == .claude || $0.id == settings.dispatcherId },
                              selection: $settings.dispatcherId,
                              strongOnly: true, none: "None")
                Text("Chooses where each task goes; Clodex sends it.")
                    .font(.caption).foregroundStyle(.secondary)
                if !Dispatcher.settingsHint.isEmpty {
                    Text(Dispatcher.settingsHint)
                        .font(.caption).foregroundStyle(Dispatcher.settingsHintWarns ? Color.orange : Color.secondary)
                }
                if settings.dispatcherId.isEmpty {
                    HStack {
                        if Dispatcher.claudeHere {
                            Button("Create in Claude") { created = Dispatcher.create("claude") }
                        }
                        if CodexJobs.binary != nil {
                            Button("Create in Codex") { created = Dispatcher.create("codex") }
                        }
                    }
                    if !created.isEmpty { Text(created.components(separatedBy: " Tell ").first ?? created).font(.caption).foregroundStyle(.secondary) }
                }
                Text("Its rules: Settings → Prompts → Dispatcher Prompt.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            CompactSection()
            LitSection("Agents' hook") {
                Toggle("Tell Claude and Codex sessions about Clodex", isOn: $settings.executorsHook)
                Text("While a dispatcher is set, every Claude and Codex session learns at its start its own id for Clodex, so it can ask you questions and report back through Clodex, and whom to ask which session leads another project. With no dispatcher Clodex takes its hook out.")
                    .font(.caption)
                Text("How: one SessionStart hook in ~/.claude/settings.json and ~/.codex/hooks.json gives those lines at every session's start, resume, /clear and compaction; a PostToolUse hook in Claude's settings notes which session edits files in which folder (the path and the time only, kept on this Mac). Your other hooks stay as they are; switching this off or moving Clodex to the Trash takes out only Clodex's own entry.")
                    .font(.caption).foregroundStyle(.secondary)
                if !HookInstaller.installedApp {
                    Text("This copy of Clodex is not in Applications, so it does not change the agents' settings.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            DispatchQueue.global(qos: .userInitiated).async {
                let all = Executors.quickList()
                DispatchQueue.main.async { sessions = all }
            }
        }
    }
}

/// Settings → Prompts → Dispatcher Prompt: the built-in rules shown, the user's own part edited (DispatcherPrompt).
struct DispatcherPromptSection: View {
    @State private var prompt = DispatcherPrompt.text
    @State private var saved = DispatcherPrompt.text
    @State private var note = ""
    @State private var builtIn = false

    var body: some View {
        LitSection("Dispatcher Prompt") {
            DisclosureGroup("Built-in rules (they come with each update)", isExpanded: $builtIn) {
                Text(DispatcherPrompt.BUILT_IN).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            TextEditor(text: $prompt)
                .font(.system(size: 13))
                .frame(minHeight: 160)
            HStack {
                Button("Save prompt") {
                    do {
                        try DispatcherPrompt.save(prompt)
                        prompt = DispatcherPrompt.text
                        saved = prompt
                        note = "Saved: used from the next request."
                    } catch { note = "Not saved: \(error)" }
                }
                .disabled(prompt == saved)
                Button("Clear") { prompt = "" }
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Text("Your own rules and notes for the dispatcher (which session leads which project, what goes where), read after the built-in ones; both head every request Clodex sends it. \(prompt.count) of \(DispatcherPrompt.MAX) characters. Kept in ~/Library/Application Support/Clodex/dispatcher.md.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { prompt = DispatcherPrompt.text; saved = prompt }
    }
}

/// Settings → Dispatcher → Compaction: when Claude Code and Codex sessions compact their context (CompactLimits), in
/// thousands of tokens; empty — the agent's default. Read from the agents' own files each time the tab opens.
struct CompactSection: View {
    @State private var claude = ""
    @State private var codex = ""
    @State private var note = ""

    var body: some View {
        LitSection("Compaction") {
            row("Claude", $claude, agent: "claude")
            row("Codex", $codex, agent: "codex")
            Text("The context size, in thousands of tokens, at which a session sums up its conversation and goes on with the summary; empty — the agent's default. Claude: ~/.claude/settings.json (autoCompactWindow, at least 100), open sessions take it at once. Codex: ~/.codex/config.toml (model_auto_compact_token_limit), a thread takes it when it starts or resumes. Clodex can change them when you ask.")
                .font(.caption).foregroundStyle(.secondary)
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.orange) }
        }
        .onAppear(perform: load)
    }

    private func row(_ title: String, _ value: Binding<String>, agent: String) -> some View {
        HStack {
            TextField(title, text: value, prompt: Text("default"))
                .onSubmit { apply(agent, value.wrappedValue) }
            Text("k tokens").foregroundStyle(.secondary)
            Button("Set") { apply(agent, value.wrappedValue) }
        }
    }

    private func load() {
        claude = CompactLimits.read("claude").map { String($0 / 1000) } ?? ""
        codex = CompactLimits.read("codex").map { String($0 / 1000) } ?? ""
    }

    private func apply(_ agent: String, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        do {
            try CompactLimits.set(agent, t.isEmpty ? "default" : (t.lowercased().hasSuffix("k") || t.lowercased().hasSuffix("m") ? t : t + "k"), why: "settings")
            note = ""
        } catch { note = "\(error)" }
        load()
    }
}
