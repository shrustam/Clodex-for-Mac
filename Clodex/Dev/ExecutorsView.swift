import AppKit
import SwiftUI

/// The Executors tab (owner 27.11.2026): which agent session leads the work in which folders. Clodex tells every new
/// Claude and Codex session this list (ExecutorMap), so a task in an executor's folder goes to that executor.
struct ExecutorsView: View {
    @ObservedObject private var settings = Settings.shared
    @State private var list = ExecutorMap.load()
    @State private var sessions: [AgentSession] = []
    @State private var editing: Executor?

    var body: some View {
        Form {
            Section {
                Text("An executor is an agent session (a Claude Desktop chat or a Codex thread) that leads the work in its folders. Every new Claude and Codex session gets this list at its start, so a task in an executor's folder goes to that executor instead of being done on the side. A folder belongs to the executor with the longest matching path.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Executors") {
                if list.isEmpty {
                    Text("None yet.").foregroundStyle(.secondary)
                }
                ForEach(list) { e in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.title).bold()
                            Text(e.paths.map(ExecutorMap.tilde).joined(separator: ", ")).font(.caption)
                            Text(sessionLabel(e)).font(.caption).foregroundStyle(found(e) ? Color.secondary : Color.orange)
                        }
                        Spacer()
                        Button("Edit") { editing = e }
                        Button(role: .destructive) { list.removeAll { $0.key == e.key }; ExecutorMap.save(list) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove")
                    }
                }
                Button("Add an executor…") {
                    editing = Executor(key: "", title: "", about: "", paths: [], agent: "claude", session: "")
                }
            }
            Section("Tell agent sessions") {
                Toggle("Add the executors' hook to Claude and Codex", isOn: $settings.executorsHook)
                Text("With this on, Clodex adds one SessionStart hook to ~/.claude/settings.json and ~/.codex/hooks.json: at every session's start, resume, /clear and compaction it gives the session the list above. Your other hooks stay as they are; switching this off, an empty list or moving Clodex to the Trash takes out only Clodex's own entry. Codex runs it once its hooks are on and you trust this one. The list is kept in ~/Library/Application Support/Clodex/executors.json.")
                    .font(.caption).foregroundStyle(.secondary)
                if !HookInstaller.installedApp {
                    Text("This copy of Clodex is not in Applications, so it does not change the agents' settings.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { refresh() }
        .sheet(item: $editing) { e in
            ExecutorEditor(executor: e, sessions: sessions) { saved in
                var e = saved
                if e.key.isEmpty { e.key = ExecutorMap.key(for: e.title, in: list) }
                if let i = list.firstIndex(where: { $0.key == e.key }) { list[i] = e } else { list.append(e) }
                ExecutorMap.save(list)
                list = ExecutorMap.load()
                editing = nil
            } cancel: { editing = nil }
        }
    }

    private func refresh() {
        list = ExecutorMap.load()
        DispatchQueue.global(qos: .userInitiated).async {
            let all = Executors.quickList()
            DispatchQueue.main.async { sessions = all }
        }
    }

    private func found(_ e: Executor) -> Bool { sessions.isEmpty || sessions.contains { $0.id == e.session } }

    private func sessionLabel(_ e: Executor) -> String {
        let agent = e.agent == "codex" ? "Codex" : "Claude"
        if let s = sessions.first(where: { $0.id == e.session }) { return "\(agent): \(s.title)" }
        return sessions.isEmpty ? "\(agent): \(e.session)" : "\(agent): \(e.session) — not among this Mac's sessions of the last 30 days"
    }
}

/// One executor: its name, what it leads, its folders and its session.
struct ExecutorEditor: View {
    @State var executor: Executor
    let sessions: [AgentSession]
    let save: (Executor) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Form {
                TextField("Name", text: $executor.title)
                TextField("What it leads", text: $executor.about, axis: .vertical).lineLimit(1...4)
                Section("Folders") {
                    ForEach(Array(executor.paths.enumerated()), id: \.offset) { i, path in
                        HStack {
                            Text(ExecutorMap.tilde(path)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button { executor.paths.remove(at: i) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help("Remove the folder")
                        }
                    }
                    Button("Add a folder…") { addFolder() }
                }
                Section("Session") {
                    Picker("Agent session", selection: $executor.session) {
                        Text("Choose a session…").tag("")
                        if !executor.session.isEmpty && !sessions.contains(where: { $0.id == executor.session }) {
                            Text(executor.session).tag(executor.session)
                        }
                        ForEach(sessions) { s in
                            Text("\(s.title) · \(s.kind == .claude ? "Claude" : "Codex")").tag(s.id)
                        }
                    }
                    .onChange(of: executor.session) { _, id in
                        if let s = sessions.first(where: { $0.id == id }) { executor.agent = s.kind.rawValue }
                    }
                    if sessions.isEmpty { Text("Looking for this Mac's sessions…").font(.caption).foregroundStyle(.secondary) }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save") {
                    var e = executor
                    e.title = e.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    e.about = e.about.trimmingCharacters(in: .whitespacesAndNewlines)
                    save(e)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(executor.title.trimmingCharacters(in: .whitespaces).isEmpty || executor.paths.isEmpty || executor.session.isEmpty)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(width: 520, height: 520)
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = ExecutorMap.tilde(url.path)
            if !executor.paths.contains(path) { executor.paths.append(path) }
        }
    }
}
