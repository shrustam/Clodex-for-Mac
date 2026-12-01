import CryptoKit
import Foundation

// MCP servers for Clodex's model (owner 27.11.2026): a server list with keys in the encrypted secrets file,
// each tool off, on demand (by name through call_tool: fewer input tokens) or always sent in full — the user's choice,
// no tool name treated apart (owner 02.12.2026: «web_search and web_fetch in full looks fitted to my servers»). A whole
// server is turned off and on
// again too (owner 02.12.2026): an off one is neither asked for its tools nor called, its settings and key stay.

/// An MCP tool of a server: its name, description and input schema (JSON Schema) as tools/list gives them.
struct McpTool: Equatable {
    let name: String
    let description: String
    let schema: [String: Any]
    static func == (a: McpTool, b: McpTool) -> Bool { a.name == b.name && a.description == b.description }
}

/// An MCP server: its address, the name it gave (serverInfo), the tools turned off, whether the whole server is off;
/// its key is in the encrypted secrets file.
struct McpServer: Codable, Identifiable, Equatable {
    let id: String
    let url: String
    var name: String = ""
    var off: [String] = []
    var disabled: Bool?     // optional: rows saved before 02.12.2026 have none (on)
    var full: [String]?     // tools always sent in full; the rest on demand (optional for older rows)

    enum Mode: String, CaseIterable { case off = "Off", demand = "On demand", always = "Always" }

    func mode(_ tool: String) -> Mode { off.contains(tool) ? .off : (full ?? []).contains(tool) ? .always : .demand }

    mutating func set(_ tool: String, _ mode: Mode) {
        off.removeAll { $0 == tool }
        var f = full ?? []
        f.removeAll { $0 == tool }
        if mode == .off { off.append(tool) }
        if mode == .always { f.append(tool) }
        full = f.isEmpty ? nil : f
    }

    var on: Bool { disabled != true }

    var host: String { URL(string: url)?.host ?? url }
    var title: String { name.isEmpty ? host : name }
    private var keyName: String {
        let endpoint = SHA256.hash(data: Data(url.utf8))
        return "mcp-url:\(id):\(Data(endpoint).base64EncodedString())"
    }
    var key: String? { Keys.get(keyName) }

    func setKey(_ value: String) { Keys.set(keyName, value) }

    static let KEY = "mcp_servers"

    static func all() -> [McpServer] {
        _ = migrateKeys
        return saved()
    }

    // Bind a legacy key to its saved address only when all rows with its ID agree on that address.
    private static let migrateKeys: Void = {
        let entries = Dictionary(grouping: saved(), by: \.id)
        Keys.move(entries.compactMap { id, servers in
            guard let server = servers.first else { return nil }
            let destination = servers.allSatisfy { $0.url == server.url } ? server.keyName : nil
            return (from: "mcp:" + id, to: destination)
        })
    }()

    private static func saved() -> [McpServer] {
        guard let data = UserDefaults.standard.data(forKey: KEY),
              let list = try? JSONDecoder().decode([McpServer].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [McpServer]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: KEY)
        McpTools.shared.invalidate()
    }

    /// Whether the server answers to a name the user said: its name, its host or its title, any case.
    func named(_ said: String) -> Bool {
        let s = said.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !s.isEmpty && [name, host, title].contains { $0.lowercased() == s }
    }

    /// The list with servers turned on or off: changes — {name or host: true|false}; an unknown name or a name two
    /// servers share is an error, and nothing changes then.
    static func switched(_ changes: [String: Any], in list: [McpServer]) throws -> [McpServer] {
        var out = list
        for (said, value) in changes {
            let found = out.indices.filter { out[$0].named(said) }
            guard found.count == 1 else {
                let names = list.map(\.title).joined(separator: ", ")
                throw SelfSettings.Failure(description: found.isEmpty ? "no MCP server \(said); there are: \(names.isEmpty ? "none" : names)"
                                                                     : "\(said) names \(found.count) servers: use the host")
            }
            out[found[0]].disabled = try SelfSettings.bool(value) ? nil : true
        }
        return out
    }

    /// Turns servers on or off by name and saves (change_settings' mcp_servers_on); the switches as they now are.
    static func turn(_ changes: [String: Any]) throws -> [String: Bool] {
        let list = try switched(changes, in: all())
        save(list)
        Log.info("mcp", "switched", ["off": list.filter { !$0.on }.map(\.host).joined(separator: ",")])
        return states(list)
    }

    static func states(_ list: [McpServer] = all()) -> [String: Bool] {
        Dictionary(list.map { ($0.title, $0.on) }, uniquingKeysWith: { a, _ in a })
    }
}

/// An MCP client over Streamable HTTP: JSON-RPC POSTs to
/// the server's URL, answered as JSON or as server-sent events; initialize, then tools/list and tools/call.
final class McpClient {
    let server: McpServer
    private var sessionId: String?
    private var nextId = 1
    /// A key given directly (the --mcp-tools check), else the server's own from the secrets file.
    var key: String?
    private(set) var serverName = ""

    private final class NoCredentialRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let noCredentialRedirect = NoCredentialRedirect()

    init(_ server: McpServer) { self.server = server }

    struct Failure: Error, CustomStringConvertible { let description: String; let detail: String }

    func connect() async throws {
        let result = try await call("initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](),
                                                   "clientInfo": ["name": "Clodex", "version": Updater.version]])
        let info = result["serverInfo"] as? [String: Any]
        serverName = (info?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? info?["name"] as? String ?? ""
        _ = try? await post(["jsonrpc": "2.0", "method": "notifications/initialized"], expectAnswer: false)
    }

    func tools() async throws -> [McpTool] {
        if sessionId == nil { try await connect() }
        let result = try await call("tools/list", [:])
        return (result["tools"] as? [[String: Any]] ?? []).compactMap { t in
            guard let name = t["name"] as? String else { return nil }
            return McpTool(name: name, description: t["description"] as? String ?? "",
                           schema: t["inputSchema"] as? [String: Any] ?? ["type": "object"])
        }
    }

    /// A tool's text result; a tool's own error (isError) comes back as its text for the model to fix its arguments.
    func callTool(_ name: String, _ arguments: [String: Any]) async throws -> (text: String, isError: Bool) {
        if sessionId == nil { try await connect() }
        let result = try await call("tools/call", ["name": name, "arguments": arguments])
        let text = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        return (text, result["isError"] as? Bool ?? false)
    }

    private func call(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let id = nextId
        nextId += 1
        guard let answer = try await post(["jsonrpc": "2.0", "id": id, "method": method, "params": params], expectAnswer: true) else {
            throw Failure(description: "Server not responding", detail: "no answer to \(method)")
        }
        if let error = answer["error"] as? [String: Any] {
            throw Failure(description: error["message"] as? String ?? "MCP error", detail: String(decoding: JSON.data(error), as: UTF8.self))
        }
        return answer["result"] as? [String: Any] ?? [:]
    }

    private func post(_ body: [String: Any], expectAnswer: Bool) async throws -> [String: Any]? {
        guard let url = URL(string: server.url), url.scheme == "https" || url.host == "127.0.0.1" else {
            throw Failure(description: "Server not reachable", detail: "not an https:// address")
        }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        let credential = key ?? server.key ?? ""
        if !credential.isEmpty { request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization") }
        if let sessionId { request.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id") }
        // the caller's zone in minutes: MemoryService gives its times in it
        request.setValue("\(TimeZone.current.secondsFromGMT() / 60)", forHTTPHeaderField: "X-UTC-Offset")
        request.httpBody = JSON.data(body)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request,
                delegate: credential.isEmpty ? nil : Self.noCredentialRedirect)
        } catch let error as URLError {
            throw Failure(description: error.code == .timedOut ? "Server not responding" : "Server not reachable", detail: "\(error)")
        }
        let http = response as? HTTPURLResponse
        if let id = http?.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionId = id }
        let code = http?.statusCode ?? 0
        let text = String(decoding: data, as: UTF8.self)
        guard (200..<300).contains(code) else {
            if !credential.isEmpty, [301, 302, 303, 307, 308].contains(code) {
                throw Failure(description: "Enter the server's final URL", detail: "A request with an API key cannot follow a redirect.")
            }
            let reason = [401: "Check the API key", 403: "Check the API key"][code] ?? "HTTP \(code)"
            throw Failure(description: reason, detail: text)
        }
        guard expectAnswer else { return nil }
        if http?.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true {
            for line in text.components(separatedBy: "\n") where line.hasPrefix("data:") {
                if let json = JSON.object(Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)), json["id"] != nil {
                    return json
                }
            }
            return nil
        }
        return JSON.object(data)
    }
}

/// The MCP servers' tools for Clodex's model: listed at most every 15 minutes (the same list keeps the
/// request's start — and the subscription's cache — the same); the tools the user set to Always sent in full, the rest
/// through one call_tool with a line each.
final class McpTools {
    static let shared = McpTools()
    static let RESULT_CHARS = 30_000
    static let FRESH_S = 900.0

    private var remote: [String: (McpClient, String, McpTool)] = [:]   // our name → client, its name, tool
    private var catalog: [[String: Any]] = []
    private var loadedAt = Date.distantPast
    private let lock = NSLock()
    /// The servers the last refresh asked for their tools (ids): an off one is never among them.
    private(set) var asked: [String] = []

    func invalidate() { lock.withLock { loadedAt = .distantPast } }

    /// Lists the servers' tools when the list is older than FRESH_S (a server that fails is left out and logged; one
    /// turned off is not asked at all).
    func refresh(taken: Set<String>, servers: [McpServer] = McpServer.all()) async {
        guard lock.withLock({ Date().timeIntervalSince(loadedAt) > Self.FRESH_S }) else { return }
        var found: [String: (McpClient, String, McpTool)] = [:]
        var list: [[String: Any]] = []
        let used = servers.filter(\.on)
        for server in used {
            let client = McpClient(server)
            do {
                for tool in try await client.tools() where server.mode(tool.name) != .off {
                    let name = tool.name
                    guard found[name] == nil, !taken.contains(name), name != "call_tool" else { continue }
                    found[name] = (client, tool.name, tool)
                    list.append(["name": name, "description": tool.description, "inputSchema": tool.schema,
                                 "full": server.mode(name) == .always,
                                 "summary": String(tool.description.split(separator: ".").first ?? Substring(tool.description))])
                }
            } catch {
                Log.warn("mcp", "server unavailable", ["server": server.host, "error": "\(error)"])
            }
        }
        lock.withLock { remote = found; catalog = list; loadedAt = Date(); asked = used.map(\.id) }
        Log.info("mcp", "tools", ["count": list.count, "servers": used.count,
                                  "off": servers.filter { !$0.on }.map(\.host).joined(separator: ",")])
    }

    /// The names the model gets: the frequent ones and the rare ones inside call_tool.
    func names() -> Set<String> { lock.withLock { Set(catalog.compactMap { $0["name"] as? String }) } }

    private func signature(_ tool: [String: Any]) -> String {
        let schema = tool["inputSchema"] as? [String: Any] ?? [:]
        let required = Set(schema["required"] as? [String] ?? [])
        let props = schema["properties"] as? [String: [String: Any]] ?? [:]
        let args = props.keys.sorted().map { arg -> String in
            let choices = (props[arg]?["enum"] as? [Any]).map { ": " + $0.map { "\($0)" }.joined(separator: "|") } ?? ""
            return arg + (required.contains(arg) ? "" : "?") + choices
        }.joined(separator: ", ")
        return "\(tool["name"] ?? "")(\(args)) — \(tool["summary"] as? String ?? "")"
    }

    /// The tools sent to the model as Responses function tools: those set to Always in full, the rest in call_tool,
    /// with Clodex's own rare tools (builtIn, Brain.RARE: their rules come with their first call).
    func forModel(builtIn: [[String: Any]] = [], rulesFirst: Set<String> = []) -> [[String: Any]] {
        let catalog = lock.withLock { self.catalog }
        let frequent = catalog.filter { $0["full"] as? Bool == true }
        let rare = catalog.filter { $0["full"] as? Bool != true }
        var sent = frequent.map { ["type": "function", "name": $0["name"] ?? "", "description": $0["description"] ?? "",
                                   "parameters": $0["inputSchema"] ?? ["type": "object"], "strict": false] as [String: Any] }
        let own = builtIn.map { tool -> [String: Any] in
            ["name": tool["name"] ?? "", "inputSchema": tool["parameters"] ?? ["type": "object"],
             "summary": (rulesFirst.contains(tool["name"] as? String ?? "") ? "* " : "") + Self.firstSentence(tool["description"] as? String ?? "")]
        }
        if !rare.isEmpty || !own.isEmpty {
            var about = "More tools, by name: name — the tool, arguments — its parameters."
            if !own.isEmpty {
                about += "\nClodex's own (the first call of one marked * returns its rules and parameters instead of running it; then call it again):\n"
                    + own.map(signature).joined(separator: "\n")
            }
            if !rare.isEmpty {
                about += "\nThe user's MCP servers' (wrong parameters bring back the tool's description and schema):\n"
                    + rare.map(signature).joined(separator: "\n")
            }
            sent.append(["type": "function", "name": "call_tool", "strict": false, "description": about,
                         "parameters": ["type": "object", "properties": ["name": ["type": "string", "enum": (own + rare).compactMap { $0["name"] }],
                                                                         "arguments": ["type": "object"]],
                                        "required": ["name"], "additionalProperties": false]])
        }
        return sent
    }

    /// A description's first sentence (a catalog line), at most 160 characters.
    static func firstSentence(_ text: String) -> String {
        let end = text.range(of: ". ")?.lowerBound ?? text.endIndex
        let first = String(text[..<end])
        return first.count > 160 ? String(first.prefix(159)) + "…" : first
    }

    /// Whether the model's call is an MCP tool's; its result for the model (cut at RESULT_CHARS).
    func handles(_ name: String) -> Bool { name == "call_tool" || lock.withLock { remote[name] != nil } }

    func call(_ name: String, _ arguments: [String: Any]) async -> String {
        var name = name, args = arguments
        if name == "call_tool" {
            name = arguments["name"] as? String ?? ""
            args = arguments["arguments"] as? [String: Any] ?? [:]
        }
        guard let (client, theirs, tool) = lock.withLock({ remote[name] }) else { return "Unknown tool \(name)." }
        // turned off after the tools were listed (in this very turn): not called
        if let now = McpServer.all().first(where: { $0.id == client.server.id }), !now.on {
            Log.info("mcp", "off, not called", ["server": now.host, "tool": name])
            return "The MCP server \(now.title) is turned off; its tools are not used until the user turns it on."
        }
        do {
            let (text, isError) = try await client.callTool(theirs, args)
            if isError {
                return "Error: \(text.prefix(2000))\nThe tool: \(tool.description)\nIts schema: \(String(decoding: JSON.data(tool.schema), as: UTF8.self))"
            }
            return text.count > Self.RESULT_CHARS ? String(text.prefix(Self.RESULT_CHARS)) + "\n[cut]" : text
        } catch {
            return "The MCP server \(client.server.title) failed: \(error)"
        }
    }
}
