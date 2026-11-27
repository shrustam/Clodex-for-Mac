import AppKit
import ApplicationServices
import Carbon

/// KeyboardSwitcher inside Clodex (owner 27.11.2026): a double Shift retypes the selected text, or the last word before
/// the cursor, in the other keyboard layout and switches the Mac to it; a triple Shift (a setting) has the corrector fix
/// the selection or the line before the cursor. On by default, yet nothing is asked at launch: macOS's Accessibility
/// access (to hear Shift and edit the text) is requested only when the user turns the switch on or presses Allow on the
/// Keyboard tab. The text is edited through Accessibility and read back (some apps accept a write and ignore it), else
/// through the clipboard with ⌘C/⌘V, the clipboard put back afterwards. Waits while the old keyboard_switcher.py runs,
/// which would retype the same text a second time. No text goes into the journal, only lengths.
final class KeyboardSwitch: ObservableObject {
    static let shared = KeyboardSwitch()

    @Published private(set) var trusted = AXIsProcessTrusted()
    /// keyboard_switcher.py is running.
    @Published private(set) var conflict = false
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
    private var gesture = ShiftGesture()
    private var busyUntil = 0.0
    private var doubleOn = true
    private var pair: (Layout, Layout)?

    private var on: Bool { Settings.shared.doubleShift || Settings.shared.tripleShift }

    /// Settings changed or the app started.
    func apply() {
        if !watching {
            watching = true
            Layouts.watch()
            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
            ) { [weak self] _ in self?.readPair() }
        }
        let triple = Settings.shared.tripleShift, double = Settings.shared.doubleShift
        state.async { self.gesture.triple = triple; self.doubleOn = double }
        refresh()
        poll?.invalidate()
        poll = nil
        guard on else { stopTap(); return }
        poll = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
    }

    /// Asks macOS for Accessibility access (its own dialog, once) and opens the pane where it is turned on.
    func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        // the user turns it on in System Settings: look again for a while
        for delay in [2.0, 5, 10, 20, 40, 60] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.refresh() } }
    }

    private func refresh() {
        trusted = AXIsProcessTrusted()
        readPair()
        guard on else { return }
        queue.async {
            let running = Self.pythonSwitcherRunning()
            DispatchQueue.main.async {
                if running != self.conflict {
                    self.conflict = running
                    Log.info("keyboard", running ? "keyboard_switcher.py runs: waiting" : "keyboard_switcher.py gone")
                }
                if self.trusted && !self.conflict { self.startTap() } else { self.stopTap() }
            }
        }
    }

    /// On the main thread (Text Input Sources).
    private func readPair() {
        let p = Layouts.pair()
        pairText = p.map { "\($0.0.name) ⇄ \($0.1.name)" } ?? ""
        state.async { self.pair = p }
    }

    static func pythonSwitcherRunning() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "command="]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").contains {
            // the Python interpreter running it: not a grep or an agent's command that names it
            $0.contains("keyboard_switcher.py") && $0.contains("ython") && !$0.contains("grep") && !$0.contains("--selftest")
        }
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
        state.async { self.gesture.reset() }
    }

    private static let SHIFTS: [Int64: UInt64] = [56: 0x02, 60: 0x04]   // left, right: their device bits
    private static let OTHERS: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskSecondaryFn]

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let input: ShiftGesture.Event
        switch type {
        case .flagsChanged:
            if code == 57 { return }   // Caps Lock
            if let bit = Self.SHIFTS[code] {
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
        state.async {
            guard now >= self.busyUntil else { return }   // our own ⌘C, ⌘V and arrows
            if let action = self.gesture.feed(input, at: now) { self.fire(action) }
            if self.gesture.armed {
                self.state.asyncAfter(deadline: .now() + ShiftGesture.GAP + 0.02) {
                    if let action = self.gesture.expire(at: ProcessInfo.processInfo.systemUptime) { self.fire(action) }
                }
            }
        }
    }

    /// On the state queue.
    private func fire(_ action: ShiftGesture.Action) {
        switch action {
        case .double:
            guard doubleOn else { return }
            guard let pair else { Log.info("keyboard", "one layout: nothing to retype into"); return }
            busy(3)
            queue.async { self.retype(pair); self.done() }
        case .triple:
            busy(40)
            queue.async { self.fix() }
        }
    }

    private func busy(_ seconds: Double) { busyUntil = ProcessInfo.processInfo.systemUptime + seconds }

    private func done() {
        state.asyncAfter(deadline: .now() + 0.1) {
            self.gesture.reset()
            self.busyUntil = 0
        }
        DispatchQueue.main.async { self.busyText = "" }
    }

    // ---------------------------------------------------------------- double Shift: the other layout

    private func retype(_ pair: (Layout, Layout)) {
        let (a, b) = pair
        let convert = { (text: String) in Layouts.mirror(text, a, b) }
        Trace.start()
        let field = Field.focused()
        if field == nil { Trace.note("ax: no element") }
        if field?.secure == true { return }
        if let field, let to = field.replaceSelectionOrLastWord(convert) {
            DispatchQueue.main.async { Layouts.select(to) }
            Log.info("keyboard", "retyped", ["via": "ax", "app": Trace.app])
            return
        }
        if let to = Pasting.replaceSelectionOrLastWord(convert) {
            DispatchQueue.main.async { Layouts.select(to) }
            Log.info("keyboard", "retyped", ["via": "clipboard", "app": Trace.app, "steps": Trace.steps])
        } else {
            Log.info("keyboard", "not retyped", ["app": Trace.app, "steps": Trace.steps])
        }
    }

    // ---------------------------------------------------------------- triple Shift: the corrector

    private func fix() {
        DispatchQueue.main.async { self.busyText = "Correcting…" }
        Trace.start()
        let field = Field.focused()
        if field?.secure == true { done(); return }
        if let field, let (text, apply) = field.selectionOrLine() {
            correct(text) { fixed in
                // the field took the selection but ignored the text (Qt): paste the answer, not ask the corrector again
                if let fixed, apply(fixed) == false { let restore = Pasting.save(); _ = Pasting.paste(fixed); restore() }
                self.done()
            }
            return
        }
        guard let (text, line, restore) = Pasting.copySelectionOrLine() else {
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
                let answer = try await Corrector.correct(core)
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
        return copy(app, kAXFocusedUIElementAttribute).map { Field(element: $0 as! AXUIElement) }
    }

    private static func copy(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success ? value : nil
    }

    var secure: Bool { (Self.copy(element, kAXSubroleAttribute) as? String) == "AXSecureTextField" }
    var value: String? { Self.copy(element, kAXValueAttribute) as? String }
    var selectedText: String? { Self.copy(element, kAXSelectedTextAttribute) as? String }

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

    static func replaceSelectionOrLastWord<T>(_ convert: (String) -> (String, T)?) -> T? {
        let restore = save()
        defer { restore() }
        if let sel = copy(), !sel.isEmpty, !autocopiedLine(sel) {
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
    static func copySelectionOrLine() -> (String, Bool, () -> Void)? {
        let restore = save()
        if let sel = copy(), !sel.isEmpty, !autocopiedLine(sel) { return (sel, false, restore) }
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
