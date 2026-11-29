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
        // a panel, not a plain window (owner 28.11.2026: shown over a full-screen app): macOS lets a regular app's
        // panel onto another app's full-screen Space, as the floating button's; it does not activate the app, so the
        // user's full-screen app stays where it is
        let window = ActivatingPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 652),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentViewController = host
        window.title = "Clodex"
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.hidesOnDeactivate = false
        window.isFloatingPanel = false
        window.becomesKeyOnlyIfNeeded = false
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("ClodexSettings")
        return window
    }
}

/// A panel that makes Clodex the active app once the user works in it (owner 29.11.2026: in a panel that left Clodex
/// inactive the settings' pop-up lists did not open). Shown, it still does not activate Clodex by itself, so the
/// user's full-screen app stays where it is; a click, a key or the panel made key does.
///
/// owner 29.11.2026, again: the lists still did not open. Activating on the click is asynchronous: the pop-up button
/// started its menu while Clodex was still inactive, and the activation that came a moment later closed it. Now the
/// first press in an inactive Clodex waits for the activation (at most 0.4 s) and only then reaches the control, with
/// what followed it (the release, keys); the drags in between are dropped. The log tells how it went.
final class ActivatingPanel: NSPanel {
    private static let PRESSES: Set<NSEvent.EventType> = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
    private static let FOLLOWING: Set<NSEvent.EventType> = [.leftMouseUp, .rightMouseUp, .otherMouseUp, .keyDown, .keyUp, .flagsChanged]
    private var held: [NSEvent] = []

    override func sendEvent(_ event: NSEvent) {
        if !held.isEmpty {
            if Self.FOLLOWING.contains(event.type) { held.append(event) }
            return
        }
        guard !NSApp.isActive, Self.PRESSES.contains(event.type) else { return super.sendEvent(event) }
        held = [event]
        Self.accessoryOverFullScreen()
        let started = Date()
        var observer: NSObjectProtocol?
        let release: (String) -> Void = { [weak self] how in
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let self, !self.held.isEmpty else { return }
            let events = self.held
            self.held = []
            Log.info("window", "press in inactive Clodex", ["how": how, "ms": Int(Date().timeIntervalSince(started) * 1000),
                                                             "accessory": Self.accessory])
            events.dropFirst().forEach { NSApp.postEvent($0, atStart: false) }   // queued first: the control's tracking reads them
            self.pass(events[0])
        }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { release("activated") }   // after AppKit has made this panel key
        }
        Self.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { release(NSApp.isActive ? "activated late" : "not activated") }
    }

    private func pass(_ event: NSEvent) { super.sendEvent(event) }

    override func becomeKey() {
        super.becomeKey()
        if !NSApp.isActive { Self.activate() }
    }

    /// macOS 14's cooperative activate() may be declined while another app is in front; the older call is not
    private static func activate() { NSApp.activate(ignoringOtherApps: true) }

    /// owner 29.11.2026: «the lists open over the desktop, not over a full-screen app». An app with a Dock icon (a
    /// regular one) gets no menus on another app's full-screen Space; an accessory app does. So over a full-screen
    /// Space Clodex is an accessory app while the user works in its panel (the Dock is hidden there anyway), and a
    /// regular one again once it is no longer active.
    private(set) static var accessory = false
    private static func accessoryOverFullScreen() {
        guard NSApp.activationPolicy() == .regular, Spaces.fullScreen else { return }
        NSApp.setActivationPolicy(.accessory)
        accessory = true
        guard back == nil else { return }
        back = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            guard accessory else { return }
            accessory = false
            NSApp.setActivationPolicy(.regular)
        }
    }
    private static var back: NSObjectProtocol?
}

/// The Space on the screen, from WindowServer (its private calls, as yabai): a full-screen app's Space or not.
enum Spaces {
    static var fullScreen: Bool { CGSSpaceGetType(CGSMainConnectionID(), CGSGetActiveSpace(CGSMainConnectionID())) == 4 }
}

final class Delegate: NSObject, NSApplicationDelegate {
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
        _ = Keys.get("claude_token")   // the sign-ins are read (and moved from the former places) before anything else
        Extensions.all.forEach { $0.start() }
        Busy.shared.start()
        PointerColors.giveBack()   // the user's pointer colors, if a crash left Clodex's on
        Crashes.reportPrevious()
        Executors.suggestOnce()   // «Clodex fixes»: the session that installed Clodex, on a new install
        StatusIcon.shared.apply()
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
        let window = UserDefaults.standard.double(forKey: "resume_window")
        UserDefaults.standard.removeObject(forKey: "resume_window")
        if window > 0, Date().timeIntervalSince1970 - window < 300 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppLog.write("settings window back after the restart"); Self.showMain(quiet: true) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Dictation.shared.resumeAfterRestart() }
        let resume = UserDefaults.standard.double(forKey: "resume_conversation")
        UserDefaults.standard.removeObject(forKey: "resume_conversation")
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
        Updater.shared.start()
        Uninstall.watchTrash()
        HookInstaller.sync()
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

    /// The settings window to the front, made first when there is none yet (MainWindow).
    /// quiet (the window back after a restart): shown where it was, without taking the user's screen or focus
    /// (owner 28.11.2026: a restart must not throw him out of a full-screen app). Otherwise (a click, Clodex showing a
    /// setting to fix): over whatever is in front, a full-screen app's Space included — a regular app's window does
    /// not go there by .moveToActiveSpace, so it joins all Spaces for a moment and then stays where it was shown.
    static func showMain(quiet: Bool = false) {
        let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) ?? MainWindow.make()
        keepFrame(window)
        window.deminiaturize(nil)
        if quiet {
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.orderFront(nil)
        } else {
            window.orderOut(nil)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.level = .floating            // over the full-screen app for a moment, then a normal window
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                window.level = .normal
                window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]   // now it stays on this Space
            }
        }
        AppLog.write("show window\(quiet ? " quietly" : ""): " + NSApp.windows.map { "\($0.identifier?.rawValue ?? "-") visible=\($0.isVisible)" }
            .joined(separator: ", "))
    }

    /// `Clodex --show-settings` from another process (a check, an agent): the running app shows its window.
    static let SHOW = Notification.Name("Clodex.showSettings")

    func applicationWillTerminate(_ notification: Notification) {
        if Conversation.shared.active { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "resume_conversation") }
        // the settings window open at a restart opens again, on its tab (MainView keeps the tab)
        if NSApp.windows.contains(where: { $0.identifier?.rawValue == "main" && $0.isVisible }) {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "resume_window")
        }
        Busy.shared.clear()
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
            Text(Models.answering == "claude_subscription" ? "Answers through the Claude subscription"
                 : Models.answering == "chatgpt_subscription" ? "Answers through the ChatGPT subscription" : "Sign in to Claude or ChatGPT in Settings → AI")
                .font(.callout)
            ForEach(Array(Extensions.all.enumerated()), id: \.offset) { _, e in
                if let status = e.menuStatus { Divider(); status }
            }
            if !Updater.shared.status.isEmpty { Text(Updater.shared.status).font(.caption).foregroundStyle(.secondary) }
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
    /// The open tab, kept (owner 28.11.2026: after a restart the window comes back as it was, on the same tab).
    @AppStorage("settings_tab") private var tab = "General"

    private struct Page: Identifiable {
        let id: String, symbol: String, view: AnyView
    }

    private var pages: [Page] {
        [Page(id: "General", symbol: "gearshape", view: AnyView(GeneralView())),
         Page(id: "AI", symbol: "sparkles", view: AnyView(AIView())),
         Page(id: "Speech", symbol: "mic", view: AnyView(DictationView())),
         Page(id: "Corrector", symbol: "wand.and.stars", view: AnyView(CorrectorView())),
         Page(id: "Keyboard", symbol: "keyboard", view: AnyView(KeyboardView())),
         Page(id: "Executors", symbol: "person.2", view: AnyView(ExecutorsView())),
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

/// Settings → AI (owner 28.11.2026): the subscriptions with their accounts, the Assistant Prompt, the MCP servers.
struct AIView: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var claude: ClaudeSignIn
    @State private var chatgptAccount = ChatGptSignIn.shared.account
    @State private var chatgptError: String?
    @State private var code = ""
    @State private var pastedToken = ""
    @State private var tokenError: String?

    var body: some View {
        Form {
            // owner 28.11.2026: a row per subscription, ✓ on the one that answers; Strength is gone while Clodex
            // answers with the light model only
            LitSection("Provider") {
                HStack(alignment: .firstTextBaseline) {
                    mark(answering == "chatgpt_subscription")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ChatGPT subscription")
                        Text(chatgptAccount.map { "\($0) · " + (answering == "chatgpt_subscription" ? "answers now" : "signed in") } ?? "Sign in so Clodex can answer")
                            .font(.caption).foregroundStyle(.secondary)
                        if let e = chatgptError { Text(e).font(.caption).foregroundStyle(.red).lineLimit(2) }
                    }
                    Spacer()
                    if chatgptAccount != nil && answering != "chatgpt_subscription" {
                        Button("Use") { settings.provider = "chatgpt_subscription"; apply() }
                    }
                    if chatgptAccount != nil {
                        Button("Sign out") { ChatGptSignIn.shared.signOut(); chatgptAccount = nil; apply() }
                    } else {
                        Button("Sign in…") {
                            ChatGptSignIn.shared.start(from: NSApp.keyWindow) { reason in
                                chatgptError = reason
                                chatgptAccount = ChatGptSignIn.shared.account
                                // owner 28.11.2026: the subscription just signed in to answers
                                if chatgptAccount != nil { settings.provider = "chatgpt_subscription" }
                                apply()
                            }
                        }
                    }
                }
                .highlighted("provider")
                HStack(alignment: .firstTextBaseline) {
                    mark(answering == "claude_subscription")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Claude subscription")
                        Text(claude.signedIn ? (answering == "claude_subscription" ? "Signed in · answers now (Claude Sonnet through Claude Code)" : "Signed in")
                             : "Sign in so Clodex can answer")
                            .font(.caption).foregroundStyle(.secondary)
                        if let f = claude.failure { Text(f).font(.caption).foregroundStyle(.red).lineLimit(3) }
                        // owner 28.11.2026: the token belongs to Claude's row, not a row of its own
                        if !claude.signedIn && !claude.running {
                            Text("Or paste the token that `claude setup-token` printed in Terminal:").font(.caption).foregroundStyle(.secondary)
                                .padding(.top, 4)
                            // owner 28.11.2026: no Save button — a pasted token is kept at once, a typed one on Return
                            SecureField("", text: $pastedToken, prompt: Text("sk-ant-oat01-…"))
                                .labelsHidden().textFieldStyle(.roundedBorder)
                                .onSubmit { saveToken() }
                                .onChange(of: pastedToken) { old, now in
                                    tokenError = nil
                                    let t = now.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if t.count - old.count > 20 && t.hasPrefix("sk-ant-") { saveToken() }   // a paste
                                }
                            if let e = tokenError { Text(e).foregroundStyle(.red).font(.caption) }
                        }
                    }
                    Spacer()
                    if claude.signedIn && !claude.running && answering != "claude_subscription" {
                        Button("Use") { settings.provider = "claude_subscription"; apply() }
                    }
                    if claude.signedIn && !claude.running {
                        Button("Sign out") { claude.signOut(); apply() }
                    } else if !claude.running {
                        Button("Sign in…") {
                            claude.start { _ in
                                if claude.signedIn { settings.provider = "claude_subscription" }   // owner 28.11.2026
                                apply()
                            }
                        }
                    }
                }
                .highlighted("provider")
                if claude.running {
                    Text("Finish signing in in the browser. If Claude shows a code, paste it here.").font(.callout)
                    HStack {
                        TextField("Code", text: $code)
                        Button("Send") { claude.send(code: code); code = "" }
                        Button("Cancel") { claude.cancel() }
                    }
                }
            }
            SignInsSection()
            AssistantPromptSection()
            McpSections()
        }
        .formStyle(.grouped)
        .onAppear { chatgptAccount = ChatGptSignIn.shared.account }   // a sign-in changed while the window was away
    }

    private func apply() {
        Extensions.settingsChanged()
        Brain.shared.providerChanged()
    }

    /// The subscription that answers: the chosen one when signed in, else the other (Models.answering); read here so
    /// the rows follow a sign-in, a sign-out and «Use».
    private var answering: String? {
        let claudeIn = claude.signedIn, chatgptIn = chatgptAccount != nil
        if settings.provider == "chatgpt_subscription" { return chatgptIn ? "chatgpt_subscription" : claudeIn ? "claude_subscription" : nil }
        return claudeIn ? "claude_subscription" : chatgptIn ? "chatgpt_subscription" : nil
    }

    private func mark(_ on: Bool) -> some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.green : Color.secondary)
    }

    private func saveToken() {
        guard !pastedToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        tokenError = claude.save(token: pastedToken)
        pastedToken = ""
        if tokenError == nil && claude.signedIn { settings.provider = "claude_subscription" }   // owner 28.11.2026
        apply()
    }
}

/// Settings → AI → Sign-ins: where they are kept (an encrypted file, owner 29.11.2026), and why they were lost if so.
struct SignInsSection: View {
    @State private var scheme = Keys.scheme
    @State private var unreadable = Keys.unreadable

    var body: some View {
        LitSection("Sign-ins") {
            Text("Your Claude and ChatGPT sign-ins and the keys of the MCP servers you added are kept encrypted in "
                 + "~/Library/Application Support/Clodex/Secrets, "
                 + (scheme == "a key file"
                    ? "with a key beside them (this Mac has no Secure Enclave). "
                    : "with a key held by this Mac's Secure Enclave: a copy of the folder cannot be read on another Mac or from a backup. ")
                 + "Apps running as you on this Mac could still have them decrypted. macOS never asks for your password.")
                .font(.caption).foregroundStyle(.secondary)
            if let unreadable {
                Text("The saved sign-ins could not be read on this Mac: sign in again.").font(.caption).foregroundStyle(.red)
                    .help(unreadable)
            }
        }
        .onAppear { scheme = Keys.scheme; unreadable = Keys.unreadable }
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

    static func write(_ text: String) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = ISO8601DateFormatter().string(from: Date()) + " " + text + "\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }
}

/// General → Updates: the version, automatic updates from GitHub releases (Updater.swift), a check now.
struct UpdatesRow: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Toggle("Install updates automatically", isOn: $updater.auto)
        HStack {
            Text("Clodex \(Updater.version)")
            Spacer()
            Button("Check now") { updater.check(install: true) }
        }
        if !updater.status.isEmpty { Text(updater.status).font(.caption).foregroundStyle(.secondary) }
        // owner 28.11.2026: no build path here
        if Updater.source != nil {
            Text("Built from source: you and your AI agents can change it (on the branch «mine»), and updates merge new releases into your changes.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            // owner 28.11.2026: users improve their own Clodex — a ready-made app becomes a build from the source
            HStack {
                Text("A ready-made app: to change Clodex yourself or with your AI agent, build it from the source.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Make Clodex editable…") { updater.makeEditable() }.disabled(updater.converting)
            }
        }
    }
}

@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSGetActiveSpace") private func CGSGetActiveSpace(_ cid: Int32) -> UInt64
@_silgen_name("CGSSpaceGetType") private func CGSSpaceGetType(_ cid: Int32, _ space: UInt64) -> Int32
