import ApplicationServices
import AppKit
import SwiftUI

/// A local extension of Clodex: code compiled in from the optional Private/Sources folder (project.yml, optional: true),
/// which the public repository does not have. It adds window tabs, a section on the General tab and lines in the menu,
/// and is started and stopped with the app. The app finds it by an Objective-C class name, so no public code names a
/// private type, and a build without the folder simply has no extensions.
protocol ClodexExtension: AnyObject {
    var tabs: [ExtensionTab] { get }
    var generalSection: AnyView? { get }
    var menuStatus: AnyView? { get }
    func start()
    func stop()
    /// The provider or a sign-in changed.
    func settingsChanged()
    /// The owner's answer to a question the extension asked (Questions.askFromExtension) — its session is
    /// «ext:<the extension's key>»: true when it was this extension's and it took the answer.
    func answered(session: String, words: String, decision: String) -> Bool
}

extension ClodexExtension {
    func answered(session: String, words: String, decision: String) -> Bool { false }
}

struct ExtensionTab {
    let title: String
    let systemImage: String
    let view: AnyView
}

/// What a Private/Sources folder declares:
/// `@objc(ClodexPrivateExtensions) final class …: NSObject, ClodexExtensionProvider`.
protocol ClodexExtensionProvider: NSObject {
    static func extensions() -> [ClodexExtension]
}

enum Extensions {
    static let all: [ClodexExtension] = {
        guard let provider = NSClassFromString("ClodexPrivateExtensions") as? ClodexExtensionProvider.Type else { return [] }
        let list = provider.extensions()
        AppLog.write("extensions: \(list.count)")
        return list
    }()

    static var tabs: [ExtensionTab] { all.flatMap(\.tabs) }
    static func settingsChanged() { all.forEach { $0.settingsChanged() } }
    static func answered(session: String, words: String, decision: String) -> Bool {
        all.contains { $0.answered(session: session, words: words, decision: decision) }
    }
}

/// The window's choices, kept in UserDefaults: the provider (owner 27.11.2026: no model typed by hand, Clodex picks it).
final class Settings: ObservableObject {
    /// The UserDefaults keys this keeps.
    enum Key {
        static let provider = "provider"
        static let menuBarIcon = "menu_bar_icon"
        static let autoCorrect = "auto_correct"
        static let metronome = "metronome"
        static let customSynthesis = "custom_synthesis"
        static let systemVoice = "system_voice"
        static let speechRate = "speech_rate"
        static let voice = "voice"
        static let executorEnabled = "executor_enabled"
        static let executorId = "executor_id"
        static let executorsHook = "executors_hook"
        static let doubleShift = "double_shift"
        static let tripleShift = "triple_shift"
        static let fnSwitch = "fn_switch"
    }

    static let shared = Settings()
    static let providers = [("claude_subscription", "Claude"), ("chatgpt_subscription", "ChatGPT")]   // a subscription or an API key
    private let defaults = UserDefaults.standard

    @Published var provider: String { didSet { defaults.set(provider, forKey: Key.provider) } }
    /// The floating button on the desktop (Voice/FloatingUI.swift); its × turns this off.
    /// The icon in the menu bar (owner 28.11.2026: the Dock icon does its job; off by default, Settings → Other).
    @Published var menuBarIcon: Bool { didSet { defaults.set(menuBarIcon, forKey: Key.menuBarIcon); StatusIcon.shared.apply() } }
    /// The corrector fixes every request before it is sent (Settings → Corrector).
    @Published var autoCorrect: Bool { didSet { defaults.set(autoCorrect, forKey: Key.autoCorrect) } }
    /// The metronome while Clodex thinks (Settings → Speech; owner 27.11.2026: a setting, not a button in the bubble).
    @Published var metronome: Bool { didSet { defaults.set(metronome, forKey: Key.metronome) } }
    /// Clodex's own Piper voice (Speech → Text to speech → Custom); off — macOS's voice.
    @Published var customSynthesis: Bool { didSet { defaults.set(customSynthesis, forKey: Key.customSynthesis) } }
    /// macOS's voice used without Custom Synthesis (an AVSpeechSynthesisVoice identifier; empty — the language's default).
    @Published var systemVoice: String { didSet { defaults.set(systemVoice, forKey: Key.systemVoice) } }
    /// The voice's speed for macOS's voice and Piper alike (owner 28.11.2026): 1 — normal, 2 — twice as fast.
    @Published var speechRate: Double { didSet { defaults.set(speechRate, forKey: Key.speechRate) } }
    static let speechRates: ClosedRange<Double> = 0.5...2.0
    /// The Piper voice's id (Speaker); the system language's by default.
    @Published var voice: String { didSet { defaults.set(voice, forKey: Key.voice) } }
    /// Clodex offers to hand a fix to the user's AI agent when something goes wrong (Developer → Clodex Developer Session, in Developer Mode).
    /// Open questions are gathered from the sessions active in these last days (owner 28.11.2026: 3 by default).
    @Published var executorEnabled: Bool { didSet { defaults.set(executorEnabled, forKey: Key.executorEnabled) } }
    /// The chosen agent session (AgentSession.id).
    @Published var executorId: String { didSet { defaults.set(executorId, forKey: Key.executorId) } }
    /// Stop words (StopWords.swift), «a; b».
    @Published var stopWords: String { didSet { defaults.set(stopWords, forKey: StopWords.KEY) } }
    /// The user allowed Clodex's SessionStart hook in Claude's and Codex's settings (Executors tab); off by default.
    @Published var executorsHook: Bool { didSet { defaults.set(executorsHook, forKey: Key.executorsHook); HookInstaller.sync() } }
    /// A double Shift retypes the selection or the last word in the other layout (Keyboard tab); off by default: it needs
    /// macOS's Accessibility access (owner 28.11.2026).
    @Published var doubleShift: Bool { didSet { defaults.set(doubleShift, forKey: Key.doubleShift); KeyboardSwitch.shared.apply() } }
    /// A double left Shift has the corrector fix the selection or the line before the cursor; off by default (owner 28.11.2026).
    @Published var tripleShift: Bool { didSet { defaults.set(tripleShift, forKey: Key.tripleShift); KeyboardSwitch.shared.apply() } }
    /// A Fn tap switches to the other keyboard layout (Keyboard tab; owner 27.11.2026).
    @Published var fnSwitch: Bool {
        didSet {
            defaults.set(fnSwitch, forKey: Key.fnSwitch)
            if fnSwitch != oldValue {
                KeyboardSwitch.systemFn(off: fnSwitch && AXIsProcessTrusted())
                DispatchQueue.main.async { Dictation.shared.apply() }   // Fn twice dictates only while Fn does not switch
            }
            KeyboardSwitch.shared.apply()
        }
    }

    init() {
        provider = defaults.string(forKey: Key.provider) ?? "claude_subscription"
        menuBarIcon = defaults.bool(forKey: Key.menuBarIcon)
        StopWords.migrate()
        stopWords = defaults.string(forKey: StopWords.KEY) ?? StopWords.DEFAULT
        autoCorrect = defaults.object(forKey: Key.autoCorrect) as? Bool ?? true   // owner 27.11.2026: on by default
        defaults.removeObject(forKey: "corrector_model")   // owner 28.11.2026: the corrector's model is always automatic
        metronome = defaults.object(forKey: Key.metronome) as? Bool ?? true
        // owner 28.11.2026: macOS always has a working voice, so nothing is downloaded until the user turns this on
        customSynthesis = defaults.bool(forKey: Key.customSynthesis)
        voice = defaults.string(forKey: Key.voice) ?? Defaults.voice
        systemVoice = defaults.string(forKey: Key.systemVoice) ?? ""
        speechRate = min(max(defaults.object(forKey: Key.speechRate) as? Double ?? 1, Settings.speechRates.lowerBound), Settings.speechRates.upperBound)
        executorEnabled = defaults.object(forKey: Key.executorEnabled) as? Bool ?? true
        executorId = defaults.string(forKey: Key.executorId) ?? ""
        executorsHook = defaults.object(forKey: Key.executorsHook) as? Bool ?? true   // on by default (owner 29.11.2026)
        doubleShift = defaults.bool(forKey: Key.doubleShift)
        tripleShift = defaults.bool(forKey: Key.tripleShift)
        fnSwitch = defaults.bool(forKey: Key.fnSwitch)
    }
}
