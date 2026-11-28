import ApplicationServices
import AVFoundation
import ServiceManagement
import Speech
import SwiftUI

/// The Permissions tab (owner 29.11.2026: «all the permissions Clodex uses on one tab, each with what it is for»):
/// every macOS permission Clodex asks for, its state, a button to ask or to open its place in System Settings, and
/// under it what Clodex uses it for. Each is asked only when first needed; none is asked at installation.
struct PermissionsView: View {
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var recognition = SFSpeechRecognizer.authorizationStatus()
    @State private var accessibility = AXIsProcessTrusted()
    @State private var personal = AVSpeechSynthesizer.personalVoiceAuthorizationStatus
    @State private var login = SMAppService.mainApp.status
    private let trust = DistributedNotificationCenter.default().publisher(for: .init("com.apple.accessibility.api"))
    private let active = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)

    private static let PRIVACY = "x-apple.systempreferences:com.apple.preference.security?"

    var body: some View {
        Form {
            LitSection("Microphone") {
                row("Microphone", ok: microphone == .authorized, state: Self.state(microphone),
                    settings: Self.PRIVACY + "Privacy_Microphone",
                    ask: microphone == .notDetermined ? { AVCaptureDevice.requestAccess(for: .audio) { _ in recheck() } } : nil)
                note("Clodex hears you while you talk to it (the button) or dictate (🎤), and only then. Your speech becomes text on this Mac: by Clodex's own speech model or by macOS's recognizer on the device; the sound is not sent anywhere. While Clodex speaks the microphone does not take your words, so it does not hear itself.")
            }
            LitSection("Speech Recognition") {
                row("Speech Recognition", ok: recognition == .authorized, state: Self.state(recognition),
                    settings: Self.PRIVACY + "Privacy_SpeechRecognition",
                    ask: recognition == .notDetermined ? { SFSpeechRecognizer.requestAuthorization { _ in recheck() } } : nil)
                note("Only for macOS's own recognizer: when «Use Custom Recognizer» in Speech is off, or Clodex's speech model is not downloaded yet. Clodex asks it to work on this Mac only (on-device recognition). Not needed with Clodex's own speech model.")
            }
            LitSection("Accessibility") {
                row("Accessibility", ok: accessibility, state: accessibility ? "allowed" : "not allowed",
                    settings: Self.PRIVACY + "Privacy_Accessibility", ask: nil)
                note("Lets Clodex take the 🎤 key and macOS's dictation shortcut (Speech → Replace macOS dictation), paste the dictated text where your cursor is (⌘V), see the Shift gestures (Keyboard: the right Shift twice retypes in the other layout, the left Shift twice has the corrector fix the text) and switch the layout with Fn. It reads keys only to catch these gestures; nothing you type is kept or sent. In password fields and with Secure Keyboard Entry (Terminal) macOS hides the keys: 🎤 starts macOS dictation there.")
            }
            LitSection("Personal Voice") {
                row("Personal Voice", ok: personal == .authorized, state: Self.state(personal),
                    settings: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?PersonalVoice",
                    ask: personal == .notDetermined ? {
                        AVSpeechSynthesizer.requestPersonalVoiceAuthorization { status in
                            Log.info("voice", "personal voice", ["status": status.rawValue])
                            recheck()
                        }
                    } : nil)
                note("Lets Clodex speak in the voice that sounds like you, which you make in System Settings → Accessibility → Personal Voice (reading phrases aloud for about 15 minutes). Choose it in Speech → Voice. It stays on this Mac. Not needed for Clodex's other voices.")
            }
            LitSection("Start at login") {
                row("Login item", ok: login == .enabled, state: Self.state(login),
                    settings: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension", ask: nil)
                note("Starts Clodex when you log in, so its button is always there. Turned on and off in General → Start at login; macOS lists it in Login Items.")
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)
        .onReceive(trust) { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 1) { recheck() } }
        .onReceive(active) { _ in recheck() }
        .onAppear { recheck() }
    }

    private func recheck() {
        DispatchQueue.main.async {
            microphone = AVCaptureDevice.authorizationStatus(for: .audio)
            recognition = SFSpeechRecognizer.authorizationStatus()
            accessibility = AXIsProcessTrusted()
            personal = AVSpeechSynthesizer.personalVoiceAuthorizationStatus
            login = SMAppService.mainApp.status
            Dictation.shared.apply()
        }
    }

    private func row(_ name: String, ok: Bool, state: String, settings: String, ask: (() -> Void)?) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(ok ? .green : .orange)
            Text(name)
            Text(state).foregroundStyle(.secondary)
            Spacer()
            if let ask, !ok { Button("Ask…", action: ask) }
            Button("Open Settings…") { if let url = URL(string: settings) { NSWorkspace.shared.open(url) } }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private static func state(_ s: AVAuthorizationStatus) -> String {
        switch s {
        case .authorized: return "allowed"
        case .notDetermined: return "not asked yet"
        case .restricted: return "restricted on this Mac"
        default: return "not allowed"
        }
    }

    private static func state(_ s: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch s {
        case .authorized: return "allowed"
        case .notDetermined: return "not asked yet"
        case .restricted: return "restricted on this Mac"
        default: return "not allowed"
        }
    }

    private static func state(_ s: AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus) -> String {
        switch s {
        case .authorized: return "allowed"
        case .notDetermined: return "not asked yet"
        case .unsupported: return "not supported on this Mac"
        default: return "not allowed"
        }
    }

    private static func state(_ s: SMAppService.Status) -> String {
        switch s {
        case .enabled: return "on"
        case .requiresApproval: return "waits for your approval in Login Items"
        default: return "off"
        }
    }
}
