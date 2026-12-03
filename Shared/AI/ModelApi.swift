import Foundation

/// Requests to the model: OpenAI's Responses API with the API key or
/// the ChatGPT subscription's token, streamed (each response.output_text.delta goes to onText as it comes, the answer
/// said as the model writes it — Clodex#505); a custom provider takes Chat Completions. Through the subscription the
/// function tools go in one namespace tool and the request always streams. prompt_cache_key —
/// app + "-" + the instructions' hash (owner 23.11.2026), through the subscription also in the session_id and
/// conversation_id headers. Every attempt is a row of model_usage.
enum ModelApi {
    struct ServiceError: Error, CustomStringConvertible {
        let description: String
        let body: String
        let code: Int
        /// The network failure it wraps (a URLError's code: a timeout, no connection), for saying it in plain words.
        var network: URLError.Code? = nil
        /// a failure worth one more try: the network, 408/409/429 without a spent limit, 5xx (openai_answer.transient)
        var transient: Bool {
            !limitSpent && (code == 0 || code == 408 || code == 409 || code == 429 || code >= 500)
        }
        /// A spent usage limit or quota, by HTTP or inside the stream (03.12.2026: the subscription's
        /// «subscription_sharing_usage_limit_exceeded» came as a stream error with code 0, and the owner heard
        /// «Something went wrong»).
        var limitSpent: Bool {
            let text = description + " " + body
            return text.contains("usage_limit") || text.contains("insufficient_quota")
        }
        /// When a spent limit resets, when the service says so (resets_at or resets_in_seconds); nil otherwise.
        var resets: Date? {
            func number(_ key: String) -> Double? {
                guard let r = body.range(of: "\"\(key)\"\\s*:\\s*([0-9.]+)", options: .regularExpression) else { return nil }
                return Double(body[r].split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "")
            }
            if let at = number("resets_at"), at > 0 { return Date(timeIntervalSince1970: at > 1e12 ? at / 1000 : at) }
            if let after = number("resets_in_seconds"), after > 0 { return Date().addingTimeInterval(after) }
            return nil
        }
    }

    /// The app's name in the requests: the prefix of prompt_cache_key and the namespace of the function tools through the
    /// subscription: the app's bundle name in small letters (an app may set its own).
    nonisolated(unsafe) static var app = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "app").lowercased()

    static func cacheKey(_ instructions: String) -> String {
        app + "-" + Insecure.sha1(instructions).prefix(8)
    }

    /// A Responses request; the completed response (with "output"). onText(output index, delta) while it streams.
    /// The whole request within `timeout`, the stream's last byte included (28.11.2026: a streamed answer stalled for
    /// seven minutes — URLRequest's timeout counts from the last byte the service sent, and it kept the connection open).
    static func responses(_ payload: [String: Any], profile: AiProfile, source: String, timeout: TimeInterval = 180,
                          onText: ((Int, String) -> Void)? = nil) async throws -> [String: Any] {
        try await withThrowingTaskGroup(of: [String: Any].self) { group in
            group.addTask { try await request(payload, profile: profile, source: source, timeout: timeout, onText: onText) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw ServiceError(description: "No answer from the model in \(Int(timeout)) s", body: "", code: 408)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    private static func request(_ payload: [String: Any], profile: AiProfile, source: String, timeout: TimeInterval,
                                onText: ((Int, String) -> Void)?) async throws -> [String: Any] {
        guard let key = profile.key, !key.isEmpty else {
            throw ServiceError(description: profile.provider == .chatgpt_subscription ? "Sign in with ChatGPT in Settings → AI."
                               : "Set the API key in Settings → AI.", body: "", code: 401)
        }
        var body = payload
        body["model"] = profile.model
        if !profile.effort.isEmpty { body["reasoning"] = ["effort": profile.effort] }
        body["store"] = false
        if let instructions = body["instructions"] as? String { body["prompt_cache_key"] = cacheKey(instructions) }
        let subscription = profile.provider == .chatgpt_subscription
        if subscription {
            let tools = body["tools"] as? [[String: Any]] ?? []
            let functions = tools.filter { $0["type"] as? String == "function" }
            var others = tools.filter { $0["type"] as? String != "function" }
            if !functions.isEmpty {
                others.append(["type": "namespace", "name": app, "description": app.prefix(1).uppercased() + app.dropFirst() + "'s tools.", "tools": functions])
            }
            if !tools.isEmpty { body["tools"] = others }
        }
        let stream = subscription || onText != nil
        body["stream"] = stream
        var request = URLRequest(url: URL(string: profile.base + "/responses")!, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if subscription, let cache = body["prompt_cache_key"] as? String {
            // The subscription's backend keeps a request on its cache's server by these headers (Codex's own client sends
            // its conversation's id in them), not by prompt_cache_key alone: without them 10% of the dialog's input was
            // cached, turns seconds apart missed (27.11.2026: 8 tests in a row 3/8 hits without, 8/8 with)
            request.setValue(cache, forHTTPHeaderField: "session_id")
            request.setValue(cache, forHTTPHeaderField: "conversation_id")
        }
        request.httpBody = JSON.data(body)
        // what the cache sees (owner 27.11.2026 via the daily check: the iPhone's cache share was low):
        // the key, the tools' and the start of the input's prints — a miss beside an unchanged print is the service's
        let prints = ["cache_key": body["prompt_cache_key"] as? String ?? "",
                      "tools": String(Insecure.sha1(String(decoding: JSON.data(body["tools"] ?? []), as: UTF8.self)).prefix(8)),
                      "input_start": String(Insecure.sha1(String(String(decoding: JSON.data(body["input"] ?? []), as: UTF8.self).prefix(2000))).prefix(8))]
        let started = Date()
        do {
            let result: [String: Any]
            if stream {
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code) else {
                    var text = ""
                    for try await line in bytes.lines { text += line + "\n"; if text.count > 4000 { break } }
                    throw ServiceError(description: "HTTP \(code)", body: text, code: code)
                }
                var completed: [String: Any]?
                var items: [(Int, [String: Any])] = []
                for try await line in bytes.lines {
                    guard line.hasPrefix("data:") else { continue }
                    let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if data == "[DONE]" { break }
                    guard let event = JSON.object(Data(data.utf8)) else { continue }
                    switch event["type"] as? String {
                    case "response.output_text.delta":
                        onText?(event["output_index"] as? Int ?? 0, event["delta"] as? String ?? "")
                    case "response.output_item.done":
                        if let item = event["item"] as? [String: Any] { items.append((event["output_index"] as? Int ?? items.count, item)) }
                    case "response.completed":
                        completed = event["response"] as? [String: Any]
                        // a completed response with no output (01.12.2026: the subscription's answer with a web search
                        // came so): its items as they were streamed
                        if var c = completed, (c["output"] as? [Any])?.isEmpty ?? true, !items.isEmpty {
                            c["output"] = items.sorted { $0.0 < $1.0 }.map { $0.1 }
                            completed = c
                        }
                    case "response.failed", "error":
                        // the service's own words go with it (02.12.2026: a turn failed, the log and model_usage kept only
                        // «The model failed»)
                        let failure = ((event["response"] as? [String: Any])?["error"] ?? event["error"]) as? [String: Any]
                        let why = [failure?["code"] ?? event["code"], failure?["message"] ?? event["message"]]
                            .compactMap { $0 as? String }.filter { !$0.isEmpty }.joined(separator: ": ")
                        throw ServiceError(description: "The model failed" + (why.isEmpty ? "" : ": " + String(why.prefix(300))), body: data, code: 0)
                    default: break
                    }
                }
                guard let completed else { throw ServiceError(description: "The stream ended without an answer", body: "", code: 0) }
                result = completed
            } else {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code), let json = JSON.object(data) else {
                    throw ServiceError(description: "HTTP \(code)", body: String(decoding: data.prefix(4000), as: UTF8.self), code: code)
                }
                result = json
            }
            ModelUsage.record(result, profile: profile, source: source, started: started, error: nil, prints: prints)
            return result
        } catch let error as ServiceError {
            ModelUsage.record(nil, profile: profile, source: source, started: started, error: error.description)
            throw error
        } catch {
            ModelUsage.record(nil, profile: profile, source: source, started: started, error: "\(error)")
            throw ServiceError(description: "\(error)", body: "", code: 0, network: (error as? URLError)?.code)
        }
    }

    /// What a request asks back: the reasoning to carry into the next round, and with the built-in web search the pages
    /// it read (03.12.2026: a search's answer kept only its query; a turn later the model saw its own claim with nothing
    /// behind it and disowned it as unsourced).
    static func include(web: Bool) -> [String] {
        ["reasoning.encrypted_content"] + (web ? ["web_search_call.action.sources"] : [])
    }

    /// The sites a response's web searches read and its answer cited, each once, in order (hosts without «www.»).
    static func searchedSites(_ output: [[String: Any]]) -> [String] {
        var urls: [String] = []
        for item in output {
            if item["type"] as? String == "web_search_call", let action = item["action"] as? [String: Any] {
                urls += (action["sources"] as? [[String: Any]] ?? []).compactMap { $0["url"] as? String }
                if let url = action["url"] as? String { urls.append(url) }   // a page opened
            }
            for part in item["content"] as? [[String: Any]] ?? [] {
                urls += (part["annotations"] as? [[String: Any]] ?? []).compactMap { $0["url"] as? String }
            }
        }
        var seen = Set<String>()
        return urls.compactMap { URL(string: $0)?.host?.lowercased() }
            .map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
            .filter { seen.insert($0).inserted }
    }

    /// An output item as it is kept for the next request: no status, and a search's sources left out (they are told to
    /// the model as a line of their own, Brain).
    static func kept(_ item: [String: Any]) -> [String: Any] {
        var copy = item
        copy.removeValue(forKey: "status")
        if var action = copy["action"] as? [String: Any], action["sources"] != nil {
            action.removeValue(forKey: "sources")
            copy["action"] = action
        }
        return copy
    }

    /// The text of a completed response's messages.
    static func outputText(_ response: [String: Any]) -> String {
        (response["output"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "message" }
            .flatMap { $0["content"] as? [[String: Any]] ?? [] }.compactMap { $0["text"] as? String }.joined()
    }

    /// A custom provider's Chat Completions (the test of the connection and plain questions).
    static func chat(_ messages: [[String: Any]], profile: AiProfile, source: String) async throws -> String {
        var body: [String: Any] = ["messages": messages]
        if !profile.model.isEmpty { body["model"] = profile.model }
        if !profile.effort.isEmpty { body["reasoning_effort"] = profile.effort }
        guard let url = URL(string: profile.base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions"),
              url.scheme == "https" else { throw ServiceError(description: "Set an https:// API base URL.", body: "", code: 0) }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = profile.key, !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = JSON.data(body)
        let started = Date()
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code), let json = JSON.object(data) else {
            ModelUsage.record(nil, profile: profile, source: source, started: started, error: "HTTP \(code)")
            throw ServiceError(description: "HTTP \(code)", body: String(decoding: data.prefix(4000), as: UTF8.self), code: code)
        }
        ModelUsage.record(json, profile: profile, source: source, started: started, error: nil)
        let choice = (json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        return choice?["content"] as? String ?? ""
    }

    /// Test connection (Settings → AI): a one-word request through the active profile; its text or the failure.
    static func test(_ profile: AiProfile) async throws -> String {
        if profile.provider == .custom {
            return try await chat([["role": "user", "content": "Reply with the word OK."]], profile: profile, source: "check")
        }
        let answer = try await responses(["instructions": "Reply with the word OK.", "input": "Test", "max_output_tokens": 64],
                                         profile: profile, source: "check", timeout: 60)
        return outputText(answer)
    }
}

/// One row of model_usage per attempt: the standard
/// tier's price of the reported tokens (Resources/shared/prices.json = model_usage.PRICES); NULL: an unknown model;
/// 0: the ChatGPT subscription; an attempt whose usage was lost: UNKNOWN_CALL_COST_USD, estimated.
enum ModelUsage {
    static let table: [String: Any] = {
        guard let url = Bundle.main.url(forResource: "prices", withExtension: "json", subdirectory: "shared"),
              let data = try? Data(contentsOf: url), let json = JSON.object(data) else { return [:] }
        return json
    }()
    static let COLUMNS = ["at", "end_at", "source", "provider", "model", "service_tier", "input_tokens", "cached_input_tokens",
                          "cache_write_tokens", "output_tokens", "web_search_calls", "cost_usd", "estimated", "error"]

    static func price(_ model: String, _ input: Int, _ cached: Int, _ written: Int, _ output: Int, _ searches: Int, provider: String) -> Double? {
        guard provider == "openai" else { return provider == "chatgpt" ? 0 : nil }
        guard let rates = (table["prices"] as? [String: [Double]])?[model], rates.count == 4 else { return nil }
        let web = table["web_search_usd"] as? Double ?? 0.01
        return (Double(input - cached - written) * rates[0] + Double(cached) * rates[1] + Double(written) * rates[2]
                + Double(output) * rates[3]) / 1e6 + Double(searches) * web
    }

    static func record(_ response: [String: Any]?, profile: AiProfile, source: String, started: Date, error: String?,
                       prints: [String: String] = [:]) {
        guard source != "dry-run" else { return }   // a check's turn leaves nothing on the phone (Assistant.dryRun)
        if !prints.isEmpty, let usage = response?["usage"] as? [String: Any] {
            let cached = (usage["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
            Log.info("model", "cache", (prints as [String: Any]).merging(["source": source, "input": usage["input_tokens"] as? Int ?? 0,
                                                                          "cached": cached]) { a, _ in a })
        }
        let provider = profile.provider == .chatgpt_subscription ? "chatgpt" : profile.provider == .custom ? "custom" : "openai"
        let usage = response?["usage"] as? [String: Any] ?? [:]
        let details = usage["input_tokens_details"] as? [String: Any] ?? [:]
        let incoming = usage["input_tokens"] as? Int ?? usage["prompt_tokens"] as? Int ?? 0
        let output = usage["output_tokens"] as? Int ?? usage["completion_tokens"] as? Int ?? 0
        let cached = min(incoming, details["cached_tokens"] as? Int ?? 0)
        let written = min(incoming - cached, details["cache_write_tokens"] as? Int ?? 0)
        let searches = (response?["output"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "web_search_call" }.count
        let model = response?["model"] as? String ?? profile.model
        let estimated = incoming == 0 && output == 0
        let cost = estimated ? (provider == "openai" ? table["unknown_call_cost_usd"] as? Double ?? 0.01 : price(model, 0, 0, 0, 0, 0, provider: provider))
            : price(model, incoming, cached, written, output, searches, provider: provider)
        let values: [Any?] = [Int64(started.timeIntervalSince1970 * 1000), Int64(Date().timeIntervalSince1970 * 1000), source, provider,
                              model, response?["service_tier"] as? String ?? "", incoming, cached, written, output, searches, cost,
                              estimated ? 1 : 0, error ?? ""]
        Database.shared.run("INSERT INTO model_usage(\(COLUMNS.joined(separator: ", "))) VALUES(\(COLUMNS.map { _ in "?" }.joined(separator: ", ")))",
                            values)
    }
}

import CryptoKit
enum Insecure {
    static func sha1(_ text: String) -> String {
        CryptoKit.Insecure.SHA1.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
