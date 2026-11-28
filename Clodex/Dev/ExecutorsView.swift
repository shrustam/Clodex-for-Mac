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
            // owner 28.11.2026: two agents every user needs, first and alike — one for his tasks, one for Clodex's fixes
            LitSection("Your agents") {
                SessionChooser(label: "Your tasks", sessions: sessions,
                               selection: Binding(get: { list.first { $0.key == ExecutorMap.GENERAL }?.session ?? "" }, set: { setGeneral($0) }),
                               none: "Choose a session…")
                Text(list.contains(where: { $0.key == ExecutorMap.GENERAL })
                     ? "Gets what you ask Clodex to do — a question to look into, a script, a letter — unless a project's executor below leads it."
                     : "Choose the Claude chat or Codex thread that does your tasks: until then Clodex cannot pass them on.")
                    .font(.caption).foregroundStyle(list.contains(where: { $0.key == ExecutorMap.GENERAL }) ? Color.secondary : Color.orange)
                SessionChooser(label: "Clodex fixes", sessions: sessions,
                               selection: Binding(get: { settings.executorId }, set: { settings.executorId = $0; settings.executorEnabled = !$0.isEmpty; Executors.chosenByUser() }),
                               folders: ["~/Developer/Clodex-for-Mac"])
                .highlighted("fixes")
                Text(settings.executorId.isEmpty
                     ? "None: Clodex does not offer to fix itself. Choose a session — the one that installed Clodex is best."
                     : "When something of Clodex's own does not work, Clodex offers to hand the fix to it: it fixes Clodex's code and, asking you, sends a pull request — so everyone's Clodex gets better. Needs Opus or a stronger model.")
                    .font(.caption).foregroundStyle(.secondary)
                if let weak = sessions.first(where: { $0.id == settings.executorId && !$0.strong }) {
                    Text("«\(weak.title)» runs \(Executors.short(weak.model)): Clodex hands it fixes only after you switch that session to Opus or a stronger model (Claude: the chat's model menu; Codex: /model).")
                        .font(.caption).foregroundStyle(.orange)
                }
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
                Text("How: one SessionStart hook in ~/.claude/settings.json and ~/.codex/hooks.json gives the list above at every session's start, resume, /clear and compaction. Your other hooks stay as they are; switching this off, an empty list or moving Clodex to the Trash takes out only Clodex's own entry. Codex runs it once its hooks are on and you trust this one. The list is kept in ~/Library/Application Support/Clodex/executors.json.")
                    .font(.caption).foregroundStyle(.secondary)
                if !HookInstaller.installedApp {
                    Text("This copy of Clodex is not in Applications, so it does not change the agents' settings.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            LitSection("Open questions") {
                Stepper("Sessions active in the last \(settings.questionDays) " + (settings.questionDays == 1 ? "day" : "days"),
                        value: $settings.questionDays, in: 1...30)
                Text("Every 15 minutes Clodex looks at the Claude and Codex sessions changed since its last look and keeps what their agents wait for from you: only the agent's messages after your last one. Your new message in a session closes its questions. Ask Clodex «what questions are open?» to go through them one at a time.")
                    .font(.caption).foregroundStyle(.secondary)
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
                    SessionChooser(label: "Agent session", sessions: sessions, selection: $executor.session,
                                   folders: executor.paths, none: "Choose a session…")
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

/// A session picker that stays short (owner 28.11.2026: the list of a month's sessions was huge): the 8 most recent —
/// those working in the given folders first — and «More…», which opens a search over all of them.
struct SessionChooser: View {
    let label: String
    let sessions: [AgentSession]
    @Binding var selection: String
    var folders: [String] = []
    var none = "None"
    @State private var searching = false
    static let MORE = "\u{1}more"

    /// The sessions in the folders first, then the rest, each by their last work.
    private var ordered: [AgentSession] {
        let roots = folders.map(ExecutorMap.expand)
        let inside = { (s: AgentSession) in roots.contains { s.cwd == $0 || s.cwd.hasPrefix($0 + "/") } }
        return sessions.filter(inside) + sessions.filter { !inside($0) }
    }

    var body: some View {
        let short = Array(ordered.prefix(8))
        Picker(label, selection: Binding(get: { selection }, set: { if $0 == Self.MORE { searching = true } else { selection = $0 } })) {
            Text(none).tag("")
            if !selection.isEmpty && !short.contains(where: { $0.id == selection }) {
                Text(sessions.first { $0.id == selection }.map(Self.name) ?? (sessions.isEmpty ? "Loading…" : "A session not found")).tag(selection)
            }
            ForEach(short) { s in Text(Self.name(s)).tag(s.id) }
            if sessions.count > short.count { Divider(); Text("More…").tag(Self.MORE) }
        }
        .sheet(isPresented: $searching) {
            SessionSearch(sessions: ordered, selection: $selection) { searching = false }
        }
    }

    static func name(_ s: AgentSession) -> String {
        "\(s.title) · \(s.kind == .claude ? "Claude" : "Codex"), \(Executors.short(s.model))"
    }
}

/// All the sessions with a search: title, folder, agent and model, when it last worked, an open chat marked.
struct SessionSearch: View {
    let sessions: [AgentSession]
    @Binding var selection: String
    let done: () -> Void
    @State private var query = ""

    private var found: [AgentSession] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? sessions : sessions.filter { $0.title.lowercased().contains(q) || $0.cwd.lowercased().contains(q) || $0.model.lowercased().contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search by name, folder or model", text: $query).textFieldStyle(.roundedBorder)
            List(found) { s in
                Button { selection = s.id; done() } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(s.title).bold()
                            if s.kind == .claude && s.open { Text("open").font(.caption).foregroundStyle(.green) }
                            Spacer()
                            Text(s.updated, style: .relative).font(.caption).foregroundStyle(.secondary)
                        }
                        Text("\(s.kind == .claude ? "Claude" : "Codex"), \(Executors.short(s.model)) · \(ExecutorMap.tilde(s.cwd))")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(s.id == selection ? Color.accentColor.opacity(0.15) : Color.clear)
            }
            HStack { Spacer(); Button("Cancel", action: done).keyboardShortcut(.cancelAction) }
        }
        .padding(16)
        .frame(width: 560, height: 480)
    }
}
