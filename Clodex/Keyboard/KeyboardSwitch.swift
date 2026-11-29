import SwiftUI
import AppKit
import ApplicationServices
import Carbon

/// The layout switch (owner 27.11.2026): a double Shift retypes the selected text, or the last word before
/// the cursor, in the other keyboard layout and switches the Mac to it; a triple Shift (a setting) has the corrector fix
/// the selection or the line before the cursor. On by default, yet nothing is asked at launch: macOS's Accessibility
/// access (to hear Shift and edit the text) is requested only when the user turns the switch on or presses Allow on the
/// Keyboard tab. The text is edited through Accessibility and read back (some apps accept a write and ignore it), else
/// through the clipboard with ⌘C/⌘V, the clipboard put back afterwards. No text goes into the journal, only lengths.
final class KeyboardSwitch: ObservableObject {
    static let shared = KeyboardSwitch()

    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var pairText = ""
    @Published private(set) var busyText = ""

    private var tap: CFMachPort?
    private var loop: CFRunLoop?
    private var poll: Timer?
    private let queue = DispatchQueue(label: "clodex.keyboard")
    private var watching = false
    /// The tap listens on its own thread, so a busy main thread does not delay the gesture; what it reads and changes
    /// is kept on this queue: the gesture, the time our own keys end, the switches and the layout pair (TIS wants
    /// the main thread, so the pair is read there when the layout or the settings change).
    private let state = DispatchQueue(label: "clodex.keyboard.gesture", qos: .userInteractive)
    // owner 28.11.2026: the right Shift twice retypes in the other layout, the left Shift twice has the corrector fix the
    // text — two gestures, each at once (a double that waited for a third tap was slow, one that did not broke the triple)
    private var right = ShiftGesture(), left = ShiftGesture()
    private var busyUntil = 0.0
    private var doubleOn = true, fixOn = true
    private var pair: (Layout, Layout)?
    // the Fn tap (owner 27.11.2026): pressed and released within FN_MAX with nothing else between switches the layout
    private var fnOn = false
    private var fnDownAt: Double?
    private var fnDirty = false
    static let FN_MAX = 0.4

    private var on: Bool { Settings.shared.doubleShift || Settings.shared.tripleShift || Settings.shared.fnSwitch }

    /// Settings changed or the app started.
    func apply() {
        if !watching {
            watching = true
            Layouts.watch()
            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
            ) { [weak self] _ in self?.readPair() }
        }
        // owner 29.11.2026: with macOS's «Automatically switch to a document's input source» on, the app in front
        // takes its own layout back after a Fn switch: the Fn switch stays off until the owner turns that off
        if Settings.shared.fnSwitch && Self.perDocumentInput {
            Log.info("keyboard", "fn switch off: macOS switches to a document's input source")
            Settings.shared.fnSwitch = false
            return
        }
        let triple = Settings.shared.tripleShift, double = Settings.shared.doubleShift, fn = Settings.shared.fnSwitch
        // at launch too: macOS's own Fn use may have been turned on since (both would switch, back to the same layout);
        // without Accessibility Clodex hears no Fn, so macOS keeps its own (owner 28.11.2026: Fn did nothing at all)
        if fn && AXIsProcessTrusted() && Self.systemFnUsage != 0 { Self.systemFn(off: true) }
        if fn && !AXIsProcessTrusted() { Self.systemFn(off: false) }
        state.async { self.doubleOn = double; self.fixOn = triple; self.fnOn = fn }
        refresh()
        poll?.invalidate()
        poll = nil
        guard on else { stopTap(); return }
        poll = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
    }

    /// Asks macOS for Accessibility access (its own dialog, once) and opens the pane where it is turned on. Clodex's own
    /// entry that no longer works goes first (owner 28.11.2026, the second Mac): macOS ties the access to the build, so
    /// after an update or a rebuild the list still shows Clodex on while the new build is not allowed, and macOS asks
    /// nothing; without the stale entry it asks again and the user turns the new one on.
    func requestAccess() {
        if !AXIsProcessTrusted(), let id = Bundle.main.bundleIdentifier {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", "Accessibility", id]
            reset.standardOutput = FileHandle.nullDevice
            reset.standardError = FileHandle.nullDevice
            if (try? reset.run()) != nil { reset.waitUntilExit() }
            Log.info("keyboard", "accessibility entry reset", ["status": reset.isRunning ? -1 : Int(reset.terminationStatus)])
        }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        trusted = AXIsProcessTrustedWithOptions(options)
        // macOS's own window asks first and its button opens System Settings (owner 29.11.2026: Clodex opened them
        // too, so macOS asked to open what was already open); Clodex opens them only when macOS shows nothing
        if !trusted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard !AXIsProcessTrusted(), !Self.macOSAsking,
                      let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
                NSWorkspace.shared.open(url)
            }
        }
        watchAccess()
    }

    /// macOS's window «Clodex would like to control this computer using accessibility features» is on screen (its
    /// process, by name: no Screen Recording needed for a window's owner).
    private static var macOSAsking: Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { ($0[kCGWindowOwnerName as String] as? String) == "universalAccessAuthWarn" }
    }

    /// The switches turned on without Accessibility (owner 29.11.2026: «remember the attempt; once the user allows it,
    /// turn the switch on»): each turns on when the access comes, unless the user said Not Now.
    private var waiting: [(feature: String, turnOn: () -> Void)] = []
    private var accessWatch: Timer?

    /// Looks at the access each second for 15 minutes while the user is in System Settings: at once the switches
    /// waiting for it go on and the keys are heard.
    private func watchAccess() {
        accessWatch?.invalidate()
        let until = Date().addingTimeInterval(900)
        accessWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if AXIsProcessTrusted() {
                t.invalidate()
                self.accessWatch = nil
                self.refresh()
                let turn = self.waiting
                self.waiting = []
                for w in turn { w.turnOn() }
                Log.info("keyboard", "accessibility allowed", ["turned_on": turn.map(\.feature).joined(separator: ", ")])
                Dictation.shared.apply()
            } else if Date() > until {
                t.invalidate()
                self.accessWatch = nil
                self.waiting = []
            }
        }
    }

    private func refresh() {
        trusted = AXIsProcessTrusted()
        readPair()
        guard on else { return }
        if trusted { startTap() } else { stopTap() }
    }

    /// On the main thread (Text Input Sources).
    private func readPair() {
        let p = Layouts.pair()
        pairText = p.map { "\($0.0.name) ⇄ \($0.1.name)" } ?? ""
        state.async { self.pair = p }
    }

    // ---------------------------------------------------------------- listening

    private func startTap() {
        guard tap == nil else { return }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: { _, type, event, info in
            let me = Unmanaged<KeyboardSwitch>.fromOpaque(info!).takeUnretainedValue()
            me.handle(type, event)
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Log.warn("keyboard", "no event tap")
            return
        }
        tap = port
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "clodex.shift-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        Log.info("keyboard", "listening", ["double": Settings.shared.doubleShift, "triple": Settings.shared.tripleShift])
    }

    private func stopTap() {
        guard let port = tap else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let loop { CFRunLoopStop(loop) }
        tap = nil
        loop = nil
        state.async { self.right.reset(); self.left.reset() }
    }

    /// macOS's «Automatically switch to a document's input source» (Keyboard → Text Input → Edit…): each app keeps
    /// its own layout and takes it back.
    static var perDocumentInput: Bool {
        let props = UserDefaults(suiteName: "com.apple.HIToolbox")?.dictionary(forKey: "AppleGlobalTextInputProperties")
        return (props?["TextInputGlobalPropertyPerContextInput"] as? NSNumber)?.boolValue ?? false
    }

    /// The Fn switch may go on: not while macOS gives each document its own layout. Else a note says what to turn off
    /// and where; false.
    @discardableResult
    static func fnAllowed() -> Bool {
        guard perDocumentInput else { return true }
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "Turn off macOS's automatic layout switching first"
            alert.informativeText = "macOS's «Automatically switch to a document's input source» is on: the app in front takes its own layout back right after Fn switches it.\n\n"
                + "1. Click Open System Settings.\n"
                + "2. In Keyboard → Text Input, click Edit… and turn off «Automatically switch to a document's input source».\n"
                + "3. Come back and turn this switch on again."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Not Now")
            Ask.show(alert) { answer in
                Log.info("keyboard", "per-document input source: fn switch refused", ["open": answer == 0])
                if answer == 0, let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        return false
    }

    /// macOS's own use of the Fn (🌐) key: 0 nothing, 1 the input source, 2 Emoji & Symbols, 3 dictation.
    static var systemFnUsage: Int { UserDefaults(suiteName: "com.apple.HIToolbox")?.integer(forKey: "AppleFnUsageType") ?? 0 }
    /// Clodex's Fn switch on: macOS's own use of Fn goes to Do Nothing (both would switch, back to the same layout),
    /// the old value kept; off: it comes back (owner 27.11.2026: «can Clodex turn it off itself?»).
    /// A switch that needs Accessibility, turned on without it (owner 28.11.2026): it stays off for now, and a short
    /// note says what to allow and where; Continue asks macOS (requestAccess). turnOn runs once the access comes
    /// (owner 29.11.2026), unless the user says Not Now. False when access is missing.
    @discardableResult
    static func allowed(_ feature: String, turnOn: (() -> Void)? = nil) -> Bool {
        if AXIsProcessTrusted() { return true }
        DispatchQueue.main.async {
            if let turnOn { shared.waiting.removeAll { $0.feature == feature }; shared.waiting.append((feature, turnOn)) }
            let alert = NSAlert()
            alert.messageText = "Clodex needs Accessibility access"
            alert.informativeText = "\(feature) needs macOS's Accessibility access, which Clodex doesn't have yet.\n\n"
                + "1. Click Continue. macOS asks for the access: click Open System Settings in its window.\n"
                + "2. In Privacy & Security → Accessibility, turn Clodex on.\n\n"
                + (turnOn == nil ? "Then come back and turn this switch on again." : "The switch turns on by itself once Clodex is allowed.")
                + " After an update of Clodex macOS may ask for it once more."
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Not Now")
            Ask.show(alert) { answer in
                Log.info("keyboard", "accessibility needed", ["feature": feature, "open": answer == 0])
                if answer == 0 { shared.requestAccess() } else { shared.waiting.removeAll { $0.feature == feature } }
            }
        }
        return false
    }

    static func systemFn(off: Bool) {
        let domain = "com.apple.HIToolbox" as CFString, key = "AppleFnUsageType" as CFString
        let keep = UserDefaults.standard
        if off {
            let now = systemFnUsage
            guard now != 0 else { return }
            keep.set(now, forKey: "fn_system_before")
            CFPreferencesSetValue(key, 0 as CFNumber, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        } else {
            guard let before = keep.object(forKey: "fn_system_before") as? Int, systemFnUsage == 0 else { return }
            keep.removeObject(forKey: "fn_system_before")
            CFPreferencesSetValue(key, before as CFNumber, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        activateSettings()
        Log.info("keyboard", "macOS's Fn use", ["now": systemFnUsage, "clodex_fn": off])
    }

    /// macOS reads its keyboard settings again (System Settings does this after a change). Without it the value written
    /// waits for the next login (owner 29.11.2026: with «Do Nothing» written macOS still switched on Fn too, so the
    /// layout went back and forth).
    static func activateSettings() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        p.arguments = ["-u"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { p in Log.info("keyboard", "macOS settings applied", ["status": Int(p.terminationStatus)]) }
        do { try p.run() } catch { Log.warn("keyboard", "macOS settings not applied", ["why": "\(error)"]) }
    }

    static var systemFnName: String {
        ["it does nothing", "changes the input source", "shows Emoji & Symbols", "starts dictation"][min(max(systemFnUsage, 0), 3)]
    }

    /// The source user data of the keys Clodex itself posts (⌘C, ⌘V, arrows): the tap skips them.
    static let OWN: Int64 = 0x436C_6F64
    static let LEFT: Int64 = 56, RIGHT: Int64 = 60
    private static let SHIFTS: [Int64: UInt64] = [56: 0x02, 60: 0x04]   // left, right: their device bits
    private static let OTHERS: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskSecondaryFn]

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.OWN { return }   // our own ⌘C, ⌘V and arrows
        let now = ProcessInfo.processInfo.systemUptime
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let input: ShiftGesture.Event
        var side: Int64?   // a Shift's own event goes to its side's gesture; the other side hears it as another key
        switch type {
        case .flagsChanged:
            if code == 57 { return }   // Caps Lock
            if let bit = Self.SHIFTS[code] {
                side = code
                input = event.flags.rawValue & bit != 0 ? .shiftDown(othersHeld: !event.flags.intersection(Self.OTHERS).isEmpty) : .shiftUp
            } else {
                input = .modifier
            }
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }
            input = .keyDown(Int(code))
        case .keyUp: input = .keyUp(Int(code))
        default: input = .mouse
        }
        let fnKey = type == .flagsChanged && code == 63
        let fnDown = event.flags.contains(.maskSecondaryFn)
        let fnOthers = !event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
        state.async {
            if fnKey { self.fnTap(down: fnDown, others: fnOthers, at: now) } else { self.fnDirty = true }
            let toRight = side == nil || side == Self.RIGHT ? input : .modifier
            let toLeft = side == nil || side == Self.LEFT ? input : .modifier
            if self.right.feed(toRight, at: now) == .double { self.fire(.double, at: now) }
            if self.left.feed(toLeft, at: now) == .double { self.fire(.triple, at: now) }
        }
    }

    /// On the state queue. The double runs at the second tap; a third tap undoes it (the layouts mirror each other, so
    /// retyping again gives the text back) and has the corrector fix the text. One correction at a time.
    /// .double — the right Shift twice: retype; .triple here means the left Shift twice: the corrector.
    private func fire(_ action: ShiftGesture.Action, at tapped: Double) {
        switch action {
        case .double:
            guard doubleOn else { return }
            guard let pair else { Log.info("keyboard", "one layout: nothing to retype into"); return }
            queue.async { _ = self.retype(pair, tapped: tapped) }
        case .triple:
            guard fixOn, ProcessInfo.processInfo.systemUptime >= busyUntil else { return }
            busyUntil = ProcessInfo.processInfo.systemUptime + 40
            queue.async { self.fix() }
        }
    }

    /// On the state queue: a clean Fn tap selects the other layout of the pair (read ahead, so it is instant).
    private func fnTap(down: Bool, others: Bool, at t: Double) {
        if down { fnDownAt = t; fnDirty = others; return }
        defer { fnDownAt = nil }
        guard fnOn, let at = fnDownAt, !fnDirty, !others, t - at <= Self.FN_MAX, let pair else { return }
        // the pair as it is now, not as the late notice left it (two quick taps chose the same layout twice)
        DispatchQueue.main.async {
            guard let (from, to) = Layouts.pair() ?? Optional(pair) else { return }
            self.fnTaps += 1
            let tap = self.fnTaps
            // owner 29.11.2026: Fn and h pressed quickly in turn gave a Cyrillic letter, h, the letter, h, h, h…. macOS kept switching on Fn too, though its
            // own Fn use says Do Nothing (it reads that at login), so each tap was two switches and the re-select
            // came 0.15 s later, after the next letter. Once macOS is seen switching by itself, Clodex leaves the
            // tap to it and only checks that the layout did change; if not, it switches and takes the tap back.
            if self.systemSwitches {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard tap == self.fnTaps, Layouts.current?.id == from.id else { return }
                    self.systemSwitches = false
                    Layouts.select(to)
                    self.readPair()
                    Log.info("keyboard", "fn: macOS did not switch, Clodex does again", ["to": to.id])
                }
                return
            }
            Layouts.select(to)
            self.readPair()
            Log.info("keyboard", "fn switched", ["to": to.id])
            // looked at twice: the layout back where it was means macOS switched too (or the app in front took its
            // own layout back): selected again, unless the user tapped again meanwhile
            for delay in [0.15, 0.45] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard tap == self.fnTaps, let now = Layouts.current, now.id != to.id else { return }
                    Layouts.select(to)
                    self.readPair()
                    if now.id == from.id && !Layouts.perDocument { self.systemSwitches = true }
                    Log.info("keyboard", "fn: the layout went back, selected again",
                             ["to": to.id, "after_s": delay, "per_document": Layouts.perDocument, "macos_switches": self.systemSwitches])
                }
            }
        }
    }
    /// The main thread's: macOS switches the layout on Fn itself as well (its Fn setting waits for the next login).
    private var systemSwitches = false
    /// The main thread's count of Fn switches: a later tap cancels an earlier one's check.
    private var fnTaps = 0

    /// On any thread: the layout selected and the pair read again at once (macOS's notice comes late in the background).
    private func select(_ layout: Layout) {
        DispatchQueue.main.async { Layouts.select(layout); self.readPair() }
    }


    private func done() {
        state.async { self.busyUntil = 0 }
        DispatchQueue.main.async { self.busyText = ""; CaretSpinner.hide() }
    }

    // ---------------------------------------------------------------- double Shift: the other layout

    /// Whether something was retyped; the journal says how long it took from the second tap.
    @discardableResult
    private func retype(_ pair: (Layout, Layout), tapped: Double, undo: Bool = false) -> Bool {
        let ms = { Int((ProcessInfo.processInfo.systemUptime - tapped) * 1000) }
        let (a, b) = pair
        let convert = { (text: String) in Layouts.mirror(text, a, b) }
        Trace.start()
        // Clodex's own field: changed directly on the main thread, never through Accessibility
        switch OwnField.retype(convert) {
        case .notOurs: break
        case .done(let to):
            select(to)
            Log.info("keyboard", undo ? "retype undone" : "retyped", ["via": "own field", "ms": ms()])
            return true
        case .nothing:
            Log.info("keyboard", "not retyped", ["app": "Clodex", "steps": ["own field: nothing to retype"]])
            return false
        }
        let field = Field.focused()
        if field == nil { Trace.note("ax: no element") }
        if field?.secure == true { return false }
        if let field, let to = field.replaceSelectionOrLastWord(convert) {
            select(to)
            Log.info("keyboard", undo ? "retype undone" : "retyped", ["via": "ax", "app": Trace.app, "ms": ms()])
            return true
        }
        // Accessibility may still tell that the field has no selection (Claude's quote reply: the quoted text stays
        // selected on the page, and ⌘C copied it — the quote was retyped, 28.11.2026); then ⌘C is not asked
        // with no field at all, a ⌘C may copy something outside it (a quote selected on the page): only the last word
        let noSelection = field?.noSelection ?? true
        if let to = Pasting.replaceSelectionOrLastWord(convert, noSelection: noSelection) {
            select(to)
            Log.info("keyboard", undo ? "retype undone" : "retyped", ["via": "clipboard", "app": Trace.app, "ms": ms(), "steps": Trace.steps])
            return true
        }
        Log.info("keyboard", "not retyped", ["app": Trace.app, "steps": Trace.steps])
        return false
    }

    // ---------------------------------------------------------------- triple Shift: the corrector

    private func fix() {
        DispatchQueue.main.async { self.busyText = "Correcting…" }
        Trace.start()
        if let (text, range, view) = OwnField.selectionOrLine() {
            DispatchQueue.main.async { CaretSpinner.show(at: nil) }
            correct(text) { fixed in
                if let fixed { OwnField.put(fixed, in: range, of: view, was: text) }
                self.done()
            }
            return
        }
        let field = Field.focused()
        if field?.secure == true { done(); return }
        // owner 28.11.2026, as the old Caramba Switcher: a spinner by the pointer while the corrector thinks
        DispatchQueue.main.async { CaretSpinner.show(at: nil) }
        if let field, let (text, apply) = field.selectionOrLine() {
            correct(text) { fixed in
                // the field took the selection but ignored the text (Qt): paste the answer, not ask the corrector again
                if let fixed, apply(fixed) == false { let restore = Pasting.save(); _ = Pasting.paste(fixed); restore() }
                self.done()
            }
            return
        }
        guard let (text, line, restore) = Pasting.copySelectionOrLine(noSelection: field?.noSelection ?? true) else {
            Log.info("keyboard", "nothing to correct", ["app": Trace.app, "steps": Trace.steps])
            done()
            return
        }
        correct(text) { fixed in
            if let fixed { _ = Pasting.paste(fixed) } else if line { Pasting.collapse() }
            restore()
            self.done()
        }
    }

    /// The corrector's answer with the text's own spaces at its edges; nil on an error or without a change.
    private func correct(_ text: String, _ then: @escaping (String?) -> Void) {
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { then(nil); return }
        Task {
            var fixed: String?
            do {
                let answer = try await Corrector.correct(core, source: "keyboard")
                if !answer.isEmpty, answer != core {
                    let lead = text.prefix { $0.isWhitespace }, trail = String(text.reversed().prefix { $0.isWhitespace }.reversed())
                    fixed = lead + answer + trail
                }
                Log.info("keyboard", "corrected", ["chars": core.count, "changed": fixed != nil])
            } catch {
                Log.warn("keyboard", "corrector failed", ["error": "\(error)"])
            }
            queue.async { then(fixed) }
        }
    }
}

/// The focused text element through Accessibility: offsets are UTF-16, as NSString's.
struct Field {
    let element: AXUIElement

    static func focused() -> Field? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        if let el = copy(system, kAXFocusedUIElementAttribute) { return Field(element: el as! AXUIElement) }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        if let el = copy(app, kAXFocusedUIElementAttribute) { return Field(element: el as! AXUIElement) }
        // Electron and Chromium apps (Claude Desktop) build their Accessibility tree only when asked (owner 28.11.2026:
        // without it ⌘C copied a quote selected on the page and the quote was retyped into the field)
        guard AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success else { return nil }
        for _ in 0..<3 {
            usleep(60_000)
            if let el = copy(app, kAXFocusedUIElementAttribute) { Trace.note("ax: tree asked for"); return Field(element: el as! AXUIElement) }
        }
        return nil
    }

    private static func copy(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success ? value : nil
    }

    var secure: Bool { (Self.copy(element, kAXSubroleAttribute) as? String) == "AXSecureTextField" }
    var value: String? { Self.copy(element, kAXValueAttribute) as? String }
    var selectedText: String? { Self.copy(element, kAXSelectedTextAttribute) as? String }

    /// An unavailable AX range is unknown, not a collapsed caret: try copying before selecting a line.
    var noSelection: Bool {
        guard let r = range else { return false }
        return r.length == 0 && (selectedText?.isEmpty ?? true)
    }

    var range: NSRange? {
        guard let v = Self.copy(element, kAXSelectedTextRangeAttribute) else { return nil }
        var r = CFRange()
        guard AXValueGetValue(v as! AXValue, .cfRange, &r) else { return nil }
        return NSRange(location: r.location, length: r.length)
    }

    @discardableResult
    func select(_ r: NSRange) -> Bool {
        var cf = CFRange(location: r.location, length: r.length)
        guard let v = AXValueCreate(.cfRange, &cf) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, v) == .success
    }

    func write(_ text: String) -> Bool {
        AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    /// The selection converted, or the last word before the cursor; nil when Accessibility cannot do it here (the
    /// caller tries the clipboard). Returns what convert says the text is in now.
    func replaceSelectionOrLastWord<T>(_ convert: (String) -> (String, T)?) -> T? {
        guard let r = range else { Trace.note("ax: no range"); return nil }
        if r.length == 0, selectedText?.isEmpty == false { Trace.note("ax: stale selection range"); return nil }
        if r.length > 0 {
            guard let sel = selectedText, !sel.isEmpty else { Trace.note("ax: no selected text"); return nil }
            guard let (out, to) = convert(sel) else { Trace.note("ax: nothing to retype"); return nil }
            let before = value
            guard write(out) else { Trace.note("ax: write refused"); return nil }
            if let before, value == before { Trace.note("ax: write ignored"); return nil }   // accepted and ignored (Qt)
            return to
        }
        guard let value else { Trace.note("ax: no value"); return nil }
        let ns = value as NSString
        let caret = min(r.location, ns.length)
        guard let word = Self.lastWord(ns.substring(to: caret)) else { Trace.note("ax: no word before the caret"); return nil }
        let span = NSRange(location: word.location, length: caret - word.location)
        let old = ns.substring(with: span)
        guard let (out, to) = convert(old) else { Trace.note("ax: nothing to retype"); return nil }
        guard select(span) else { Trace.note("ax: select refused"); return nil }
        guard write(out) else { Trace.note("ax: write refused"); select(NSRange(location: caret, length: 0)); return nil }
        let expected = ns.replacingCharacters(in: span, with: out)
        let end = span.location + (out as NSString).length
        guard self.value == expected else { Trace.note("ax: write ignored"); select(NSRange(location: caret, length: 0)); return nil }
        select(NSRange(location: end, length: 0))
        return to
    }

    /// The last word before the cursor with the spaces after it: its start in UTF-16 (nil on an empty line).
    static func lastWord(_ before: String) -> NSRange? {
        let ns = before as NSString
        var end = ns.length
        let space = CharacterSet.whitespaces
        while end > 0, let u = Unicode.Scalar(ns.character(at: end - 1)), space.contains(u) { end -= 1 }
        var start = end
        while start > 0, let u = Unicode.Scalar(ns.character(at: start - 1)), !CharacterSet.whitespacesAndNewlines.contains(u) { start -= 1 }
        guard start < end else { return nil }
        return NSRange(location: start, length: ns.length - start)
    }

    /// The selection, or the line before the cursor, and how to put the fixed text there: true — done, false — the
    /// field selected the text but ignored the write (paste it), nil — the field changed meanwhile (leave it).
    func selectionOrLine() -> (String, (String) -> Bool?)? {
        guard let r = range, let value else { return nil }
        if r.length == 0, selectedText?.isEmpty == false { Trace.note("ax: stale selection range"); return nil }
        let ns = value as NSString
        let span: NSRange
        if r.length > 0 {
            span = r
        } else {
            let caret = min(r.location, ns.length)
            let start = ns.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: caret)).upperBound
            span = NSRange(location: start == NSNotFound ? 0 : start, length: caret - (start == NSNotFound ? 0 : start))
        }
        guard span.length > 0, NSMaxRange(span) <= ns.length else { return nil }
        let text = ns.substring(with: span)
        return (text, { fixed in
            guard self.value == value, self.select(span) else { return nil }
            guard self.write(fixed), self.value == ns.replacingCharacters(in: span, with: fixed) else { return false }
            self.select(NSRange(location: span.location + (fixed as NSString).length, length: 0))
            return true
        })
    }
}

private extension NSRange {
    var upperBound: Int { location == NSNotFound ? NSNotFound : location + length }
}

/// The way without Accessibility text (browsers, Electron, terminals): ⌘C, ⌘V and arrows by key codes (the same
/// keys in every layout), the user's clipboard put back after.
enum Pasting {
    private static let C: CGKeyCode = 8, V: CGKeyCode = 9, LEFT: CGKeyCode = 123, RIGHT: CGKeyCode = 124

    static func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = KeyboardSwitch.OWN   // the Shift tap skips Clodex's own keys
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
        usleep(8_000)
    }

    static func collapse() { key(RIGHT) }

    /// What the app copied for ⌘C, nil when nothing changed in 0.3 s (no selection).
    static func copy(wait: Double = 0.3) -> String? {
        let pb = NSPasteboard.general, count = pb.changeCount
        key(C, .maskCommand)
        for _ in 0..<Int(wait * 100) {
            if pb.changeCount != count { return pb.string(forType: .string) }
            usleep(10_000)
        }
        return nil
    }

    static func paste(_ text: String) -> Bool {
        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.setString(text, forType: .string) else { return false }
        usleep(20_000)
        key(V, .maskCommand)
        usleep(60_000)
        return true
    }

    /// The clipboard's items as they are, and how to put them back (after the paste has landed).
    static func save() -> () -> Void {
        let pb = NSPasteboard.general
        let items = (pb.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
        return {
            usleep(250_000)
            pb.clearContents()
            pb.writeObjects(items.map { pairs in
                let item = NSPasteboardItem()
                pairs.forEach { item.setData($0.1, forType: $0.0) }
                return item
            })
        }
    }

    /// VS Code and JetBrains copy the whole line for ⌘C without a selection: one line with its line break.
    static func autocopiedLine(_ s: String) -> Bool {
        let body = s.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
        return body != s && !body.contains("\n") && !body.contains("\r")
    }

    /// noSelection: the field itself says it has none (Accessibility), so a ⌘C copy would be something else's.
    static func replaceSelectionOrLastWord<T>(_ convert: (String) -> (String, T)?, noSelection: Bool = false) -> T? {
        let restore = save()
        defer { restore() }
        if !noSelection, let sel = copy(), !sel.isEmpty, !autocopiedLine(sel) {
            guard let (out, to) = convert(sel) else { Trace.note("clipboard: selection has nothing to retype"); return nil }
            return paste(out) ? to : nil
        }
        guard let line = copyLine() else { return nil }
        collapse()
        guard let word = Field.lastWord(line) else { Trace.note("clipboard: no word before the caret"); return nil }
        let old = (line as NSString).substring(from: word.location)
        guard let (out, to) = convert(old) else { Trace.note("clipboard: nothing to retype"); return nil }
        for _ in old { key(LEFT, .maskShift) }
        return paste(out) ? to : nil
    }

    /// The selection, else the line before the cursor (line: true), left selected for the paste; and the
    /// clipboard's way back.
    static func copySelectionOrLine(noSelection: Bool = false) -> (String, Bool, () -> Void)? {
        let restore = save()
        if !noSelection, let sel = copy(), !sel.isEmpty, !autocopiedLine(sel) { return (sel, false, restore) }
        guard let line = copyLine() else { restore(); return nil }
        return (line, true, restore)
    }

    /// Selects from the cursor to the line's start and copies it (left selected); nil with nothing there. Web
    /// fields (Electron, browsers) may take a while for the selection and the copy: the copy is tried twice.
    static func copyLine() -> String? {
        usleep(40_000)
        key(LEFT, [.maskCommand, .maskShift])
        usleep(60_000)
        guard let line = copy() ?? copy(wait: 0.6), !line.isEmpty else {
            Trace.note("clipboard: the line before the caret did not copy")
            collapse()
            return nil
        }
        return line
    }
}

/// What the double Shift tried before it gave up, for the journal: steps and the app, never the text.
enum Trace {
    private(set) static var steps: [String] = []
    private(set) static var app = ""

    static func start() {
        steps = []
        app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
    }

    static func note(_ step: String) { steps.append(step) }
}

/// Clodex's own text field (the bubble's draft, a Settings field) has the focus: double and triple Shift change it
/// directly on the main thread. Through Accessibility AppKit ran the change on the keyboard queue's thread, and the text
/// view, changed off the main thread, deadlocked with its layout: the app froze (27.11.2026).
enum OwnField {
    enum Result<T> { case notOurs, nothing, done(T) }

    /// On the main thread: the focused text view of Clodex's key window.
    private static func focused() -> NSTextView? {
        NSApp.windows.first { $0.isKeyWindow }?.firstResponder as? NSTextView
    }

    /// The selection, or the last word before the cursor, converted; called off the main thread.
    static func retype<T>(_ convert: @escaping (String) -> (String, T)?) -> Result<T> {
        DispatchQueue.main.sync {
            guard let view = focused() else { return .notOurs }
            let ns = view.string as NSString
            var span = view.selectedRange()
            guard NSMaxRange(span) <= ns.length else { return .nothing }
            let selected = span.length > 0
            if !selected {
                guard let word = Field.lastWord(ns.substring(to: span.location)) else { return .nothing }
                span = NSRange(location: word.location, length: span.location - word.location)
            }
            guard let (out, to) = convert(ns.substring(with: span)), view.shouldChangeText(in: span, replacementString: out) else {
                return .nothing
            }
            view.replaceCharacters(in: span, with: out)
            view.didChangeText()
            let length = (out as NSString).length
            view.setSelectedRange(selected ? NSRange(location: span.location, length: length)
                                           : NSRange(location: span.location + length, length: 0))
            return .done(to)
        }
    }

    /// The selection, or the line the cursor is on, of Clodex's own focused field; nil when it is not ours or empty.
    static func selectionOrLine() -> (String, NSRange, NSTextView)? {
        DispatchQueue.main.sync {
            guard let view = focused() else { return nil }
            let ns = view.string as NSString
            let r = view.selectedRange()
            guard NSMaxRange(r) <= ns.length else { return nil }
            let span = r.length > 0 ? r : ns.lineRange(for: NSRange(location: r.location, length: 0))
            let text = ns.substring(with: span)
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : (text, span, view)
        }
    }

    /// Puts the corrected text where it was taken from, if that text is still there.
    static func put(_ fixed: String, in span: NSRange, of view: NSTextView, was: String) {
        DispatchQueue.main.async {
            let ns = view.string as NSString
            guard NSMaxRange(span) <= ns.length, ns.substring(with: span) == was,
                  view.shouldChangeText(in: span, replacementString: fixed) else { return }
            view.replaceCharacters(in: span, with: fixed)
            view.didChangeText()
            view.setSelectedRange(NSRange(location: span.location + (fixed as NSString).length, length: 0))
        }
    }
}

/// A small spinner by the mouse pointer while the corrector works (owner 28.11.2026, as Caramba Switcher had it):
/// Clodex's icon turning in a circle with an orange rim, so it shows on white and on dark; it follows the pointer; it
/// takes no clicks.
enum CaretSpinner {
    private static var panel: NSPanel?
    private static var follow: Timer?
    static let SIDE: CGFloat = 22

    static func show(at caret: NSRect?) {
        let p = panel ?? {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: SIDE, height: SIDE), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = .popUpMenu
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            // owner 28.11.2026: Clodex's icon turning, the dictation colors the pointer instead
            p.contentView = NSHostingView(rootView: ClodexIcon(side: SIDE, spinning: true))
            panel = p
            return p
        }()
        place(p)
        p.orderFrontRegardless()
        follow?.invalidate()
        follow = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in place(p) }
    }

    /// Below and right of the pointer, clear of its arrow.
    private static func place(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        p.setFrameOrigin(NSPoint(x: mouse.x + 14, y: mouse.y - SIDE - 10))
    }

    static func hide() {
        follow?.invalidate()
        follow = nil
        panel?.orderOut(nil)
    }
}


/// Clodex's notes with buttons, never modal (owner 29.11.2026: a modal note under the settings window froze it, and
/// Clodex could not even be quit): a sheet on the settings window when it is open, else a window of its own over
/// everything. done gets the button's index, 0 the first. On the main thread.
enum Ask {
    private static var open: [Box] = []

    private final class Box: NSObject {
        let alert: NSAlert
        let done: (Int) -> Void
        init(_ alert: NSAlert, _ done: @escaping (Int) -> Void) { self.alert = alert; self.done = done }
        @objc func pressed(_ sender: NSButton) {
            alert.window.orderOut(nil)
            Ask.open.removeAll { $0 === self }
            done(sender.tag)
        }
    }

    static func show(_ alert: NSAlert, _ done: @escaping (Int) -> Void) {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" && $0.isVisible && $0.attachedSheet == nil }) {
            alert.beginSheetModal(for: window) { r in done(r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue) }
            return
        }
        let box = Box(alert, done)
        for (i, b) in alert.buttons.enumerated() { b.tag = i; b.target = box; b.action = #selector(Box.pressed(_:)) }
        alert.layout()
        let w = alert.window
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.center()
        open.append(box)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }
}
