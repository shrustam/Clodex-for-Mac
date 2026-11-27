import SwiftUI

/// Settings → Keyboard: the double and triple Shift (KeyboardSwitch), the access they need and why they may wait.
struct KeyboardView: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var keyboard = KeyboardSwitch.shared

    var body: some View {
        Form {
            Section("Shift") {
                Toggle("Switch the layout with a double Shift", isOn: $settings.doubleShift)
                    .onChange(of: settings.doubleShift) { _, on in if on && !keyboard.trusted { keyboard.requestAccess() } }
                Text("Typed in the wrong layout? Tap Shift twice: the selected text, or the last word before the cursor, is retyped in your other keyboard layout (the one you used before this one), and the Mac switches to it. Tap twice again to undo.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Fix mistakes with a triple Shift", isOn: $settings.tripleShift)
                    .onChange(of: settings.tripleShift) { _, on in if on && !keyboard.trusted { keyboard.requestAccess() } }
                Text("Tap Shift three times: the corrector (its prompt and model on the Corrector tab, the provider on the General tab) fixes the selected text, or the line before the cursor. The text goes to that provider, so don't use it on passwords and secrets.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Fn") {
                Toggle("Switch the layout with a Fn tap", isOn: $settings.fnSwitch)
                    .onChange(of: settings.fnSwitch) { _, on in if on && !keyboard.trusted { keyboard.requestAccess() } }
                Text("Tap Fn (🌐) alone: the Mac switches to your other keyboard layout at once — faster than macOS's own, which waits to see whether Fn is held.")
                    .font(.caption).foregroundStyle(.secondary)
                if settings.fnSwitch && KeyboardSwitch.systemFnUsage != 0 {
                    HStack {
                        Label("macOS also acts on Fn (\(KeyboardSwitch.systemFnName)). Set System Settings → Keyboard → «Press 🌐 key to» → Do Nothing.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Spacer()
                        Button("Open…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
                        }
                    }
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
