import SwiftUI

/// Settings → AI → MCP servers (owner 27.11.2026): a row per server — its name or host, state and a switch that turns
/// the whole server off and on again (owner 02.12.2026; an off one is not tested on opening either); opened: URL,
/// key (hidden, in the encrypted secrets file), Test connection with ✓ Connected or the reason and its details, the tools
/// each Off, On demand or Always (owner 02.12.2026), Delete; «Add a server» under the rows.
struct McpSections: View {
    @State private var servers = McpServer.all()
    @State private var open: String?
    @State private var url = ""
    @State private var key = ""
    @State private var tools: [String: [McpTool]] = [:]
    @State private var status: [String: (ok: Bool, text: String, detail: String)] = [:]
    @State private var testing: String?

    private var address: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            Section {
                if servers.isEmpty { Text("None yet.").foregroundStyle(.secondary) }
                ForEach(servers) { server in
                    DisclosureGroup(isExpanded: Binding(get: { open == server.id }, set: { $0 ? expand(server) : (open = nil) })) {
                        panel(server)
                    } label: {
                        // the whole title opens and closes it, not only the chevron (owner 27.11.2026)
                        HStack {
                            Button { open == server.id ? (open = nil) : expand(server) } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(server.title).bold().foregroundStyle(server.on ? Color.primary : Color.secondary)
                                    Text(summary(server)).font(.caption)
                                        .foregroundStyle(server.on && status[server.id]?.ok == false ? Color.orange : Color.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Toggle("On", isOn: Binding(get: { server.on }, set: { turn(server, $0) }))
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                .help(server.on ? "Turn this server off: Clodex's model stops using it" : "Turn this server on again")
                        }
                    }
                }
                Button("Add a server…") {
                    let server = McpServer(id: UUID().uuidString, url: "https://")
                    servers.append(server)
                    McpServer.save(servers)
                    expand(server)
                }
                // the caption a row at the section's end, left-aligned as every other section's (owner 02.12.2026: as a
                // footer it stood right-aligned under the section)
                Text("Tools of other services for Clodex's voice assistant: search, your notes, messengers. Each tool is Off; On demand — the assistant sees only its name and a line about it and gets the rest when it uses it, so every request stays small; or Always — its whole description goes with every request, for the tools used most.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("MCP servers")
            }
            .highlighted("MCP servers")
        }
        .onAppear {
            servers = McpServer.all()   // a server turned on or off by voice meanwhile
            servers.filter(\.on).forEach(test)
        }
    }

    private func expand(_ server: McpServer) {
        open = server.id
        url = server.url
        key = server.key ?? ""
    }

    private func summary(_ server: McpServer) -> String {
        if !server.on { return "Off: Clodex's model does not use it" }
        if testing == server.id { return "Testing…" }
        if let s = status[server.id], !s.ok { return s.text }
        if let list = tools[server.id] {
            let always = list.filter { server.mode($0.name) == .always }.count
            let on = list.filter { server.mode($0.name) != .off }.count
            return "✓ \(on) of \(list.count) tools on" + (always > 0 ? ", \(always) always sent" : "")
        }
        return server.off.isEmpty ? "All tools on" : "\(server.off.count) tools off"
    }

    @ViewBuilder private func panel(_ server: McpServer) -> some View {
        TextField("URL", text: Binding(get: { url }, set: { value in
            let enteredAddress = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if address != enteredAddress { key = enteredAddress == server.url ? (server.key ?? "") : "" }
            url = value
        }), prompt: Text("https://…/mcp")).onSubmit { saveAndTest(server) }
        SecureField("API key", text: $key, prompt: Text(address == server.url ? "optional" : "Enter the key for this URL"))
            .onSubmit { saveAndTest(server) }
        HStack {
            Button(testing == server.id ? "Testing…" : "Test connection") { saveAndTest(server) }
                .disabled(testing != nil)
            if let s = status[server.id] {
                Text(s.ok ? "✓ Connected" : s.text).foregroundStyle(s.ok ? Color.green : Color.orange)
            }
            Spacer()
            Button("Delete", role: .destructive) {
                servers.removeAll { $0.id == server.id }
                server.setKey("")
                McpServer.save(servers)
                open = nil
            }
        }
        if let s = status[server.id], !s.ok, !s.detail.isEmpty {
            Text(s.detail.prefix(600)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if let list = tools[server.id] {
            let current = servers.first { $0.id == server.id } ?? server
            ForEach(list, id: \.name) { tool in
                Picker(selection: Binding(get: { current.mode(tool.name) }, set: { setMode(server, tool.name, $0) })) {
                    ForEach(McpServer.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tool.name)
                        Text(tool.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }

    private func saveAndTest(_ server: McpServer) {
        guard let i = servers.firstIndex(where: { $0.id == server.id }) else { return }
        if server.url != address {
            // A new endpoint gets a new row identity, even if a legacy key could not be removed from disk.
            let replacement = McpServer(id: UUID().uuidString, url: address, off: servers[i].off, disabled: servers[i].disabled,
                                        full: servers[i].full)
            server.setKey("")
            servers[i] = replacement
            tools[server.id] = nil
            status[server.id] = nil
            open = replacement.id
        }
        let current = servers[i]
        current.setKey(key.trimmingCharacters(in: .whitespacesAndNewlines))
        McpServer.save(servers)
        test(current)
    }

    private func turn(_ server: McpServer, _ on: Bool) {
        guard let i = servers.firstIndex(where: { $0.id == server.id }) else { return }
        servers[i].disabled = on ? nil : true
        McpServer.save(servers)
        Log.info("mcp", on ? "server on" : "server off", ["server": server.host])
        if on { test(servers[i]) }
    }

    private func setMode(_ server: McpServer, _ name: String, _ mode: McpServer.Mode) {
        guard let i = servers.firstIndex(where: { $0.id == server.id }) else { return }
        servers[i].set(name, mode)
        McpServer.save(servers)
    }

    private func test(_ server: McpServer) {
        guard let current = servers.first(where: { $0.id == server.id }), current.url.count > 8 else { return }
        testing = server.id
        Task {
            let client = McpClient(current)
            defer { if testing == server.id { testing = nil } }
            do {
                let list = try await client.tools()
                guard let i = servers.firstIndex(where: { $0.id == server.id }) else { return }
                tools[server.id] = list
                status[server.id] = (true, "", "")
                if !client.serverName.isEmpty, servers[i].name != client.serverName {
                    servers[i].name = client.serverName
                    McpServer.save(servers)
                }
            } catch let error as McpClient.Failure {
                guard servers.contains(where: { $0.id == server.id }) else { return }
                status[server.id] = (false, error.description, error.detail)
            } catch {
                guard servers.contains(where: { $0.id == server.id }) else { return }
                status[server.id] = (false, "Failed", "\(error)")
            }
        }
    }
}
