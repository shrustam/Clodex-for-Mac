import AppKit
import ServiceManagement
import SwiftUI

/// The welcome window (owner 28.11.2026: after the first launch a new user saw only a round button and could not
/// tell what it was): what Clodex is and the first steps, shown once at the first launch; Settings → Other shows it
/// again.
enum Welcome {
    static let SHOWN = "welcome_shown"
    private static var window: NSWindow?

    static func showOnce() {
        guard !UserDefaults.standard.bool(forKey: SHOWN) else { return }
        UserDefaults.standard.set(true, forKey: SHOWN)
        // Start at login is off for a new user (owner 29.11.2026): a login item left by a Clodex removed with its
        // settings goes too
        if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
            Log.info("welcome", "start at login turned off: left by an earlier install")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { show() }
    }

    static func show() {
        if window == nil {
            let host = NSHostingController(rootView: WelcomeView(close: { Welcome.window?.close() })
                .environmentObject(Settings.shared).environmentObject(ClaudeSignIn.shared))
            // a panel, as the settings window (owner 28.11.2026): seen over another app's full-screen Space too
            let w = ActivatingPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 460),
                            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
            w.contentViewController = host
            w.title = "Welcome to Clodex"
            w.hidesOnDeactivate = false
            w.isFloatingPanel = false
            w.becomesKeyOnlyIfNeeded = false
            w.isReleasedWhenClosed = false
            w.setContentSize(host.view.fittingSize)   // its size first: centered by it, not by an empty window's
            w.center()
            window = w
        }
        guard let window else { return }
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            window.level = .normal
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]   // now it stays on this Space
        }
        Log.info("welcome", "shown")
    }
}

struct WelcomeView: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var claude: ClaudeSignIn
    let close: () -> Void

    private var talked: Bool { !Conversation.shared.history.isEmpty || Conversation.shared.active }
    private var dictationOrKeys: Bool {
        Dictation.shared.replaceSystem || settings.doubleShift || settings.tripleShift || settings.fnSwitch
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Clodex").font(.title2.bold())
                    Text("A voice secretary for your AI agents, Claude and Codex: it hears you, shows what it heard, passes your tasks to the agents and tells you the result in a sentence.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            step(1, done: Models.answering != nil, title: "Sign in to your AI subscription",
                 text: Models.answering != nil ? "Signed in: Clodex can answer." : "Clodex answers through your Claude or ChatGPT subscription.",
                 button: Models.answering != nil ? nil : "Open Settings → AI") {
                UserDefaults.standard.set("AI", forKey: "settings_tab")
                Delegate.showMain()
            }
            // done once there is a conversation; dictation or a keyboard gesture on (owner 28.11.2026: both stayed open)
            step(2, done: talked, title: "Talk: click the round button in the corner of the screen",
                 text: "Say what you need and end with «\(StopWords.first)», or type it in the bubble by the button. Right-click the button for the menu; drag it anywhere. macOS asks for the microphone the first time.",
                 button: talked ? nil : "Start talking") {
                if !Conversation.shared.active { Conversation.shared.toggle() }
                close()
            }
            step(3, done: dictationOrKeys, title: "Optional: dictation and the keyboard",
                 text: "Dictate into any app with your dictation key, switch the layout of mistyped text and fix it with Shift: Settings → Speech and Keyboard. They need macOS's Accessibility access, asked when you turn them on.",
                 button: dictationOrKeys ? nil : "Open Settings") {
                UserDefaults.standard.set("Speech", forKey: "settings_tab")
                Delegate.showMain()
            }
            HStack {
                Text("This window again: Settings → Other. Clodex's icon is in the Dock.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Get Started") { close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    @ViewBuilder
    private func step(_ n: Int, done: Bool, title: String, text: String, button: String?, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle")
                .font(.title2).foregroundStyle(done ? Color.green : Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let button { Button(button, action: action).padding(.top, 2) }
            }
        }
    }
}

/// Settings → Other (owner 28.11.2026): what does not belong to another tab — the menu bar icon, the welcome window.
struct OtherView: View {
    @EnvironmentObject var settings: Settings

    var body: some View {
        Form {
            LitSection("Menu bar") {
                Toggle("Show the icon in the menu bar", isOn: $settings.menuBarIcon)
                Text("A click opens these settings, a right click the menu. The Dock icon does the same, so it is off by default.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LitSection("Welcome") {
                HStack {
                    Text("What Clodex is and the first steps")
                    Spacer()
                    Button("Show the welcome window") { Welcome.show() }
                }
            }
        }
        .formStyle(.grouped)
    }
}
