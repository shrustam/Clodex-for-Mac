import AppKit
import ServiceManagement
import SwiftUI

/// The start: a hidden check run of the binary (Cli: --transcribe, --download) or the app.
@main
enum Entry {
    static func main() {
        if Cli.run() { exit(0) }
        guard alone() else { exit(0) }
        ClodexApp.main()
    }

    /// One Clodex at a time (owner 28.11.2026: three floating buttons from extra copies): a second copy waits up to
    /// 5 s for the first to quit (a restart: run.sh, an update), else brings the first one forward and quits.
    private static func alone() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let id = Bundle.main.bundleIdentifier else { return true }
        let deadline = Date().addingTimeInterval(5)
        while true {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .filter { $0.processIdentifier != me && !$0.isTerminated }
            if others.isEmpty { return true }
            if Date() > deadline {
                AppLog.write("another Clodex runs (pid \(others[0].processIdentifier)): this copy quits")
                others[0].activate()
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
    }
}

/// Clodex for the Mac: an icon in the menu bar and one window — the AI provider (sign-in to Claude and to ChatGPT, as the
/// phone apps' Settings → AI) and the dictation, plus the tabs of local extensions (Extensions.swift).
struct ClodexApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate

    // the menu bar icon and the settings window are AppKit's (StatusIcon, MainWindow): SwiftUI's MenuBarExtra cannot
    // tell a click from a right click (owner 28.11.2026), and its Window opens only from a SwiftUI view
    var body: some Scene {
        // the Dock icon's app menu: «Settings…» (⌘,) opens Clodex's window, not SwiftUI's empty settings scene
        SwiftUI.Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { Delegate.showMain() }.keyboardShortcut(",")
                }
            }
    }
}

/// The menu bar icon (the owner's icon, 26.11.2026; it stays while dictating — owner 28.11.2026: no microphone of
/// Clodex's own there, the colored pointer shows the dictation). A click opens the settings window, a right click (or
/// a Control-click) the menu (owner 28.11.2026), shown in a popover under the icon.
final class StatusIcon: NSObject {
    static let shared = StatusIcon()
    private var item: NSStatusItem?
    private var popover: NSPopover?

    /// Shown or taken away by the setting (Settings → Other).
    func apply() {
        if Settings.shared.menuBarIcon { install() } else if let item {
            popover?.performClose(nil)
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    private func install() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(named: "MenuIcon")
        item.button?.toolTip = "Clodex: click for settings, right-click for the menu"
        item.button?.target = self
        item.button?.action = #selector(clicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        self.item = item
        AppLog.write("menu bar icon shown")
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu(from: sender)
        } else {
            popover?.performClose(nil)
            Delegate.showMain()
        }
    }

    private func showMenu(from button: NSStatusBarButton) {
        if let popover, popover.isShown { popover.performClose(nil); return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MenuView(close: { [weak self] in self?.popover?.performClose(nil) })
            .environmentObject(Settings.shared))
        self.popover = popover
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
}

/// The settings window, an AppKit window around MainView (it was SwiftUI's Window scene «main»; the id stays).
enum MainWindow {
    static func make() -> NSWindow {
        let host = NSHostingController(rootView: MainView().environmentObject(Settings.shared)
            .environmentObject(ClaudeSignIn.shared).frame(minWidth: 740, minHeight: 620))
        // a regular window on a desktop (owner 29.11.2026: shown over full-screen apps, its pop-up lists did not open)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 652),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.contentViewController = host
        window.title = "Clodex"
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("ClodexSettings")
        return window
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    /// The UserDefaults keys this keeps.
    enum Key {
        static let resumeWindow = "resume_window"
        static let resumeConversation = "resume_conversation"
    }

    /// A launch shows only the floating button (owner 27.11.2026: «only the menu button, not the settings window»);
    /// the window opens from the menu, or when the running app is opened again.
    static var openOnLaunch = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = Extensions.all   // before the first journal line: an extension may move the journal
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.showMain()
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Crashes.keepPreviousSignal()
        Crashes.install()   // a crash writes its cause; the next launch tells the owner (owner 28.11.2026)
        _ = Keys.get("chatgpt_session")   // the sign-ins are read (and moved from the former places) before anything else
        _ = ClaudeSignIn.shared           // the former setup-token removed, the CLI's own sign-in asked for
        Extensions.all.forEach { $0.start() }
        Busy.shared.start()
        PointerColors.giveBack()   // the user's pointer colors, if a crash left Clodex's on
        BackgroundPointer.allow()   // the dialog's corner shows the resize pointer though Clodex is never active
        Crashes.reportPrevious()
        StatusIcon.shared.apply()
        // the speech catalogs as the repository's main has them (owner 30.11.2026), once the start has settled
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { Catalogs.refresh() }
        // owner 29.11.2026: after a click in Clodex's window the layout switched back to Russian and Clodex kept hearing
        // English — AppKit holds distributed notifications (the layout's change among them) while the app is inactive,
        // and Clodex is inactive nearly always; they are delivered at once instead
        DistributedNotificationCenter.default().suspended = false
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { DistributedNotificationCenter.default().suspended = false }
        }
        DistributedNotificationCenter.default().addObserver(forName: Self.SHOW, object: nil, queue: .main) { note in
            if note.userInfo?["welcome"] != nil { Welcome.show(); return }
            if let section = note.userInfo?["section"] as? String, let tab = note.userInfo?["tab"] as? String {
                Highlight.shared.show(section, tab: tab)
            } else { Self.showMain() }
        }
        Welcome.showOnce()
        FloatingUI.watchCopy()   // ⌘C/⌘A in the settings and the bubbles: the app has no Edit menu
        // a conversation that was on before a restart (a build, an update) comes back by itself
        let window = UserDefaults.standard.double(forKey: Key.resumeWindow)
        UserDefaults.standard.removeObject(forKey: Key.resumeWindow)
        if window > 0, Date().timeIntervalSince1970 - window < 300 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppLog.write("settings window back after the restart"); Self.showMain(quiet: true) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Dictation.shared.resumeAfterRestart() }
        let resume = UserDefaults.standard.double(forKey: Key.resumeConversation)
        UserDefaults.standard.removeObject(forKey: Key.resumeConversation)
        if resume > 0, Date().timeIntervalSince1970 - resume < 300 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                AppLog.write("conversation resumed after the restart")
                Conversation.shared.start()
            }
        }
        FloatingUI.shared.apply()
        Brain.shared.attach()
        Notices.shared.start()
        QuestionScan.shared.start()
        SessionWatch.shared.start()
        Updater.shared.start()
        Conversation.shared.restoreChoices()   // the answers to click, while their question is still the last line
        Uninstall.watchTrash()
        HookInstaller.sync()
        Watch.resume()   // a watching's end told on time (or one that ended while Clodex was off); a Codex thread's goes on
        KeyboardSwitch.shared.apply()
        Dictation.shared.apply()
        AppLog.write("launched, open window: \(Self.openOnLaunch)")
        if Self.openOnLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Self.showMain() }
        }
    }

    /// The window's size and place are kept under one name and come back each time it opens (owner 28.11.2026: «each
    /// time the settings window opens it comes back as it was»; the tab is kept by MainView).
    private static func keepFrame(_ window: NSWindow) {
        guard window.frameAutosaveName != "ClodexSettings" else { return }
        window.setFrameUsingName("ClodexSettings")
        window.setFrameAutosaveName("ClodexSettings")
    }

    /// The settings window to the front, made first when there is none yet (MainWindow): a regular window on a
    /// desktop, macOS shows its Space. quiet (the window back after a restart): shown where it was, without taking
    /// the user's screen or focus (owner 28.11.2026: a restart must not throw him out of a full-screen app).
    static func showMain(quiet: Bool = false) {
        let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) ?? MainWindow.make()
        keepFrame(window)
        window.deminiaturize(nil)
        if quiet {
            window.orderFront(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)   // macOS 14's activate() may be declined while another app is in front
            window.makeKeyAndOrderFront(nil)
        }
        AppLog.write("show window\(quiet ? " quietly" : ""): " + NSApp.windows.map { "\($0.identifier?.rawValue ?? "-") visible=\($0.isVisible)" }
            .joined(separator: ", "))
    }

    /// `Clodex --show-settings` from another process (a check, an agent): the running app shows its window.
    static let SHOW = Notification.Name("Clodex.showSettings")

    func applicationWillTerminate(_ notification: Notification) {
        if Conversation.shared.active { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Key.resumeConversation) }
        // the settings window open at a restart opens again, on its tab (MainView keeps the tab)
        if NSApp.windows.contains(where: { $0.identifier?.rawValue == "main" && $0.isVisible }) {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Key.resumeWindow)
        }
        Busy.shared.clear()
        MainActor.assumeIsolated { Brain.shared.keep(now: true) }   // the last turn's context, written before quitting
        Dictation.shared.quit()
        Conversation.shared.stop("quit")
        Brain.shared.codex.stopAll()
        ClaudeProcess.terminateAll()
        Extensions.all.forEach { $0.stop() }
    }
}

struct MenuView: View {
    @EnvironmentObject var settings: Settings
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Clodex").font(.headline)
            // who answers in truth (owner 28.11.2026)
            Text(Models.answering != nil ? "Answers through \(Models.answeringLabel)" : "Sign in to Claude or ChatGPT in Settings → AI")
                .font(.callout)
            ForEach(Array(Extensions.all.enumerated()), id: \.offset) { _, e in
                if let status = e.menuStatus { Divider(); status }
            }
            UpdateStatus()
            Divider()
            HStack {
                Button("Open Clodex…") { close(); Delegate.showMain() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(12).frame(width: 380)
    }
}

/// The window: «General» (the AI provider and the Mac), «Dictation» (owner 27.11.2026), then the extensions' tabs.
struct MainView: View {
    /// The UserDefaults keys this keeps.
    enum Key {
        static let tab = "settings_tab"
    }

    /// The open tab, kept (owner 28.11.2026: after a restart the window comes back as it was, on the same tab).
    @AppStorage(Key.tab) private var tab = "General"

    private struct Page: Identifiable {
        let id: String, symbol: String, view: AnyView
    }

    private var pages: [Page] {
        [Page(id: "General", symbol: "gearshape", view: AnyView(GeneralView())),
         Page(id: "AI", symbol: "sparkles", view: AnyView(AIView())),
         // owner 30.11.2026: the Assistant Prompt, the corrector's and the watching one together
         Page(id: "Prompts", symbol: "text.quote", view: AnyView(PromptsView())),
         Page(id: "Speech", symbol: "mic", view: AnyView(DictationView())),
         // owner 30.11.2026: no Corrector tab — auto-correct is turned on and off in the bubble
         Page(id: "Keyboard", symbol: "keyboard", view: AnyView(KeyboardView())),
         // owner 01.12.2026: no Dispatcher tab — the dispatcher, the compaction limits and the agents' hook are on AI
         // owner 29.11.2026: Clodex changing itself, for developers
         Page(id: "Developer", symbol: "hammer", view: AnyView(DeveloperView())),
         // owner 29.11.2026: every permission on one tab, before Other
         Page(id: "Permissions", symbol: "lock.shield", view: AnyView(PermissionsView())),
         Page(id: "Other", symbol: "ellipsis.circle", view: AnyView(OtherView()))]
            + Extensions.tabs.map { Page(id: $0.title, symbol: $0.systemImage, view: $0.view) }
    }

    // owner 28.11.2026: the tabs as a list on the left, not along the top
    var body: some View {
        NavigationSplitView {
            List(pages, selection: Binding(get: { tab }, set: { if let id = $0 { tab = id } })) { page in
                Label(page.id, systemImage: page.symbol).tag(page.id)
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 170, max: 220)
            .toolbar(removing: .sidebarToggle)   // owner 28.11.2026: the list stays, no button to hide it
        } detail: {
            (pages.first { $0.id == tab } ?? pages[0]).view
                .textSelection(.enabled)   // owner 28.11.2026: every tab's texts can be selected and copied
        }
    }
}

/// Settings → AI (owner 28.11.2026): the providers with their sign-ins and the MCP servers (the Assistant Prompt is
/// on the Prompts tab since 30.11.2026).
/// Each provider has two ways (owner 30.11.2026, by Anthropic's and OpenAI's rules): its own sign-in — OpenAI's
/// «Continue with ChatGPT», Claude Code's own `claude auth login` — or the user's API key, used only while not signed in.
struct AIView: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var claude: ClaudeSignIn
    @State private var chatgptAccount = ChatGptSignIn.shared.account
    @State private var chatgptKey = ChatGptSignIn.shared.apiKey != nil
    @State private var chatgptError: String?
    @State private var keyFor: String?          // the provider whose API key field is open
    @State private var typedKey = ""
    @State private var keyError: String?

    var body: some View {
        Form {
            // owner 28.11.2026: a row per provider, ✓ on the one that answers
            // owner 02.12.2026: «Provider» said nothing; it picks only who answers Clodex's voice assistant
            LitSection("Voice assistant") {
                // owner 01.12.2026: no Sign-ins section; only its warning stays, when the saved sign-ins were lost
                if let unreadable = Keys.unreadable {
                    Text("The saved sign-ins could not be read on this Mac: sign in again.").font(.caption).foregroundStyle(.red)
                        .help(unreadable)
                }
                HStack(alignment: .firstTextBaseline) {
                    mark(answering == "chatgpt_subscription")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ChatGPT")
                        Text(chatgptStatus).font(.caption).foregroundStyle(.secondary)
                        if let e = chatgptError { Text(e).font(.caption).foregroundStyle(.red).lineLimit(2) }
                    }
                    Spacer()
                    if chatgptIn && answering != "chatgpt_subscription" {
                        Button("Use") { settings.provider = "chatgpt_subscription"; apply() }
                    }
                    if chatgptAccount != nil {
                        Button("Sign out") { ChatGptSignIn.shared.signOut(); chatgptAccount = nil; apply() }
                    } else {
                        // OpenAI's UI guidelines: the button says «Continue with ChatGPT»
                        Button("Continue with ChatGPT") {
                            ChatGptSignIn.shared.start(from: NSApp.keyWindow) { reason in
                                chatgptError = reason
                                chatgptAccount = ChatGptSignIn.shared.account
                                // owner 28.11.2026: the provider just signed in to answers
                                if chatgptAccount != nil { settings.provider = "chatgpt_subscription" }
                                apply()
                            }
                        }
                    }
                }
                .highlighted("provider")
                keyRow("chatgpt_subscription", has: chatgptKey, name: "OpenAI API key", prompt: "sk-…",
                       site: "platform.openai.com") { key in
                    if let key { return ChatGptSignIn.shared.save(key: key) }
                    ChatGptSignIn.shared.removeKey()
                    return nil
                }
                HStack(alignment: .firstTextBaseline) {
                    mark(answering == "claude_subscription")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Claude")
                        Text(claudeStatus).font(.caption).foregroundStyle(.secondary)
                        if let f = claude.failure { Text(f).font(.caption).foregroundStyle(.red).lineLimit(3) }
                    }
                    Spacer()
                    if claude.signedIn && !claude.running && answering != "claude_subscription" {
                        Button("Use") { settings.provider = "claude_subscription"; apply() }
                    }
                    if claude.loggedIn && !claude.running {
                        Button("Sign out") { claude.signOut { apply() } }
                    } else if !claude.running {
                        // not «Continue with Claude»: Anthropic offers no sign-in for other apps; the user signs in
                        // to Claude Code itself (owner 30.11.2026)
                        Button("Sign in to Claude Code…") {
                            claude.start { _ in
                                if claude.loggedIn { settings.provider = "claude_subscription" }   // owner 28.11.2026
                                apply()
                            }
                        }
                    }
                }
                .highlighted("provider")
                if claude.running {
                    Text(claude.needsTerminal
                         ? "Claude Code can't get the browser's answer by itself here: finish signing in in Terminal."
                         : "Finish signing in to Claude Code in the browser.").font(.callout)
                    HStack {
                        Button("Sign in in Terminal") { claude.signInInTerminal { _ in
                            if claude.loggedIn { settings.provider = "claude_subscription" }
                            apply()
                        } }
                        Button("Cancel") { claude.cancel() }
                    }
                }
                keyRow("claude_subscription", has: claude.apiKey != nil, name: "Anthropic API key", prompt: "sk-ant-api…",
                       site: "console.anthropic.com") { key in
                    if let key { return claude.save(key: key) }
                    claude.removeKey()
                    return nil
                }
                Text("The one marked ✓ answers Clodex's voice assistant; with both signed in, «Use» switches to the other. Your own Claude and Codex sessions do not change.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            // owner 02.12.2026: the compaction limits are the agents' sessions', not the assistant's: a section of their own
            LitSection("Session compaction") {
                CompactRow(agent: "codex")
                CompactRow(agent: "claude")
                Text("How large the context of your Claude Code and Codex sessions may grow before they summarize their conversation to free it. Saved in the agents' own settings; empty — their default.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DispatcherSection()
            AgentsHookSection()
            McpSections()
        }
        .formStyle(.grouped)
        .onAppear {   // a sign-in changed while the window was away
            chatgptAccount = ChatGptSignIn.shared.account
            chatgptKey = ChatGptSignIn.shared.apiKey != nil
            claude.refresh()
        }
    }

    private var chatgptIn: Bool { chatgptAccount != nil || chatgptKey }

    private var chatgptStatus: String {
        let now = answering == "chatgpt_subscription" ? " · answers now" : ""
        if let account = chatgptAccount { return "\(account) · subscription" + now }
        if chatgptKey { return "Your OpenAI API key" + now }
        return "Sign in so Clodex can answer"
    }

    private var claudeStatus: String {
        let now = answering == "claude_subscription" ? " · answers now (Claude Sonnet through Claude Code)" : ""
        if claude.loggedIn { return (claude.email.isEmpty ? "Signed in to Claude Code" : claude.email) + " · subscription" + now }
        if claude.apiKey != nil { return "Your Anthropic API key" + now }
        return "Sign in so Clodex can answer"
    }

    /// The API key line under a provider: «Use an API key…» opens a field; a kept key shows «Remove key».
    /// `change(key)` keeps it (nil: removes) and says why not.
    @ViewBuilder
    private func keyRow(_ provider: String, has: Bool, name: String, prompt: String, site: String,
                        change: @escaping (String?) -> String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(has ? "\(name) kept: used only while you're not signed in." : "Or use your own \(name) from \(site) (billed by it).")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if has {
                    Button("Remove key") { _ = change(nil); refreshKeys(); apply() }.controlSize(.small)
                } else if keyFor != provider {
                    Button("Use an API key…") { keyFor = provider; typedKey = ""; keyError = nil }.controlSize(.small)
                }
            }
            if keyFor == provider && !has {
                HStack {
                    SecureField("", text: $typedKey, prompt: Text(prompt)).labelsHidden().textFieldStyle(.roundedBorder)
                        .onSubmit { saveKey(provider, change) }
                    Button("Save") { saveKey(provider, change) }
                    Button("Cancel") { keyFor = nil; typedKey = "" }
                }
                if let e = keyError { Text(e).foregroundStyle(.red).font(.caption) }
            }
        }
        .padding(.leading, 26)
    }

    private func saveKey(_ provider: String, _ change: (String?) -> String?) {
        guard !typedKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        keyError = change(typedKey)
        typedKey = ""
        guard keyError == nil else { return }
        keyFor = nil
        refreshKeys()
        settings.provider = provider   // owner 28.11.2026: the provider just set up answers
        apply()
    }

    private func refreshKeys() {
        chatgptKey = ChatGptSignIn.shared.apiKey != nil
        claude.objectWillChange.send()
    }

    private func apply() {
        Extensions.settingsChanged()
        Brain.shared.providerChanged()
    }

    /// The provider that answers: the chosen one when signed in or with a key, else the other (Models.answering); read
    /// here so the rows follow a sign-in, a sign-out, a key and «Use».
    private var answering: String? {
        let claudeIn = claude.signedIn
        if settings.provider == "chatgpt_subscription" { return chatgptIn ? "chatgpt_subscription" : claudeIn ? "claude_subscription" : nil }
        return claudeIn ? "claude_subscription" : chatgptIn ? "chatgpt_subscription" : nil
    }

    private func mark(_ on: Bool) -> some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.green : Color.secondary)
    }
}

struct GeneralView: View {
    @EnvironmentObject var settings: Settings
    @State private var startAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            // owner 28.11.2026: the floating button and Start at login at the top, Updates last; the permissions have
            // their own tab (owner 29.11.2026)
            LitSection("Mac") {
                Text("The floating button: click — start or stop a conversation, or stop Clodex speaking; right click — menu; drag it anywhere.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Start at login", isOn: $startAtLogin)
                    .onChange(of: startAtLogin) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { startAtLogin = SMAppService.mainApp.status == .enabled }
                    }
                Text("To remove Clodex, move it from Applications to the Trash: it leaves the login items, signs out of Claude and ChatGPT and quits. Settings and downloaded models in ~/Library/Application Support/Clodex stay.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            // owner 28.11.2026: moved from the Speech tab — they belong to talking with Clodex
            LitSection("Conversation") {
                TextField("Stop words", text: $settings.stopWords, prompt: Text(StopWords.DEFAULT))
                Text("Said at the end of a phrase, a stop word sends what you said to Clodex. Variants separated by «;»; the first one shows in the bubble.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Metronome while Clodex thinks", isOn: $settings.metronome)
            }
            ForEach(Array(Extensions.all.enumerated()), id: \.offset) { _, e in
                if let section = e.generalSection { section }
            }
            LitSection("Updates") {
                UpdatesRow()
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)   // owner 27.11.2026: settings texts can be selected and copied
    }
}

/// A short journal of the app itself (launch, window, dictation): ~/Library/Logs/Clodex/app.log; an extension may keep
/// it elsewhere (set before the first line).
enum AppLog {
    static var url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Clodex/app.log")

    /// Called from the main thread and from Log's queue at once: the line is appended in one write to a file opened
    /// with O_APPEND, so two writers cannot land on the same offset (30.11.2026: a seek to the end, then a write, let
    /// the dictation's line overwrite «launched» written at the same moment).
    static func write(_ text: String) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = ISO8601DateFormatter().string(from: Date()) + " " + text + "\n"
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let bytes = Array(line.utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, bytes.count) }
    }
}

/// The menu's line about an update: its progress bar while it runs, else what the last check or update said.
struct UpdateStatus: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if let progress = updater.progress {
            ProgressView(value: progress) { Text(updater.step).font(.caption) }
        } else if !updater.problem.isEmpty {
            UpdateProblem(text: updater.problem, font: .caption)
        } else if !updater.status.isEmpty {
            Text(updater.status).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// What went wrong with an update and what to do, with a warning sign (owner 30.11.2026: a grey caption under the
/// version read like an update still running).
struct UpdateProblem: View {
    let text: String
    var font: Font = .callout

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(font)
    }
}

/// General → Updates (owner 30.11.2026): the version (main's commit this build stands on), updates from GitHub's main
/// by hand only, what is new before the update and what the last one brought (Updater.swift).
struct UpdatesRow: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        HStack {
            Text(Updater.shown).textSelection(.enabled)
            Spacer()
            if updater.busy { ProgressView().controlSize(.small) }
            if updater.available != nil { Button("Update") { updater.update() }.disabled(updater.busy) }
            Button("Check for Updates") { updater.check() }.disabled(updater.busy || Updater.source == nil)
        }
        if let progress = updater.progress {
            // owner 30.11.2026: an update shows how far it got
            ProgressView(value: progress) { Text(updater.step).font(.caption) }
        }
        if let update = updater.available {
            // owner 30.11.2026: the date, time and hash of the very version Update installs
            changes("What's new in Clodex · \(update.shown) (\(update.count) \(update.count == 1 ? "change" : "changes") in its main):", update.changes)
        } else if !updater.brought.isEmpty {
            changes("The last update brought:", updater.brought)
        }
        if !updater.problem.isEmpty { UpdateProblem(text: updater.problem) }
        if !updater.status.isEmpty { Text(updater.status).font(.caption).foregroundStyle(.secondary) }
        // owner 28.11.2026: no build path here; an app not built from its source becomes one on the Developer tab
        // (owner 30.11.2026: no line for a build from the source)
        if Updater.source == nil {
            Text("Not built from source on this Mac, so it cannot update itself: Settings → Developer builds it from its source.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func changes(_ title: String, _ points: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).textSelection(.enabled)
            ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                Text("• " + point).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

