import Foundation

/// The menu's bubbles: their settings and their layout around the the assistant button — one algorithm for the assistant on the iPhone
/// and the phone app (owner 26.11.2026: every bubble's size can be set and each shown or hidden, in Settings and by the
/// assistant's change_settings; the bubbles shown are laid out «красиво» by their sizes). Pure: no UIKit, so its cases
/// (tools/menu_layout_cases.json) check both apps alike.
///
/// Settings (the same ids in both apps): menu_button_size (BUTTON_MIN…BUTTON_MAX, the button's diameter),
/// menu_<bubble>_size (SIZE_MIN…SIZE_MAX), menu_<bubble>_shown (1 or 0; Settings is always shown — without it the others
/// could not come back). Points.
///
/// Layout «anchors + an outward push» (a critic's choice of three, 26.11.2026; rings and a spiral moved every bubble
/// when one changed):
/// - Each bubble keeps its direction from the button (its default offset, x right, y up, mirrored towards the screen's
///   middle: x in the right half, y in the upper half). Its distance is the button's radius + its own radius + its own
///   constant extra (default offset length − default radii), so the default sizes stand exactly where they always stood.
/// - In BUBBLES' order each is pushed only outwards along its direction until it is GAP clear of the button and every
///   bubble placed before it (the root of a quadratic, no iterations of a relaxation): an earlier bubble never moves for
///   a later one, a hidden bubble moves nobody. Camera and to-do (the phone app's) come last, so the common bubbles stand alike.
/// - A bubble out of the screen (a big one near an edge, landscape's short height) tries its direction turned by 15°,
///   30°, 45° towards the screen's middle; none inside — the first, clamped.
/// - Plain Double arithmetic and sqrt (identical in Swift and Kotlin), rounded to 0.5 pt.
enum MenuLayout {
    struct Bubble { let id: String; let size: Double; let anchor: (x: Double, y: Double) }
    /// The order is the placing order (the phone app adds todo (70, −4) 36 last).
    static let BUBBLES: [Bubble] = [
        Bubble(id: "settings", size: 52, anchor: (10, 70)), Bubble(id: "dialog", size: 46, anchor: (66, 46)),
        Bubble(id: "recordings", size: 40, anchor: (30, 124)), Bubble(id: "mic", size: 44, anchor: (84, 104)),
        Bubble(id: "messages", size: 40, anchor: (124, 66)),   // owner 27.11.2026: the Messages page
        Bubble(id: "camera", size: 40, anchor: (110, 20))]
    static let BUTTON = 64.0, BUTTON_MIN = 40.0, BUTTON_MAX = 96.0, SIZE_MIN = 28.0, SIZE_MAX = 96.0, GAP = 6.0
    /// The middle's dead band: the fan turns over only this far past the screen's middle (no flapping while dragging).
    static let FLIP_BAND = 24.0
    /// cos and sin of 15°, 30°, 45°
    static let TURNS: [(Double, Double)] = [(0.9659258262890683, 0.25881904510252074), (0.8660254037844387, 0.5),
                                            (0.7071067811865476, 0.7071067811865476)]

    // MARK: settings

    static func buttonSize() -> Double { size(Database.shared.setting("menu_button_size"), BUTTON, BUTTON_MIN, BUTTON_MAX) }
    static func size(_ id: String) -> Double {
        size(Database.shared.setting("menu_\(id)_size"), BUBBLES.first { $0.id == id }?.size ?? 40, SIZE_MIN, SIZE_MAX)
    }
    static func shown(_ id: String) -> Bool { id == "settings" || Database.shared.setting("menu_\(id)_shown") != "0" }
    private static func size(_ text: String?, _ fallback: Double, _ low: Double, _ high: Double) -> Double {
        guard let v = text.flatMap({ Double($0.replacingOccurrences(of: ",", with: ".")) }), v.isFinite else { return fallback }
        return min(max(v, low), high)
    }

    /// The settings change_settings takes, with their labels for read_settings.
    static var SETTINGS: [(id: String, label: String)] {
        [("menu_button_size", "Кнопка меню: диаметр, pt (\(Int(BUTTON_MIN))–\(Int(BUTTON_MAX)), по умолчанию \(Int(BUTTON)))")] +
        BUBBLES.map { ("menu_\($0.id)_size", "Пузырёк \(name($0.id)): диаметр, pt (\(Int(SIZE_MIN))–\(Int(SIZE_MAX)), по умолчанию \(Int($0.size)))") } +
        BUBBLES.filter { $0.id != "settings" }.map { ("menu_\($0.id)_shown", "Пузырёк \(name($0.id)) в меню: 1 показан, 0 скрыт") }
    }
    static func name(_ id: String) -> String {
        ["settings": "«Настройки»", "dialog": "«Переписка»", "recordings": "«Записи»", "mic": "«Микрофон»", "messages": "«Письма» (Messages)", "camera": "«Камера» (виден, пока окно камеры скрыто)"][id] ?? id
    }

    /// The value in effect of a menu setting (read_settings shows the default when none is kept).
    static func current(_ id: String) -> String? {
        guard id.hasPrefix("menu_") else { return nil }
        if id == "menu_button_size" { return "\(Int(buttonSize()))" }
        let bubble = String(id.dropFirst(5).split(separator: "_").first ?? "")
        return id.hasSuffix("_shown") ? (shown(bubble) ? "1" : "0") : "\(Int(size(bubble)))"
    }

    /// A value for change_settings: the number or the flag checked, as it is kept; nil — not a menu setting.
    static func check(_ id: String, _ value: Any) throws -> String? {
        guard id.hasPrefix("menu_") else { return nil }
        let text = "\(value)".trimmingCharacters(in: .whitespaces).lowercased()
        if id.hasSuffix("_shown") {
            guard ["1", "0", "true", "false"].contains(text) else { throw Tools.Failure(description: "\(id): 1 или 0") }
            return ["1", "true"].contains(text) ? "1" : "0"
        }
        let (low, high) = id == "menu_button_size" ? (BUTTON_MIN, BUTTON_MAX) : (SIZE_MIN, SIZE_MAX)
        guard let v = Double(text.replacingOccurrences(of: ",", with: ".")), v >= low, v <= high else {
            throw Tools.Failure(description: "\(id): число от \(Int(low)) до \(Int(high))")
        }
        return v == v.rounded() ? "\(Int(v))" : "\(v)"
    }

    // MARK: layout

    /// The fan's sides for a button at centre in a w × h screen: towards the middle, kept while within FLIP_BAND of it.
    static func flips(centre: (x: Double, y: Double), width: Double, height: Double, was: (x: Bool, y: Bool)?) -> (x: Bool, y: Bool) {
        func side(_ v: Double, _ middle: Double, _ was: Bool?) -> Bool {
            if let was, abs(v - middle) < FLIP_BAND { return was }
            return v > middle
        }
        // x mirrored in the right half; y mirrored (the fan downwards) in the upper half
        return (side(centre.x, width / 2, was?.x), !side(centre.y, height / 2, was.map { !$0.y }))
    }

    /// The centres (screen points, y down) of the bubbles [(id, diameter)] in their placing order, around a button of
    /// buttonSize at centre, inside area (the screen less its bars and margins).
    static func place(_ bubbles: [(id: String, size: Double)], centre: (x: Double, y: Double), buttonSize: Double,
                      area: (minX: Double, minY: Double, maxX: Double, maxY: Double), flipX: Bool, flipY: Bool) -> [String: (x: Double, y: Double)] {
        let fx = flipX ? -1.0 : 1.0, fy = flipY ? -1.0 : 1.0
        let R = buttonSize / 2
        var placed: [(x: Double, y: Double, r: Double)] = [(centre.x, centre.y, R)]
        var out: [String: (x: Double, y: Double)] = [:]
        let middle = ((area.minX + area.maxX) / 2, (area.minY + area.maxY) / 2)
        for (id, size) in bubbles {
            guard let def = BUBBLES.first(where: { $0.id == id }) ?? extra.first(where: { $0.id == id }) else { continue }
            let r = size / 2
            let length = (def.anchor.x * def.anchor.x + def.anchor.y * def.anchor.y).squareRoot()
            let spare = length - BUTTON / 2 - def.size / 2
            let distance = R + r + spare
            let d = (fx * def.anchor.x / length, -fy * def.anchor.y / length)   // screen: y down
            // the turn towards the middle: the sign of the cross product of the direction and the way to the middle
            let toMiddle = (middle.0 - centre.x, middle.1 - centre.y)
            let sign = d.0 * toMiddle.1 - d.1 * toMiddle.0 >= 0 ? 1.0 : -1.0
            var candidates = [d]
            for (c, s) in TURNS { candidates.append((d.0 * c - sign * d.1 * s, sign * d.0 * s + d.1 * c)) }
            var chosen: (x: Double, y: Double)?
            var first: (x: Double, y: Double)?
            for u in candidates {
                let t = push(from: distance, u: u, centre: centre, r: r, placed: placed)
                let p = (x: centre.x + u.0 * t, y: centre.y + u.1 * t)
                if first == nil { first = p }
                if p.x - r >= area.minX && p.x + r <= area.maxX && p.y - r >= area.minY && p.y + r <= area.maxY { chosen = p; break }
            }
            var p = chosen ?? first!
            if chosen == nil {
                p = (min(max(p.x, area.minX + r), max(area.minX + r, area.maxX - r)), min(max(p.y, area.minY + r), max(area.minY + r, area.maxY - r)))
            }
            p = ((p.x * 2).rounded() / 2, (p.y * 2).rounded() / 2)
            placed.append((p.x, p.y, r))
            out[id] = p
        }
        return out
    }

    /// the phone app's own bubbles (todo) for the cases: defaults known to the algorithm so its results match the phone app's.
    static let extra: [Bubble] = [Bubble(id: "todo", size: 36, anchor: (70, -4))]

    /// The smallest t ≥ from at which centre + u·t is GAP clear of every placed circle: each one met pushes t to the far
    /// root of |centre + u·t − c|² = (r + rc + GAP)²; passes until none is met (t only grows).
    private static func push(from: Double, u: (Double, Double), centre: (x: Double, y: Double), r: Double,
                             placed: [(x: Double, y: Double, r: Double)]) -> Double {
        var t = from
        for _ in 0..<(placed.count + 1) {
            var moved = false
            for c in placed {
                let wx = centre.x - c.x, wy = centre.y - c.y
                let s = r + c.r + GAP
                let px = wx + u.0 * t, py = wy + u.1 * t
                guard px * px + py * py < s * s - 1e-9 else { continue }
                let b = u.0 * wx + u.1 * wy
                let disc = b * b - (wx * wx + wy * wy) + s * s
                guard disc >= 0 else { continue }
                let far = -b + disc.squareRoot()
                if far > t { t = far; moved = true }
            }
            if !moved { break }
        }
        return t
    }
}
