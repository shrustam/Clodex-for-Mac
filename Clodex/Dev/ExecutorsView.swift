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
            // owner 28.11.2026: the agent every user needs, first (the developer session is on the Developer tab, 29.11.2026)
            LitSection("Your agents") {
                SessionPicker(label: "Your tasks", sessions: sessions,
                              selection: Binding(get: { list.first { $0.key == ExecutorMap.GENERAL }?.session ?? "" }, set: { setGeneral($0) }),
                              none: nil)
                Text(list.contains(where: { $0.key == ExecutorMap.GENERAL })
                     ? "Gets what you ask Clodex to do — a question to look into, a script, a letter — unless a project's executor below leads it."
                     : "Choose the Claude or Codex session that does your tasks: until then Clodex cannot pass them on.")
                    .font(.caption).foregroundStyle(list.contains(where: { $0.key == ExecutorMap.GENERAL }) ? Color.secondary : Color.orange)
            }
            .highlighted("tasks")
            LitSection("Project executors") {
                Text("Optional: a session that looks after one project. When you ask Clodex for something about that project, the task goes to this session instead of «Your tasks». Clodex tells the project by its folder; when one project's folder is inside another's, the inner one wins.")
                    .font(.caption).foregroundStyle(.secondary)
                if list.isEmpty {
                    Text("None yet.").foregroundStyle(.secondary)
                }
                ForEach(list.filter { $0.key != ExecutorMap.GENERAL }) { e in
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
                // owner 28.11.2026: the hook's switch is a row of this section, not a section of its own
                Toggle("Tell Claude and Codex sessions about them", isOn: $settings.executorsHook)
                // owner 28.11.2026: say what the hook is for, not only how it is installed
                Text("Why: when several agent sessions each lead their own project, a new session does not know about them — it would do another project's task itself, beside the session that leads it, and two sessions would edit the same files. With this on, every Claude and Codex session knows from its first message which session leads which folder: a task from another executor's folder it hands to that executor (Claude by SendMessage, Codex through Clodex) instead of doing it, and an executor knows its own area. Each project's work and its context stay in one session.")
                    .font(.caption)
                Text("How: one SessionStart hook in ~/.claude/settings.json and ~/.codex/hooks.json gives the list above at every session's start, resume, /clear and compaction; a PostToolUse hook in Claude's settings notes which session edits files in which folder (the path and the time only, kept on this Mac). Your other hooks stay as they are; switching this off, an empty list or moving Clodex to the Trash takes out only Clodex's own entry. Codex runs it once its hooks are on and you trust this one. The list is kept in ~/Library/Application Support/Clodex/executors.json.")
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

    private func setGeneral(_ id: String) {
        Executors.chosenByUser()
        list.removeAll { $0.key == ExecutorMap.GENERAL }
        if let s = sessions.first(where: { $0.id == id }) {
            list.append(Executor(key: ExecutorMap.GENERAL, title: "Everything else", about: "any task no other executor leads",
                                 paths: ["~"], agent: s.kind.rawValue, session: s.id))
        }
        ExecutorMap.save(list)
        list = ExecutorMap.load()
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
                LitSection("Folders") {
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
                LitSection("Session") {
                    // the sessions working in this executor's folders first (owner 28.11.2026)
                    SessionPicker(label: "Agent session", sessions: sessions, selection: $executor.session,
                                  folders: executor.paths, none: nil)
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
