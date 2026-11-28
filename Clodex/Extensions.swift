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
    /// The provider, a sign-in or the template changed.
    func settingsChanged()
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
}

/// The window's choices, kept in UserDefaults: the provider and the strength template (owner 27.11.2026: no model typed
/// by hand — economy, standard or premium; the template is a ceiling, Clodex picks the model per job under it).
final class Settings: ObservableObject {
    static let shared = Settings()
    static let providers = [("claude_subscription", "Claude subscription"), ("chatgpt_subscription", "ChatGPT subscription")]
    static let templates = [("economy", "economy"), ("standard", "standard"), ("premium", "premium")]
    private let defaults = UserDefaults.standard

    @Published var provider: String { didSet { defaults.set(provider, forKey: "provider") } }
    @Published var template: String { didSet { defaults.set(template, forKey: "template") } }
    /// The floating button on the desktop (Voice/FloatingUI.swift); its × turns this off.
    @Published var floatingButton: Bool { didSet { defaults.set(floatingButton, forKey: "floating_button") } }
    /// The icon in the menu bar (owner 28.11.2026: the Dock icon does its job; off by default, Settings → Other).
    @Published var menuBarIcon: Bool { didSet { defaults.set(menuBarIcon, forKey: "menu_bar_icon"); StatusIcon.shared.apply() } }
    /// The corrector fixes every request before it is sent (Settings → Corrector).
    @Published var autoCorrect: Bool { didSet { defaults.set(autoCorrect, forKey: "auto_correct") } }
    /// The metronome while Clodex thinks (Settings → Speech; owner 27.11.2026: a setting, not a button in the bubble).
    @Published var metronome: Bool { didSet { defaults.set(metronome, forKey: "metronome") } }
    /// Clodex's own Piper voice (Speech → Text to speech → Custom); off — macOS's voice.
    @Published var customSynthesis: Bool { didSet { defaults.set(customSynthesis, forKey: "custom_synthesis") } }
    /// macOS's voice used without Custom Synthesis (an AVSpeechSynthesisVoice identifier; empty — the language's default).
    @Published var systemVoice: String { didSet { defaults.set(systemVoice, forKey: "system_voice") } }
    /// The voice's speed for macOS's voice and Piper alike (owner 28.11.2026): 1 — normal, 2 — twice as fast.
    @Published var speechRate: Double { didSet { defaults.set(speechRate, forKey: "speech_rate") } }
    static let speechRates: ClosedRange<Double> = 0.5...2.0
    /// The Piper voice's id (Speaker); the system language's by default.
    @Published var voice: String { didSet { defaults.set(voice, forKey: "voice") } }
    /// Clodex offers to hand a fix to the user's AI agent when something goes wrong (Executors → Clodex fixes).
    /// Open questions are gathered from the sessions active in these last days (owner 28.11.2026: 3 by default).
    @Published var questionDays: Int { didSet { defaults.set(questionDays, forKey: "question_days") } }
    @Published var executorEnabled: Bool { didSet { defaults.set(executorEnabled, forKey: "executor_enabled") } }
    /// The chosen agent session (AgentSession.id).
    @Published var executorId: String { didSet { defaults.set(executorId, forKey: "executor_id") } }
    /// Stop words (StopWords.swift), «a; b».
    @Published var stopWords: String { didSet { defaults.set(stopWords, forKey: StopWords.KEY) } }
    /// The user allowed Clodex's SessionStart hook in Claude's and Codex's settings (Executors tab); off by default.
    @Published var executorsHook: Bool { didSet { defaults.set(executorsHook, forKey: "executors_hook"); HookInstaller.sync() } }
    /// A double Shift retypes the selection or the last word in the other layout (Keyboard tab); off by default: it needs
    /// macOS's Accessibility access (owner 28.11.2026).
    @Published var doubleShift: Bool { didSet { defaults.set(doubleShift, forKey: "double_shift"); KeyboardSwitch.shared.apply() } }
    /// A double left Shift has the corrector fix the selection or the line before the cursor; off by default (owner 28.11.2026).
    @Published var tripleShift: Bool { didSet { defaults.set(tripleShift, forKey: "triple_shift"); KeyboardSwitch.shared.apply() } }
    /// A Fn tap switches to the other keyboard layout (Keyboard tab; owner 27.11.2026).
    @Published var fnSwitch: Bool {
        didSet {
            defaults.set(fnSwitch, forKey: "fn_switch")
            if fnSwitch != oldValue {
                KeyboardSwitch.systemFn(off: fnSwitch && AXIsProcessTrusted())
                DispatchQueue.main.async { Dictation.shared.apply() }   // Fn twice dictates only while Fn does not switch
            }
            KeyboardSwitch.shared.apply()
        }
    }

    init() {
        provider = defaults.string(forKey: "provider") ?? "claude_subscription"
        template = defaults.string(forKey: "template") ?? "standard"
        floatingButton = defaults.object(forKey: "floating_button") as? Bool ?? true
        menuBarIcon = defaults.bool(forKey: "menu_bar_icon")
        questionDays = defaults.object(forKey: "question_days") as? Int ?? 3
        stopWords = defaults.string(forKey: StopWords.KEY) ?? StopWords.DEFAULT
        autoCorrect = defaults.object(forKey: "auto_correct") as? Bool ?? true   // owner 27.11.2026: on by default
        defaults.removeObject(forKey: "corrector_model")   // owner 28.11.2026: the corrector's model is always automatic
        metronome = defaults.object(forKey: "metronome") as? Bool ?? true
        // owner 28.11.2026: macOS always has a working voice, so nothing is downloaded until the user turns this on
        customSynthesis = defaults.bool(forKey: "custom_synthesis")
        voice = defaults.string(forKey: "voice") ?? Defaults.voice
        systemVoice = defaults.string(forKey: "system_voice") ?? ""
        speechRate = min(max(defaults.object(forKey: "speech_rate") as? Double ?? 1, Settings.speechRates.lowerBound), Settings.speechRates.upperBound)
        executorEnabled = defaults.object(forKey: "executor_enabled") as? Bool ?? true
        executorId = defaults.string(forKey: "executor_id") ?? ""
        executorsHook = defaults.bool(forKey: "executors_hook")
        doubleShift = defaults.bool(forKey: "double_shift")
        tripleShift = defaults.bool(forKey: "triple_shift")
        fnSwitch = defaults.bool(forKey: "fn_switch")
    }
}
