import Foundation

/// The downloaded speech models in memory, one cache for the conversation and the dictation (30.11.2026: each kept
/// its own model and its own unload timer, so one model could stay in memory on one user's timer while the other's
/// unload said it was gone). A model is loaded once, by id, for whoever asks first; each user keeps its own OnnxSpeech
/// (its VAD and phrase state) over the shared weights, and Transducer.transcribe takes them in turns (its lock), so the
/// two never decode on one instance at once. One timer: a model stays while a user listens with it and leaves memory
/// UNLOAD_S after the last such user stopped; a user that lets go of its model (another one chosen, the engine off)
/// takes it out at once unless the other still holds it.
///
/// Threads: take/held/release run on the users' work queues, use on the main thread; the lock guards the tables and is
/// never held while a model loads or a user drops its OnnxSpeech. An unload calls the users' drop on this cache's own
/// queue (they wait on their work queue there), never on a user's queue.
final class SpeechModels {
    static let shared = SpeechModels()
    static let UNLOAD_S = 600.0
    /// The user drops its OnnxSpeech made with this ticket, synchronously (its work queue, not this cache's lock).
    typealias Drop = (Int) -> Void

    private struct Hold { let id: String; let ticket: Int; let drop: Drop }
    private let lock = NSLock()
    private var models: [String: Transducer] = [:]   // by model id
    private var holds: [String: Hold] = [:]          // by user ("conversation", "dictation")
    private var listening: Set<String> = []          // users listening with their model now
    private var tickets = 0
    private var unload: DispatchWorkItem?            // the main thread's
    private let queue = DispatchQueue(label: "clodex.speech-models", qos: .utility)

    /// The model for a user, loaded once for both (off the main thread: a load takes a second or two). shared: it was
    /// in memory already. The ticket marks this hold for held(_:_:) and the drop.
    func take(_ model: SpeechModel, by user: String, drop: @escaping Drop) throws -> (model: Transducer, ticket: Int, shared: Bool) {
        let ready = lock.withLock { models[model.id] }
        let transducer = try ready ?? Transducer.shared(dir: SpeechStore.dir(model), names: model.names)
        // the other user's load of the same model meanwhile gave the same instance (Transducer.shared waits for it)
        let (ticket, shared, gone): (Int, Bool, [String]) = lock.withLock {
            let shared = models[model.id] === transducer
            models[model.id] = transducer
            tickets += 1
            holds[user] = Hold(id: model.id, ticket: tickets, drop: drop)
            return (tickets, shared, sweep())
        }
        if !gone.isEmpty { unloaded(gone, reason: "another model chosen") }
        return (transducer, ticket, shared)
    }

    /// The user still holds the model of this ticket (an unload may have taken it meanwhile: then it takes it anew).
    func held(_ user: String, _ ticket: Int) -> Bool { lock.withLock { holds[user]?.ticket == ticket } }

    /// The user starts (true) or stops (false) listening with its model. Main thread. The unload counts from the last stop.
    func use(_ user: String, _ on: Bool) {
        lock.withLock { if on { listening.insert(user) } else { listening.remove(user) } }
        guard !on else { return }
        unload?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.queue.async { self?.unloadUnused() } }
        unload = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.UNLOAD_S, execute: item)
    }

    /// The user lets go of its model now, its OnnxSpeech already dropped (from its work queue): the model leaves memory
    /// unless the other user holds it.
    func release(_ user: String, reason: String) {
        let (gone, kept): ([String], [String]) = lock.withLock {
            guard let hold = holds.removeValue(forKey: user) else { return ([], []) }
            listening.remove(user)
            return (sweep(), holds.filter { $0.value.id == hold.id }.map(\.key))
        }
        if !gone.isEmpty { unloaded(gone, reason: reason) }
        else if !kept.isEmpty { Log.info("speech", "model kept", ["for": kept.sorted().joined(separator: ","), "released by": user]) }
    }

    /// UNLOAD_S after the last stop: every model no listening user holds leaves memory, its users' OnnxSpeech first.
    private func unloadUnused() {
        let dropped: [(Hold, String)] = lock.withLock {
            let busy = Set(holds.filter { listening.contains($0.key) }.map(\.value.id))
            let idle = holds.filter { !busy.contains($0.value.id) }
            for user in idle.keys { holds[user] = nil }
            return idle.map { ($0.value, $0.key) }
        }
        for (hold, _) in dropped { hold.drop(hold.ticket) }   // outside the lock: the users' work queues wait here
        let gone = lock.withLock { sweep() }
        if !gone.isEmpty {
            unloaded(gone, reason: "unused \(Int(Self.UNLOAD_S / 60)) min", users: dropped.map(\.1))
        }
    }

    /// The models no user holds leave the table (under the lock); their ids.
    private func sweep() -> [String] {
        let held = Set(holds.values.map(\.id))
        let gone = models.keys.filter { !held.contains($0) }.sorted()
        for id in gone { models[id] = nil }
        return gone
    }

    private func unloaded(_ ids: [String], reason: String, users: [String] = []) {
        var fields: [String: Any] = ["model": ids.joined(separator: ","), "reason": reason, "rss_mb": Memory.residentMB()]
        if !users.isEmpty { fields["users"] = users.sorted().joined(separator: ",") }
        Log.info("speech", "model unloaded", fields)
    }
}
