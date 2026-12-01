import AppKit
import SwiftUI

/// Settings → AI → Dispatcher (owner 01.12.2026: in place of the Executors tab — «only the dispatcher chooses and
/// distributes»; then «move the dispatcher to the AI tab, beside the provider»): the chat that chooses where each task
/// and fix goes.
struct DispatcherSection: View {
    @ObservedObject private var settings = Settings.shared
    @State private var sessions: [AgentSession] = []
    @State private var created = ""

    var body: some View {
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
        .onAppear {
            DispatchQueue.global(qos: .userInitiated).async {
                let all = Executors.quickList()
                DispatchQueue.main.async { sessions = all }
            }
        }
    }
}

/// Settings → Agents (owner 01.12.2026: the dispatcher and the compaction limits moved to AI): the agents' hook.
struct AgentsView: View {
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        Form {
            LitSection("Agents' hook") {
                Toggle("Tell Claude and Codex sessions about Clodex", isOn: $settings.executorsHook)
                Text("While a dispatcher is set (Settings → AI), every Claude and Codex session learns at its start its own id for Clodex, so it can ask you questions and report back through Clodex, and whom to ask which session leads another project. With no dispatcher Clodex takes its hook out.")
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

/// Settings → AI, under a provider: when that agent's sessions compact their context (CompactLimits; owner 01.12.2026:
/// «beside the provider its compaction limit», and «after Set, say whether it was set»), in thousands of tokens; empty
/// — the agent's default. Read from the agent's own file when shown and after each Set, so the line says what the
/// file now holds.
struct CompactRow: View {
    let agent: String          // "claude" or "codex"
    @State private var value = ""
    @State private var result = ""
    @State private var failed = false

    private var who: String { agent == "claude" ? "Claude Code" : "Codex" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(who) sessions compact at").font(.caption).foregroundStyle(.secondary)
                TextField("", text: $value, prompt: Text("default")).labelsHidden().textFieldStyle(.roundedBorder)
                    .frame(width: 90).onSubmit(apply)
                Text("k tokens").font(.caption).foregroundStyle(.secondary)
                Button("Set", action: apply).controlSize(.small)
                Spacer()
            }
            if !result.isEmpty {
                Text(result).font(.caption).foregroundStyle(failed ? Color.red : Color.green)
            }
        }
        .padding(.leading, 26)
        .help(agent == "claude"
              ? "autoCompactWindow in ~/.claude/settings.json, at least 100k: the window a conversation compacts in. Open sessions take it at once."
              : "model_auto_compact_token_limit in ~/.codex/config.toml: the tokens at which a thread compacts. A thread takes it when it starts or resumes.")
        .onAppear { value = Self.shown(agent) }
    }

    static func shown(_ agent: String) -> String { CompactLimits.read(agent).map { String($0 / 1000) } ?? "" }

    private func apply() {
        let t = value.trimmingCharacters(in: .whitespaces)
        let typed = t.isEmpty ? "default" : (t.lowercased().hasSuffix("k") || t.lowercased().hasSuffix("m") ? t : t + "k")
        do {
            let want = try CompactLimits.set(agent, typed, why: "settings")
            let now = CompactLimits.read(agent)
            value = Self.shown(agent)
            guard now == want else {
                failed = true
                result = "Not set: \(CompactLimits.file(agent)) still says \(now.map { "\($0 / 1000)k" } ?? "default")."
                return
            }
            failed = false
            let when = agent == "claude" ? "open sessions take it at once" : "each thread takes it when it starts or resumes"
            result = "✓ Set: " + (now.map { "\(who) sessions compact at \($0 / 1000)k tokens" } ?? "\(who)'s default") + "; \(when)."
        } catch {
            failed = true
            result = "Not set: \(error)."
            value = Self.shown(agent)
        }
    }
}
