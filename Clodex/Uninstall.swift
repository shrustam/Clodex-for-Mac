import AppKit
import ServiceManagement

/// Removing Clodex (owner 26.11.2026; the window's button removed 27.11.2026): from Finder →
/// Applications. Dragging the app to the Trash is noticed within 2 s: the login item goes, the tokens leave the secrets file
/// (signed out of ChatGPT, the API keys removed, Claude Code's own sign-in in Clodex's folder signed out), the agents' hooks go (ExecutorMap), the extensions stop and the app quits. A bundle that only disappeared (run.sh
/// replacing it) keeps the login item and the tokens.
/// What stays: the settings and the downloaded models in ~/Library/Application Support/Clodex.
enum Uninstall {
    private static var timer: Timer?

    /// The app moved to the Trash while running: signed out, no login item, quit. Moved elsewhere or deleted: quit.
    /// The bundle's file reference follows it on a move, so the Trash is told apart from a plain disappearance.
    static func watchTrash() {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let reference = (Bundle.main.bundleURL as NSURL).fileReferenceURL() as NSURL?
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            let now = reference?.filePathURL?.resolvingSymlinksInPath().path
            let trashed = now?.contains("/.Trash/") == true
            guard trashed || !FileManager.default.fileExists(atPath: path) else { return }
            timer?.invalidate()
            if trashed {
                try? SMAppService.mainApp.unregister()
                for name in ["chatgpt_session", "chatgpt_client", "chatgpt_host", "chatgpt_hint", ChatGptSignIn.KEY, ClaudeSignIn.KEY] { Keys.set(name, "") }
                ClaudeSignIn.shared.signOutNow()   // Claude Code's own sign-in in Clodex's folder
                HookInstaller.remove()
                DictationShortcut.giveBack()   // macOS's own shortcuts as they were
                PointerColors.giveBack()
                KeyboardSwitch.systemFn(off: false)
            }
            AppLog.write(trashed ? "moved to the Trash: signed out, login item removed" : "bundle gone: quit")
            Extensions.all.forEach { $0.stop() }
            NSApp.terminate(nil)
        }
    }
}
