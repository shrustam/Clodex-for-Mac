import AppKit
import Combine
import Foundation

/// Restarts at a quiet moment (owner 27.11.2026: «it restarts at the worst moment»; every build's ./run.sh and the
/// self-update quit Clodex). While Clodex is in the middle of something — a phrase heard, a request thought over, an
/// answer said, a correction, a dictation, the greeting — the file Application Support/Clodex/busy holds its pid and
/// why; run.sh waits until it is gone (at most 5 minutes). A conversation that was on comes back by itself after the
/// restart (Delegate: resume_conversation).
final class Busy {
    static let shared = Busy()
    static var file: URL { Paths.root.appendingPathComponent("busy") }
    private var watching = Set<AnyCancellable>()
    private var written: String?

    func start() {
        let talk = Conversation.shared
        let changes: [AnyPublisher<Void, Never>] = [
            talk.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            Dictation.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            KeyboardSwitch.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            Speaker.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes).debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] in self?.update() }.store(in: &watching)
        update()
    }

    private var reason: String? {
        let talk = Conversation.shared
        if talk.greeting { return "the greeting" }
        if Speaker.shared.speaking { return "speaking" }
        if talk.state == .thinking { return "thinking over a request" }
        if Brain.shared.isBusy { return "in a turn" }   // a notice's or an agent's, which the owner did not start
        if !talk.partial.isEmpty { return "hearing a phrase" }
        if talk.correcting { return "correcting" }
        // an open dictation is not busy (owner 28.11.2026: a restart brings it back); only a phrase being heard is
        if Dictation.shared.recording && Date().timeIntervalSince(Dictation.shared.heardAt) < 1.5 { return "hearing a dictated phrase" }
        if !KeyboardSwitch.shared.busyText.isEmpty { return "fixing text" }
        // a restart would lose its end, and its held task would wait for the next launch (owner 02.12.2026)
        if SessionCompact.active { return "compacting a session" }
        return nil
    }

    private func update() {
        let now = reason
        guard now != written else { return }
        written = now
        if let now {
            try? "\(ProcessInfo.processInfo.processIdentifier)\n\(now)\n".write(to: Self.file, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: Self.file)
        }
    }

    /// Something not watched by start's publishers changed (a compaction started or ended).
    func changed() { update() }

    /// The app quits: nothing to wait for any more.
    func clear() { try? FileManager.default.removeItem(at: Self.file) }
}
