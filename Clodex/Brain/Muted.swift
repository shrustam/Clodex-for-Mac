import Foundation

/// Projects whose notices and open questions are not brought up until the owner asks for them (owner 30.11.2026: «close
/// the old notices about those two projects and don't read their questions until I ask» — kept only in the model's
/// context, it did not outlast the conversation). Kept in the settings; the notices tool's mute and unmute set it, the
/// owner asking about such a project lifts it. A notice's or a question's project is its session's (Notices.project).
enum Muted {
    static let KEY = "muted_projects"

    static var projects: [String] { UserDefaults.standard.stringArray(forKey: KEY) ?? [] }

    static func has(_ project: String) -> Bool {
        !project.isEmpty && projects.contains { $0.caseInsensitiveCompare(project) == .orderedSame }
    }

    /// The session's project is muted.
    static func of(session: String) -> Bool { !projects.isEmpty && has(Notices.project(session)) }

    static func set(_ project: String, _ on: Bool) {
        var list = projects.filter { $0.caseInsensitiveCompare(project) != .orderedSame }
        if on { list.append(project) }
        UserDefaults.standard.set(list, forKey: KEY)
        Log.info("notices", on ? "project muted" : "project unmuted", ["muted": list.count])
    }

    /// The line the counts end with while some project is muted, so the model knows what it does not see.
    static func line(notices: Int, questions: Int) -> String {
        guard !projects.isEmpty else { return "" }
        return " Muted until the owner asks (\(projects.joined(separator: ", "))): \(notices) notices and \(questions) open questions wait there."
    }

    /// The tool's mute and unmute: project as list names it.
    static func tool(_ action: String, project given: String) -> String {
        let project = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !project.isEmpty else { return "Name the project as notices list or open_questions list shows it." + (projects.isEmpty ? "" : " Muted now: \(projects.joined(separator: ", "))") }
        if action == "unmute" {
            guard has(project) else { return "«\(project)» is not muted." + (projects.isEmpty ? "" : " Muted: \(projects.joined(separator: ", ")).") }
            set(project, false)
            return "«\(project)» unmuted: its notices and questions are brought up again."
        }
        var known = Set(Notices.shared.waiting(withMuted: true).map { Notices.project($0.session.isEmpty ? $0.link : $0.session) })
        known.formUnion(Questions.open(withMuted: true).map { Notices.project($0.session) })
        known.formUnion(ExecutorMap.load().map(\.title))
        known.remove("")
        guard let name = known.first(where: { $0.caseInsensitiveCompare(project) == .orderedSame }) else {
            return "No project «\(project)». Projects: \(known.sorted().joined(separator: ", "))."
        }
        set(name, true)
        return "«\(name)» muted: its notices and open questions are not brought up until the owner asks for them, in later conversations too."
    }
}
