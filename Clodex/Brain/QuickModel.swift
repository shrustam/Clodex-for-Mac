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

    /// A spent usage limit pauses the quick model's calls of that model until it resets (the service's resets_at, else
    /// PAUSE_S): each such call fails at once with the same error, no request made (owner's daily check 03.12.2026: the
    /// limit spent 03:05–04:06, the session watching failed 17 times in 18 minutes on several sessions). The owner's own
    /// turns (Brain) are not paused: he hears the limit said as such.
    static let PAUSE_S = 600.0
    private static let pauseLock = NSLock()
    nonisolated(unsafe) private static var spentUntil: [String: Date] = [:]

    /// The pause of this model, when its limit is spent: the error to fail with; nil — not paused.
    static func paused(_ key: String, now: Date = Date()) -> ModelApi.ServiceError? {
        guard let until = pauseLock.withLock({ spentUntil[key] }), until > now else { return nil }
        return ModelApi.ServiceError(description: "usage_limit: the model's usage limit is spent; its calls wait until it resets",
                                     body: "{\"resets_at\": \(Int(until.timeIntervalSince1970))}", code: 429)
    }

    /// A call's outcome for the pause: a spent limit starts it, an answer ends it.
    static func spent(_ key: String, _ error: ModelApi.ServiceError?, now: Date = Date()) {
        guard let error, error.limitSpent else { pauseLock.withLock { _ = spentUntil.removeValue(forKey: key) }; return }
        let until = max(error.resets ?? now.addingTimeInterval(PAUSE_S), now.addingTimeInterval(60))
        let started = pauseLock.withLock { () -> Bool in
            let was = spentUntil[key].map { $0 > now } ?? false
            spentUntil[key] = until
            return !was
        }
        if started { Log.warn("brain", "model limit spent: quick calls paused", ["model": key, "until": Times.local(Int64(until.timeIntervalSince1970 * 1000), "HH:mm")]) }
    }

    /// The pause's checks, without the network (`--limit-pause-test`).
    static func pauseTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append("limit pause: " + what) } }
        let key = "test/limit-pause", now = Date()
        spent(key, nil, now: now)
        expect(paused(key, now: now) == nil, "not paused before a spent limit")
        spent(key, ModelApi.ServiceError(description: "server_is_overloaded", body: "", code: 503), now: now)
        expect(paused(key, now: now) == nil, "another failure does not pause")
        spent(key, ModelApi.ServiceError(description: "subscription_sharing_usage_limit_exceeded", body: "", code: 0), now: now)
        let e = paused(key, now: now.addingTimeInterval(PAUSE_S - 5))
        expect(e?.limitSpent == true && e?.transient == false, "paused with a spent-limit error, not transient")
        expect(e?.resets.map { abs($0.timeIntervalSince(now.addingTimeInterval(PAUSE_S))) < 2 } == true, "its reset said")
        expect(paused(key, now: now.addingTimeInterval(PAUSE_S + 5)) == nil, "the pause ends by itself")
        spent(key, ModelApi.ServiceError(description: "usage_limit", body: "{\"resets_in_seconds\": 120}", code: 429), now: now)
        expect(paused(key, now: now.addingTimeInterval(100)) != nil && paused(key, now: now.addingTimeInterval(130)) == nil, "the service's reset time kept")
        spent(key, nil, now: now)
        expect(paused(key, now: now) == nil, "an answer ends the pause")
        return failed
    }

    /// The least reasoning effort the corrector found the model accepts (Corrector.EFFORTS); nil — none known yet.
    static func least(_ model: String) -> String? { UserDefaults.standard.string(forKey: keptKey(model)) }
    private static func keptKey(_ model: String) -> String { "corrector_effort." + model }

    /// The ChatGPT request with the corrector model at the effort asked for, unless its limit is spent (the pause).
    private static func responses(_ payload: [String: Any], source: String, timeout: TimeInterval, effort: Effort) async throws -> [String: Any] {
        let base = try await Models.profile()
        let key = "\(base.provider)/\(base.model)"
        if let e = paused(key) { throw e }
        do {
            let response = try await call(payload, base: base, source: source, timeout: timeout, effort: effort)
            spent(key, nil)
            return response
        } catch let e as ModelApi.ServiceError {
            spent(key, e)
            throw e
        }
    }

    private static func call(_ payload: [String: Any], base: AiProfile, source: String, timeout: TimeInterval, effort: Effort) async throws -> [String: Any] {
        func profile(_ effort: String) -> AiProfile {
            AiProfile(provider: base.provider, model: base.model, effort: effort, base: base.base, key: base.key)
        }
        let kept = keptKey(base.model)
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

    /// A dropped or unanswered connection is tried again before the caller hears of it (29.11.2026: two connect timeouts
    /// in four minutes, the dialog's turn lost), with growing waits while RETRY_S has not passed since the first try
    /// (owner 03.12.2026: the way to the service dropped for about 40 s, every request failed at once; one more try a
    /// second later failed too, and the owner heard «no connection» with his internet working). ModelApi wraps the
    /// URLError in its ServiceError (30.11.2026: a catch of a bare URLError never matched). The model's own answers, 4xx
    /// and 5xx, go to the caller. `afterTimeout`: false when the caller cannot wait (the corrector): one more try, only
    /// after a failure that came at once.
    static let RETRY_S = 30.0
    static func retried<T>(_ source: String, afterTimeout: Bool = true, _ call: () async throws -> T) async throws -> T {
        let first = Date()
        var wait = 1.0, tries = 0
        while true {
            do { return try await call() }
            // the service overloaded answers at once with nothing done: tried again too (02.12.2026: «server_is_overloaded»
            // failed a turn and the owner was asked to say it again)
            catch let e as ModelApi.ServiceError where e.network.map({
                (afterTimeout ? [.timedOut, .networkConnectionLost, .cannotConnectToHost] : [.networkConnectionLost, .cannotConnectToHost]).contains($0)
            }) == true || e.description.contains("server_is_overloaded") {
                tries += 1
                guard afterTimeout ? Date().timeIntervalSince(first) + wait < RETRY_S : tries == 1 else { throw e }
                Log.warn("brain", "model call failed, tried again", ["source": source, "error": e.network.map { "\($0.rawValue)" } ?? "overloaded",
                                                                     "try": tries + 1, "wait_s": wait])
                try await Task.sleep(nanoseconds: UInt64(wait * 1e9))
                wait = min(wait * 2.5, 8)
            }
        }
    }
}
