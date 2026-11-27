import SwiftUI

/// Settings → Keyboard: the right and left Shift twice (KeyboardSwitch), the access they need and why they may wait.
struct KeyboardView: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var keyboard = KeyboardSwitch.shared

    var body: some View {
        Form {
            Section("Shift") {
                Toggle("Switch the layout with the right Shift twice", isOn: $settings.doubleShift)
                    .onChange(of: settings.doubleShift) { _, on in if on && !keyboard.trusted { keyboard.requestAccess() } }
                Text("Typed in the wrong layout? Tap the right Shift twice: the selected text, or the last word before the cursor, is retyped in your other keyboard layout (the one you used before this one), and the Mac switches to it. Tap twice again to undo.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Fix mistakes with the left Shift twice", isOn: $settings.tripleShift)
                    .onChange(of: settings.tripleShift) { _, on in if on && !keyboard.trusted { keyboard.requestAccess() } }
                Text("Tap the left Shift twice: the corrector (its prompt on the Corrector tab) fixes the selected text, or the line before the cursor. Best right after dictating: it fixes the words the recognizer misheard. The text goes to your AI subscription (Settings → AI), so don't use it on passwords and secrets. Clodex's turning icon by the pointer shows while it works.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Fn") {
                Toggle("Switch the layout with a Fn tap", isOn: $settings.fnSwitch)
                    .onChange(of: settings.fnSwitch) { _, on in if on && !keyboard.trusted { keyboard.requestAccess() } }
                Text("Fast layout switching: tap Fn (🌐) alone and the Mac is in your other keyboard layout at once. macOS's own setting («Press 🌐 key to» → Change Input Source) is slower: it waits to see whether Fn is held for a shortcut. With this on, Clodex sets macOS's own to Do Nothing, so the two don't both switch, and puts it back when you turn this off.")
                    .font(.caption).foregroundStyle(.secondary)
                Link("macOS's own Fn setting: System Settings → Keyboard → «Press 🌐 key to»",
                     destination: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                    .font(.caption)
                if settings.fnSwitch && KeyboardSwitch.systemFnUsage != 0 {
                    Label("macOS also acts on Fn now (\(KeyboardSwitch.systemFnName)): set «Press 🌐 key to» to Do Nothing at the link above.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            Section("Status") {
                if keyboard.trusted {
                    Label("Accessibility access: allowed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text("To hear Shift and retype text in other apps, Clodex needs macOS's Accessibility access. macOS asks once; then turn Clodex on in System Settings → Privacy & Security → Accessibility.")
                        Spacer()
                        Button("Allow access…") { keyboard.requestAccess() }
                    }
                }
                if keyboard.conflict {
                    Label("KeyboardSwitcher (keyboard_switcher.py) is running, so Clodex's Shift waits: both would retype the same text. Quit or remove it to use Clodex's.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if keyboard.pairText.isEmpty {
                    Text("Only one keyboard layout is on. Add another in System Settings → Keyboard → Text Input.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Layouts: \(keyboard.pairText)").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)
        .onAppear { KeyboardSwitch.shared.apply() }
    }
}
