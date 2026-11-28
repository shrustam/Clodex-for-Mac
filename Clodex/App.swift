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

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(Settings.shared)
        } label: {
            MenuLabel()
        }
        .menuBarExtraStyle(.window)
        Window("Clodex", id: "main") {
            MainView().environmentObject(Settings.shared)
                .environmentObject(ClaudeSignIn.shared).frame(minWidth: 560, minHeight: 620)
        }
        .defaultLaunchBehavior(.suppressed)
    }
}

/// The menu bar icon's clicks (owner 28.11.2026): a click opens the settings window, a right click the menu. SwiftUI's
/// MenuBarExtra opens its menu on any left press of its status item (a window of class NSStatusBarWindow); a local
/// monitor takes that press for the window and turns a right press into the left one the menu answers.
enum StatusClicks {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            guard let window = event.window, String(describing: type(of: window)).contains("StatusBarWindow") else { return event }
            if event.type == .leftMouseDown && !event.modifierFlags.contains(.control) {
                Delegate.showMain()
                return nil
            }
            // a right click (or a Control-click): the menu
            return NSEvent.mouseEvent(with: .leftMouseDown, location: event.locationInWindow, modifierFlags: [],
                                      timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                      eventNumber: event.eventNumber, clickCount: 1, pressure: 1) ?? event
        }
    }
}

/// The menu bar picture (the owner's icon, 26.11.2026; it stays while dictating — owner 28.11.2026: no microphone of
/// Clodex's own there, the colored pointer shows the dictation). This view lives as
/// long as the app, so it also opens the window on launch and when the app is opened again (owner: open the window when the
/// app is started).
struct MenuLabel: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image("MenuIcon")
            .onAppear {
                Delegate.openMain = { openWindow(id: "main"); NSApp.activate() }
                AppLog.write("menu bar label appeared")
            }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    static var openMain: (() -> Void)?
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
        Extensions.all.forEach { $0.start() }
        Busy.shared.start()
        PointerColors.giveBack()   // the user's pointer colors, if a crash left Clodex's on
        Crashes.reportPrevious()
        Executors.suggestOnce()   // «Clodex fixes»: the session that installed Clodex, on a new install
        StatusClicks.install()
        FloatingUI.watchCopy()   // ⌘C/⌘A in the settings and the bubbles: the app has no Edit menu
        // a conversation that was on before a restart (a build, an update) comes back by itself
        let window = UserDefaults.standard.double(forKey: "resume_window")
        UserDefaults.standard.removeObject(forKey: "resume_window")
        if window > 0, Date().timeIntervalSince1970 - window < 300 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppLog.write("settings window back after the restart"); Self.showMain() }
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
        Updater.shared.start()
        Uninstall.watchTrash()
        HookInstaller.sync()
        KeyboardSwitch.shared.apply()
        Dictation.shared.apply()
        AppLog.write("launched, open window: \(Self.openOnLaunch)")
        if Self.openOnLaunch {
            // the menu bar label may appear later than this; open the window ourselves when it has not appeared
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

    /// The existing window to the front, or a new one through SwiftUI's openWindow.
    static func showMain() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) {
            // a menu bar app's window may stay on another desktop (Space), and a full-screen app's Space takes only
            // auxiliary windows: bring it to the one in front
            // (a window already shown on another Space moves only after it leaves the screen and comes again)
            window.orderOut(nil)
            keepFrame(window)
            window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
            window.deminiaturize(nil)
            window.level = .floating            // over the full-screen app for a moment, then a normal window
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { window.level = .normal }
        } else {
            openMain?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) { keepFrame(window) }
            }
        }
        AppLog.write("show window: " + NSApp.windows.map { "\($0.identifier?.rawValue ?? "-") visible=\($0.isVisible)" }
            .joined(separator: ", "))
    }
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
        Extensions.all.forEach { $0.stop() }
    }
}

struct MenuView: View {
    @EnvironmentObject var settings: Settings
    @Environment(\.openWindow) private var openWindow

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
            if !settings.floatingButton { Button("Show the floating button") { settings.floatingButton = true } }
            HStack {
                Button("Open Clodex…") { openWindow(id: "main"); NSApp.activate() }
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

    var body: some View {
        TabView(selection: $tab) {
            GeneralView().tabItem { Label("General", systemImage: "gearshape") }.tag("General")
            AIView().tabItem { Label("AI", systemImage: "sparkles") }.tag("AI")
            DictationView().tabItem { Label("Speech", systemImage: "mic") }.tag("Speech")
            CorrectorView().tabItem { Label("Corrector", systemImage: "wand.and.stars") }.tag("Corrector")
            KeyboardView().tabItem { Label("Keyboard", systemImage: "keyboard") }.tag("Keyboard")
            ExecutorsView().tabItem { Label("Executors", systemImage: "person.2") }.tag("Executors")
            ForEach(Array(Extensions.tabs.enumerated()), id: \.offset) { _, tab in
                tab.view.tabItem { Label(tab.title, systemImage: tab.systemImage) }.tag(tab.title)
            }
        }
        .textSelection(.enabled)   // owner 28.11.2026: every tab's texts can be selected and copied
        .padding(.top, 6)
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
            Section("Provider") {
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
                        Text(claude.signedIn ? (answering == "claude_subscription" ? "Signed in · answers now (Claude Haiku through Claude Code)" : "Signed in")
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
                        Button("Sign in…") { claude.start { _ in apply() } }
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
                    ScrollView { Text(claude.output).font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 110)
                }
            }
            AssistantPromptSection()
            McpSections()
        }
        .formStyle(.grouped)
    }

    private func apply() {
        Extensions.settingsChanged()
        Brain.shared.prewarmClaude()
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
        apply()
    }
}

struct GeneralView: View {
    @EnvironmentObject var settings: Settings
    @State private var startAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            // owner 28.11.2026: the floating button and Start at login at the top, the permissions next (moved from
            // Speech), Updates last
            Section("Mac") {
                Toggle("Show the floating button on the desktop", isOn: $settings.floatingButton)
                Text("Click: start or stop a conversation. Right click: menu. Drag it anywhere.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Start at login", isOn: $startAtLogin)
                    .onChange(of: startAtLogin) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { startAtLogin = SMAppService.mainApp.status == .enabled }
                    }
                Text("To remove Clodex, move it from Applications to the Trash: it leaves the login items, signs out of Claude and ChatGPT and quits. Settings and downloaded models in ~/Library/Application Support/Clodex stay.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            PermissionsSection()
            ForEach(Array(Extensions.all.enumerated()), id: \.offset) { _, e in
                if let section = e.generalSection { section }
            }
            Section("Updates") {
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
            Text("Built from source: updates rebuild it from the release's tag.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
