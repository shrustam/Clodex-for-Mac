import Foundation

/// Double and triple Shift from raw key events, by KeyboardSwitcher's rules of a "clean" tap (so capitals, Shift+click
/// and Shift+hotkeys never fire it): held no longer than TAP_MAX; nothing else held when Shift goes down; no other key
/// pressed or released and no mouse click or scroll while it is down. Taps count when each starts within GAP of the
/// previous one's release. The double fires at the second tap at once (owner 27.11.2026: as fast as possible); with the
/// triple on, a third tap within GAP fires the triple too (KeyboardSwitch undoes the double first). Pure: times come
/// with the events, so the checks run on a fake clock.
struct ShiftGesture {
    static let TAP_MAX = 0.3, GAP = 0.4, STUCK = 10.0

    enum Event {
        /// othersHeld: Command, Option, Control or Fn were down with it
        case shiftDown(othersHeld: Bool)
        case shiftUp
        case keyDown(Int), keyUp(Int)
        /// Command, Option, Control or Fn went down or up
        case modifier
        case mouse
    }

    enum Action: Equatable { case double, triple }

    var triple = false
    private var shiftAt: Double?
    private var clean = false
    private var held: [Int: Double] = [:]
    private var taps: [Double] = []   // releases of the clean taps in a row

    /// Two taps waiting for a third.
    var armed: Bool { triple && taps.count == 2 }

    mutating func feed(_ event: Event, at t: Double) -> Action? {
        held = held.filter { t - $0.value < Self.STUCK }   // a release we missed must not kill the gesture
        var fired = expire(at: t)
        switch event {
        case .shiftDown(let othersHeld):
            shiftAt = t
            clean = held.isEmpty && !othersHeld
            if let last = taps.last, t - last > Self.GAP { taps = [] }
        case .shiftUp:
            defer { shiftAt = nil }
            guard let down = shiftAt, clean, t - down <= Self.TAP_MAX else { taps = []; break }
            taps.append(t)
            // owner 27.11.2026: the double at once, not after waiting for a third tap; a third undoes it (KeyboardSwitch)
            if taps.count == 3 { taps = []; fired = .triple }
            else if taps.count == 2 { fired = .double; if !triple { taps = [] } }
        case .keyDown(let code):
            held[code] = t
            if shiftAt != nil { clean = false }
            taps = []
        case .keyUp(let code):
            held[code] = nil
            if shiftAt != nil { clean = false }
        case .modifier:
            if shiftAt != nil { clean = false }
            taps = []
        case .mouse:
            if shiftAt != nil { clean = false }
            taps = []
        }
        return fired
    }

    /// The window for a third tap is over: the taps go (the double fired already, at the second tap).
    mutating func expire(at t: Double) -> Action? {
        if armed, let last = taps.last, t - last > Self.GAP, shiftAt == nil { taps = [] }
        return nil
    }

    mutating func reset() { self = ShiftGesture(triple: triple) }
}

extension ShiftGesture {
    /// The detector's checks (--keyboard-test): the sequences that must fire and every false trigger the rules stop.
    static func selfTest() -> [String] {
        typealias Step = (Event, Double)
        func run(_ steps: [Step], triple: Bool = false, end: Double? = nil) -> [Action] {
            var g = ShiftGesture(triple: triple), out: [Action] = []
            for (e, t) in steps { if let a = g.feed(e, at: t) { out.append(a) } }
            if let end, let a = g.expire(at: end) { out.append(a) }
            return out
        }
        let tap = { (t: Double) -> [Step] in [(.shiftDown(othersHeld: false), t), (.shiftUp, t + 0.08)] }
        var failed: [String] = []
        func check(_ name: String, _ got: [Action], _ want: [Action]) { if got != want { failed.append("\(name): \(got) ≠ \(want)") } }
        check("double", run(tap(0) + tap(0.2)), [.double])
        check("slow taps", run(tap(0) + tap(0.7)), [])
        check("long hold", run([(.shiftDown(othersHeld: false), 0), (.shiftUp, 0.35)] + tap(0.5)), [])
        check("capital letter", run([(.shiftDown(othersHeld: false), 0), (.keyDown(0), 0.05), (.keyUp(0), 0.07), (.shiftUp, 0.1)] + tap(0.2)), [])
        check("key held at shift", run([(.keyDown(1), 0)] + tap(0.05) + tap(0.2)), [])
        check("only a release seen", run([(.shiftDown(othersHeld: false), 0), (.keyUp(3), 0.04), (.shiftUp, 0.08)] + tap(0.2)), [])
        check("command held", run([(.shiftDown(othersHeld: true), 0), (.shiftUp, 0.08), (.shiftDown(othersHeld: true), 0.2), (.shiftUp, 0.28)]), [])
        check("shift+click", run([(.shiftDown(othersHeld: false), 0), (.mouse, 0.05), (.shiftUp, 0.1)] + tap(0.2)), [])
        check("typing between", run(tap(0) + [(.keyDown(0), 0.12), (.keyUp(0), 0.15)] + tap(0.2)), [])
        check("stuck key heals", run([(.keyDown(5), 0)] + tap(11) + tap(11.2)), [.double])
        check("triple: the double at once, then the triple", run(tap(0) + tap(0.2) + tap(0.4), triple: true), [.double, .triple])
        check("double at once with the triple on", run(tap(0) + tap(0.2), triple: true), [.double])
        check("double, the wait over", run(tap(0) + tap(0.2), triple: true, end: 0.75), [.double])
        check("a key after the double", run(tap(0) + tap(0.2) + [(.keyDown(0), 0.35)] + tap(0.5), triple: true), [.double])
        check("a click after the double", run(tap(0) + tap(0.2) + [(.mouse, 0.35)] + tap(0.5), triple: true, end: 1), [.double])
        check("four taps: one triple", run(tap(0) + tap(0.2) + tap(0.4) + tap(0.6), triple: true, end: 1.2), [.double, .triple])
        return failed
    }
}
