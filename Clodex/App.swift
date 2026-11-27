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

/// The menu bar picture (the owner's icon, 26.11.2026; a red microphone while the dictation records). This view lives as
/// long as the app, so it also opens the window on launch and when the app is opened again (owner: open the window when the
/// app is started).
struct MenuLabel: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var dictation = Dictation.shared
    private static let recording: NSImage = {
        let image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Recording")!
            .withSymbolConfiguration(.init(paletteColors: [.systemRed]))!
        image.isTemplate = false
        return image
    }()

    var body: some View {
        Group { if dictation.recording { Image(nsImage: Self.recording) } else { Image("MenuIcon") } }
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
        Extensions.all.forEach { $0.start() }
        Busy.shared.start()
        FloatingUI.watchCopy()   // ⌘C/⌘A in the settings and the bubbles: the app has no Edit menu
        // a conversation that was on before a restart (a build, an update) comes back by itself
        let window = UserDefaults.standard.double(forKey: "resume_window")
        UserDefaults.standard.removeObject(forKey: "resume_window")
        if window > 0, Date().timeIntervalSince1970 - window < 300 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppLog.write("settings window back after the restart"); Self.showMain() }
        }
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
            Text("AI: \(Settings.providers.first { $0.0 == settings.provider }?.1 ?? settings.provider) · \(settings.template)")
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

/// Settings → AI (owner 28.11.2026): the provider with its account and strength, the Assistant Prompt, the MCP servers.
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
            // owner 28.11.2026: the provider and its account in one section
            Section("Provider") {
                Picker("AI", selection: $settings.provider) {
                    ForEach(Settings.providers, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.segmented)
                if settings.provider == "claude_subscription" {
                    Group {
                        if claude.signedIn && !claude.running {
                            HStack { Text("Signed in (long-lived token)"); Spacer(); Button("Sign out") { claude.signOut(); apply() } }
                        } else if claude.running {
                            Text("Finish signing in in the browser. If Claude shows a code, paste it here.").font(.callout)
                            HStack {
                                TextField("Code", text: $code)
                                Button("Send") { claude.send(code: code); code = "" }
                                Button("Cancel") { claude.cancel() }
                            }
                            ScrollView { Text(claude.output).font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading) }
                                .frame(height: 110)
                        } else {
                            HStack {
                                Button("Sign in to Claude…") { claude.start { _ in apply() } }
                                if let f = claude.failure { Text(f).foregroundStyle(.red).lineLimit(3) }
                            }
                        }
                        if !claude.signedIn {
                            // owner 27.11.2026: the field looked broken — a label above, the field alone, Save only with text
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Or paste the token that `claude setup-token` printed in Terminal:").font(.callout)
                                HStack {
                                    SecureField("", text: $pastedToken, prompt: Text("sk-ant-oat01-…"))
                                        .labelsHidden().textFieldStyle(.roundedBorder)
                                        .onChange(of: pastedToken) { _, _ in tokenError = nil }
                                    Button("Save") { tokenError = claude.save(token: pastedToken); pastedToken = ""; apply() }
                                        .disabled(pastedToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                                if let e = tokenError { Text(e).foregroundStyle(.red).font(.caption) }
                            }
                        }
                    }
                } else {
                    Group {
                        if let account = chatgptAccount {
                            HStack { Text(account); Spacer()
                                Button("Sign out") { ChatGptSignIn.shared.signOut(); chatgptAccount = nil; apply() } }
                        } else {
                            HStack {
                                Button("Sign in to ChatGPT…") {
                                    ChatGptSignIn.shared.start(from: NSApp.keyWindow) { reason in
                                        chatgptError = reason
                                        chatgptAccount = ChatGptSignIn.shared.account
                                        apply()
                                    }
                                }
                                if let e = chatgptError { Text(e).foregroundStyle(.red).lineLimit(2) }
                            }
                        }
                    }
                }
                Picker("Strength", selection: $settings.template) {
                    ForEach(Settings.templates, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.segmented)
                Text("The template is a ceiling: Clodex picks the model and its effort for each job, up to it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            AssistantPromptSection()
            McpSections()
        }
        .formStyle(.grouped)
        .onChange(of: settings.provider) { _, _ in apply() }
        .onChange(of: settings.template) { _, _ in apply() }
    }

    private func apply() { Extensions.settingsChanged() }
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
                Text("Right click: start or stop a conversation. Left click: menu. Drag it anywhere.")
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
        Text(Updater.source == nil ? "A ready-made app: updates come as the release's ready app."
             : "Built from \(Updater.source ?? ""): updates rebuild it from the release's tag.")
            .font(.caption).foregroundStyle(.secondary)
    }
}
