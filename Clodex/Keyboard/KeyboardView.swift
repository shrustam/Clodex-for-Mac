import SwiftUI

/// Settings → Keyboard: the right and left Shift twice (KeyboardSwitch), the access they need and why they may wait.
struct KeyboardView: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var keyboard = KeyboardSwitch.shared

    var body: some View {
        Form {
            LitSection("Shift") {
                Toggle("Switch the layout with the right Shift twice", isOn: gated($settings.doubleShift, "Switching the layout with Shift"))
                Text("Typed in the wrong layout? Tap the right Shift twice: the selected text, or the last word before the cursor, is retyped in your other keyboard layout (the one you used before this one), and the Mac switches to it. Tap twice again to undo.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Fix mistakes with the left Shift twice", isOn: gated($settings.tripleShift, "Fixing mistakes with Shift"))
                Text("Tap the left Shift twice: the corrector (its prompt: Settings → Prompts) fixes the selected text, or the line before the cursor. Best right after dictating: it fixes the words the recognizer misheard. The text goes to your AI subscription (Settings → AI), so don't use it on passwords and secrets. Clodex's turning icon by the pointer shows while it works.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LitSection("Fn") {
                Toggle("Switch the layout with a Fn tap", isOn: gated($settings.fnSwitch, "Switching the layout with Fn", fn: true))
                Text("Fast layout switching: tap Fn (🌐) alone and the Mac is in your other keyboard layout at once. macOS's own setting («Press 🌐 key to» → Change Input Source) is slower: it waits to see whether Fn is held for a shortcut. With this on, Clodex sets macOS's own to Do Nothing, so the two don't both switch, and puts it back when you turn this off.")
                    .font(.caption).foregroundStyle(.secondary)
                Link("macOS's own Fn setting: System Settings → Keyboard → «Press 🌐 key to»",
                     destination: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                    .font(.caption)
                if KeyboardSwitch.perDocumentInput {
                    Label("macOS's «Automatically switch to a document's input source» is on (Keyboard → Text Input → Edit…): the app in front takes its own layout back after Fn. Turn it off to use this switch.",
                          systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                if settings.fnSwitch && KeyboardSwitch.systemFnUsage != 0 {
                    Label("macOS also acts on Fn now (\(KeyboardSwitch.systemFnName)): set «Press 🌐 key to» to Do Nothing at the link above.",
                          systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            LitSection("Status") {
                if keyboard.trusted {
                    Label("Accessibility access: allowed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text("To hear Shift and Fn and retype text in other apps, Clodex needs macOS's Accessibility access: turn Clodex on in System Settings → Privacy & Security → Accessibility. The switches above stay off until then. After an update of Clodex macOS may need it once more.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Allow access…") { keyboard.requestAccess() }
                    }
                }
                if keyboard.pairText.isEmpty {
                    Text("Only one keyboard layout is on. Add another in System Settings → Keyboard → Text Input.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Layouts: \(keyboard.pairText)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)
        .onAppear { KeyboardSwitch.shared.apply() }
    }

    /// A switch shown on only while it is on and Clodex has Accessibility access; turned on without it, it says what to
    /// allow (KeyboardSwitch.allowed) and turns on by itself once the access comes (owner 29.11.2026).
    private func gated(_ value: Binding<Bool>, _ feature: String, fn: Bool = false) -> Binding<Bool> {
        Binding(get: { value.wrappedValue && keyboard.trusted },
                set: { on in
                    let turnOn = { if !fn || KeyboardSwitch.fnAllowed() { value.wrappedValue = true } }
                    if on && !KeyboardSwitch.allowed(feature, turnOn: turnOn) { return }
                    if on && fn && !KeyboardSwitch.fnAllowed() { return }
                    value.wrappedValue = on
                })
    }
}
