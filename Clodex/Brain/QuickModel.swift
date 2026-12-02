import Foundation

/// The quick model's one-shot calls (the context's summary, the corrector, the suggested answers, the changelog, the open
/// questions' gathering and review, the shadow routing): Claude's quick model through ClaudeCli, or the subscription's
/// corrector model (Models.profile) with the reasoning effort the corrector kept for it. One place for what every such
/// call did on its own: the provider's choice, the effort, the one more try after a dropped connection.
enum QuickModel {
    /// The reasoning effort of a ChatGPT call.
    enum Effort {
        /// the one the corrector kept for the model (corrector_effort.<model>), else low
        case kept
        /// low, whatever the corrector kept (the suggested answers: a light question)
        case low
        /// the corrector's own: the least first (Corrector.EFFORTS), a refused one gives way to the next, the accepted
        /// one kept for the model
        case corrector
    }

    /// A plain text answer, trimmed. `warm`: Claude's next process for the same instructions is started right after
    /// (the corrector, ClaudeSpare).
    static func text(system: String, user: String, source: String, timeout: TimeInterval = 60, warm: Bool = false,
                     effort: Effort = .kept) async throws -> String {
        if Models.usesClaude { return try await ClaudeCli.text(system: system, user: user, source: source, warm: warm, timeout: timeout) }
        // a list of messages, not a lone string: the subscription's backend answers 400 «Input must be a list» (27.11.2026)
        let response = try await responses(["instructions": system, "input": [["role": "user", "content": user]]],
                                           source: source, timeout: timeout, effort: effort)
        return ModelApi.outputText(response).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A JSON answer by the schema (`name`: the schema's name in the ChatGPT request).
    static func json(system: String, user: String, schema: [String: Any], name: String, source: String,
                     timeout: TimeInterval = 60) async throws -> [String: Any] {
        if Models.usesClaude { return try await ClaudeCli.json(system: system, user: user, schema: schema, source: source, timeout: timeout) }
        let response = try await responses([
            "instructions": system, "input": [["role": "user", "content": user]],
            "text": ["format": ["type": "json_schema", "name": name, "strict": true, "schema": schema]]],
            source: source, timeout: timeout, effort: .kept)
        guard let json = JSON.object(Data(ModelApi.outputText(response).utf8)) else {
            throw ClaudeCli.Failure(description: "The model's answer was not JSON")
        }
        return json
    }

    /// The ChatGPT request with the corrector model at the effort asked for.
    private static func responses(_ payload: [String: Any], source: String, timeout: TimeInterval, effort: Effort) async throws -> [String: Any] {
        let base = try await Models.profile()
        func profile(_ effort: String) -> AiProfile {
            AiProfile(provider: base.provider, model: base.model, effort: effort, base: base.base, key: base.key)
        }
        let kept = "corrector_effort." + base.model
        switch effort {
        case .kept:
            let p = profile(UserDefaults.standard.string(forKey: kept) ?? "low")
            return try await retried(source) { try await ModelApi.responses(payload, profile: p, source: source, timeout: timeout) }
        case .low:
            let p = profile("low")
            return try await retried(source) { try await ModelApi.responses(payload, profile: p, source: source, timeout: timeout) }
        case .corrector:
            let first = Corrector.EFFORTS.firstIndex(of: UserDefaults.standard.string(forKey: kept) ?? "") ?? 0
            var last: Error?
            for e in Corrector.EFFORTS[first...] {
                let p = profile(e)
                do {
                    // the dictation waits for the corrector: a fast failure is tried again, a timeout is not waited out twice
                    let response = try await retried(source, afterTimeout: false) { try await ModelApi.responses(payload, profile: p, source: source, timeout: timeout) }
                    if UserDefaults.standard.string(forKey: kept) != e {
                        UserDefaults.standard.set(e, forKey: kept)
                        Log.info("corrector", "effort", ["model": base.model, "effort": e])
                    }
                    return response
                } catch let error as ModelApi.ServiceError where error.code == 400 && (error.body.contains("effort") || error.body.contains("reasoning")) {
                    Log.info("corrector", "effort refused", ["model": base.model, "effort": e])
                    last = error
                }
            }
            throw last ?? ModelApi.ServiceError(description: "No reasoning effort accepted", body: "", code: 400)
        }
    }

    /// A dropped or unanswered connection is tried once more, a second later, before the caller hears of it (29.11.2026:
    /// two connect timeouts in four minutes, the dialog's turn lost). ModelApi wraps the URLError in its ServiceError
    /// (30.11.2026: a catch of a bare URLError never matched). The model's own answers, 4xx and 5xx, go to the caller.
    /// `afterTimeout`: false when the caller cannot wait out a second timeout (the corrector).
    static func retried<T>(_ source: String, afterTimeout: Bool = true, _ call: () async throws -> T) async throws -> T {
        do { return try await call() }
        // the service overloaded answers at once with nothing done: tried once more too (02.12.2026: «server_is_overloaded»
        // failed a turn and the owner was asked to say it again)
        catch let e as ModelApi.ServiceError where e.network.map({
            (afterTimeout ? [.timedOut, .networkConnectionLost, .cannotConnectToHost] : [.networkConnectionLost, .cannotConnectToHost]).contains($0)
        }) == true || e.description.contains("server_is_overloaded") {
            Log.warn("brain", "model call failed, tried again", ["source": source, "error": e.network.map { "\($0.rawValue)" } ?? "overloaded"])
            try await Task.sleep(nanoseconds: 1_000_000_000)
            return try await call()
        }
    }
}
