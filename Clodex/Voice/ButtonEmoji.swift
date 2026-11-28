import AppKit
import ImageIO

/// Google's animated Noto emoji (googlefonts noto-emoji-animation, CC BY 4.0, credited in NOTICE) as the iPhone app plays them
/// (its Screen/Animation.swift NotoEmoji): a 512 px animated WebP from fonts.gstatic.com, fetched once when first
/// wanted and kept in Application Support/Clodex/noto; an emoji without an animation is remembered for the run.
enum NotoEmoji {
    static let folder = Paths.folder("noto")
    private static var missing = Set<String>(), fetching = Set<String>()
    private static let lock = NSLock()

    /// Codepoints as the files are named: lower-case hex joined by «_», FE0F left out.
    static func code(_ emoji: String) -> String? {
        let scalars = emoji.unicodeScalars.filter { $0.value != 0xFE0F }
        guard let first = scalars.first, first.properties.isEmoji, first.value > 0xFF else { return nil }
        return scalars.map { String($0.value, radix: 16) }.joined(separator: "_")
    }

    /// The kept file of the emoji's animation; nil now, and fetched() after it came, when it is not here yet.
    static func file(_ emoji: String, fetched: @escaping () -> Void) -> URL? {
        guard let code = code(emoji) else { return nil }
        let url = folder.appendingPathComponent(code + ".webp")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let start: Bool = lock.withLock {
            guard !missing.contains(code), !fetching.contains(code) else { return false }
            fetching.insert(code)
            return true
        }
        guard start, let source = URL(string: "https://fonts.gstatic.com/s/e/notoemoji/latest/\(code)/512.webp") else { return nil }
        Task.detached {
            var got = false
            if let (data, response) = try? await URLSession.shared.data(from: source),
               (response as? HTTPURLResponse)?.statusCode == 200, data.count > 12, data.prefix(4) == Data("RIFF".utf8) {
                got = (try? data.write(to: url, options: .atomic)) != nil
                Log.info("animation", "noto emoji fetched", ["emoji": code, "bytes": data.count])
            } else {
                Log.info("animation", "no noto animation", ["emoji": code])
            }
            lock.withLock { fetching.remove(code); if !got { missing.insert(code) } }
            if got { await MainActor.run { fetched() } }
        }
        return nil
    }
}

/// The emoji the floating button plays in each situation (owner 27.11.2026: different emoji animations in
/// different situations); none at rest — the app's icon shows then.
enum ButtonMood {
    static func emoji(active: Bool, state: Conversation.State, notice: Bool, failed: Bool, dictating: Bool = false) -> String? {
        if failed { return "😕" }
        if dictating { return "✍️" }   // owner 28.11.2026: the dictation mode's own (a writing hand: it writes as you say)
        if notice && !active { return "⏳" }
        guard active || state == .speaking else { return nil }
        switch state {
        case .listening: return "👂"
        case .thinking: return "🤔"
        case .speaking: return "😊"
        }
    }
}

/// An animated WebP played frame by frame by ImageIO inside the round button, the app's icon under it hidden.
final class EmojiLayerView: NSView {
    private var stop: UnsafeMutablePointer<Bool>?
    private(set) var showing: String?
    private let image = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = frame.width / 2
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        image.frame = bounds.insetBy(dx: 6, dy: 6)
        image.imageScaling = .scaleProportionallyUpOrDown
        addSubview(image)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // clicks go to the button under it

    /// Plays the emoji's animation (fetched first when needed), or shows the icon again with nil.
    func show(_ emoji: String?) {
        guard emoji != showing else { return }
        showing = emoji
        stop?.pointee = true
        stop = nil
        guard let emoji else { fade(false); return }
        guard let url = NotoEmoji.file(emoji, fetched: { [weak self] in
            guard let self, self.showing == emoji else { return }
            self.showing = nil
            self.show(emoji)
        }) else { return }
        let flag = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
        flag.initialize(to: false)
        stop = flag
        CGAnimateImageAtURLWithBlock(url as CFURL, nil) { [weak self] _, frame, stopNow in
            if flag.pointee { stopNow.pointee = true; return }
            self?.image.image = NSImage(cgImage: frame, size: .zero)
        }
        fade(true)
    }

    private func fade(_ visible: Bool) {
        if visible { isHidden = false; alphaValue = 0 }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            animator().alphaValue = visible ? 1 : 0
        }, completionHandler: { [weak self] in if !visible { self?.isHidden = true } })
    }
}
