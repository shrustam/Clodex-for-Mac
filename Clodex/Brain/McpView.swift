import SwiftUI

/// Settings → AI → MCP servers (owner 27.11.2026): a row per server — its name or host and state; opened: URL,
/// key (hidden, in the encrypted secrets file), Test connection with ✓ Connected or the reason and its details, the tools with a
/// switch each, Delete; «Add a server» under the rows.
struct McpSections: View {
    @State private var servers = McpServer.all()
    @State private var open: String?
    @State private var url = ""
    @State private var key = ""
    @State private var tools: [String: [McpTool]] = [:]
    @State private var status: [String: (ok: Bool, text: String, detail: String)] = [:]
    @State private var testing: String?

    var body: some View {
        Group {
            Section {
                if servers.isEmpty { Text("None yet.").foregroundStyle(.secondary) }
                ForEach(servers) { server in
                    DisclosureGroup(isExpanded: Binding(get: { open == server.id }, set: { $0 ? expand(server) : (open = nil) })) {
                        panel(server)
                    } label: {
                        // the whole title opens and closes it, not only the chevron (owner 27.11.2026)
                        Button { open == server.id ? (open = nil) : expand(server) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(server.title).bold()
                                Text(summary(server)).font(.caption)
                                    .foregroundStyle(status[server.id]?.ok == false ? Color.orange : Color.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("Add a server…") {
                    let server = McpServer(id: UUID().uuidString.lowercased().prefix(8).description, url: "https://")
                    servers.append(server)
                    McpServer.save(servers)
                    expand(server)
                }
            } header: {
                Text("MCP servers")
            } footer: {
                Text("Tools from other services for Clodex's model: web search and pages, your memory, messengers… A server's web_search and web_fetch go to the model in full, its other tools by name through one call_tool, so each request stays small.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .highlighted("MCP servers")
        }
        .onAppear { servers.forEach(test) }
    }

    private func expand(_ server: McpServer) {
        open = server.id
        url = server.url
        key = server.key ?? ""
    }

    private func summary(_ server: McpServer) -> String {
        if testing == server.id { return "Testing…" }
        if let s = status[server.id], !s.ok { return s.text }
        if let list = tools[server.id] {
            let on = list.filter { !server.off.contains($0.name) }.count
            return "✓ \(on) of \(list.count) tools on"
        }
        return server.off.isEmpty ? "All tools on" : "\(server.off.count) tools off"
    }

    @ViewBuilder private func panel(_ server: McpServer) -> some View {
        TextField("URL", text: $url, prompt: Text("https://…/mcp")).onSubmit { saveFields(server); test(server) }
        SecureField("API key", text: $key, prompt: Text("optional")).onSubmit { saveFields(server); test(server) }
        HStack {
            Button(testing == server.id ? "Testing…" : "Test connection") { saveFields(server); test(server) }
                .disabled(testing != nil)
            if let s = status[server.id] {
                Text(s.ok ? "✓ Connected" : s.text).foregroundStyle(s.ok ? Color.green : Color.orange)
            }
            Spacer()
            Button("Delete", role: .destructive) {
                servers.removeAll { $0.id == server.id }
                Keys.set("mcp:" + server.id, "")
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
                Toggle(isOn: Binding(get: { !current.off.contains(tool.name) }, set: { _ in flip(server, tool.name) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tool.name)
                        Text(tool.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
    }

    private func saveFields(_ server: McpServer) {
        guard let i = servers.firstIndex(where: { $0.id == server.id }) else { return }
        let clean = url.trimmingCharacters(in: .whitespaces)
        if servers[i].url != clean { servers[i].url = clean; servers[i].name = ""; tools[server.id] = nil }
        Keys.set("mcp:" + server.id, key.trimmingCharacters(in: .whitespaces))
        McpServer.save(servers)
    }

    private func flip(_ server: McpServer, _ name: String) {
        guard let i = servers.firstIndex(where: { $0.id == server.id }) else { return }
        if servers[i].off.contains(name) { servers[i].off.removeAll { $0 == name } } else { servers[i].off.append(name) }
        McpServer.save(servers)
    }

    private func test(_ server: McpServer) {
        guard let current = servers.first(where: { $0.id == server.id }), current.url.count > 8 else { return }
        testing = server.id
        Task {
            let client = McpClient(current)
            do {
                let list = try await client.tools()
                tools[server.id] = list
                status[server.id] = (true, "", "")
                if let i = servers.firstIndex(where: { $0.id == server.id }), !client.serverName.isEmpty, servers[i].name != client.serverName {
                    servers[i].name = client.serverName
                    McpServer.save(servers)
                }
            } catch let error as McpClient.Failure {
                status[server.id] = (false, error.description, error.detail)
            } catch {
                status[server.id] = (false, "Failed", "\(error)")
            }
            testing = nil
        }
    }
}
