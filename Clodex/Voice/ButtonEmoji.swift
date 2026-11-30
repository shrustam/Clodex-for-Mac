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
        // owner 30.11.2026: a talking animation while he speaks, not a smile — Noto's speaking head moves its mouth
        // with sound waves (a grinning face only opens its mouth once in its loop)
        case .speaking: return "🗣️"
        }
    }
}

/// An emoji's animation decoded once (29.11.2026: ImageIO's animator decoded the 512 px WebP anew on the main thread for
/// every frame of every loop — about a tenth of a core all the time the button played it): its frames at the button's
/// size, made off the main thread, kept for the last few emoji, played by Core Animation.
enum EmojiFrames {
    struct Animation { let frames: [CGImage]; let keyTimes: [NSNumber]; let duration: Double }
    static let PIXELS = 128, KEPT = 3
    private static var made: [(url: URL, animation: Animation)] = []
    private static let queue = DispatchQueue(label: "clodex.emoji-frames", qos: .userInitiated)

    /// The animation of a kept file, on the main thread: at once when made before, nil when it cannot be read.
    static func load(_ url: URL, done: @escaping (Animation?) -> Void) {
        if let i = made.firstIndex(where: { $0.url == url }) {
            let hit = made.remove(at: i)
            made.append(hit)
            done(hit.animation)
            return
        }
        queue.async {
            let animation = decode(url)
            DispatchQueue.main.async {
                if let animation, !made.contains(where: { $0.url == url }) {
                    made.append((url, animation))
                    if made.count > KEPT { made.removeFirst() }
                }
                done(animation)
            }
        }
    }

    private static func decode(_ url: URL) -> Animation? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: PIXELS,
                                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        var frames: [CGImage] = [], delays: [Double] = []
        for i in 0..<count {
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, i, options as CFDictionary) else { continue }
            let webp = (CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any])?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
            let delay = (webp?[kCGImagePropertyWebPUnclampedDelayTime] as? Double) ?? (webp?[kCGImagePropertyWebPDelayTime] as? Double) ?? 0.1
            frames.append(frame)
            delays.append(delay > 0.01 ? delay : 0.1)   // as browsers: a frame of no delay shows for 0.1 s
        }
        guard !frames.isEmpty else { return nil }
        let duration = delays.reduce(0, +)
        var at = 0.0, keyTimes: [NSNumber] = []
        for d in delays { keyTimes.append(NSNumber(value: at / duration)); at += d }
        keyTimes.append(1)   // discrete: one more key time than frames
        return Animation(frames: frames, keyTimes: keyTimes, duration: duration)
    }
}

/// An animated emoji played by Core Animation inside the round button, the app's icon under it hidden.
final class EmojiLayerView: NSView {
    private(set) var showing: String?
    private let face = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = frame.width / 2
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        face.frame = bounds.insetBy(dx: 6, dy: 6)
        face.contentsGravity = .resizeAspect
        layer?.addSublayer(face)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The button's circle grows in a conversation and shrinks outside it (FloatingUI.IDLE_SIZE): the face follows.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = newSize.width / 2
        face.frame = bounds.insetBy(dx: newSize.width * 6 / 64, dy: newSize.width * 6 / 64)
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // clicks go to the button under it

    /// Plays the emoji's animation (fetched first when needed), or shows the icon again with nil.
    func show(_ emoji: String?) {
        guard emoji != showing else { return }
        showing = emoji
        guard let emoji else { fade(false); return }
        guard let url = NotoEmoji.file(emoji, fetched: { [weak self] in
            guard let self, self.showing == emoji else { return }
            self.showing = nil
            self.show(emoji)
        }) else { return }
        EmojiFrames.load(url) { [weak self] animation in
            guard let self, self.showing == emoji, let animation else { return }
            let play = CAKeyframeAnimation(keyPath: "contents")
            play.values = animation.frames
            play.keyTimes = animation.keyTimes
            play.calculationMode = .discrete
            play.duration = animation.duration
            play.repeatCount = .infinity
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.face.contents = animation.frames[0]
            self.face.add(play, forKey: "frames")
            CATransaction.commit()
            self.fade(true)
        }
    }

    private func fade(_ visible: Bool) {
        if visible { isHidden = false; alphaValue = 0 }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            animator().alphaValue = visible ? 1 : 0
        }, completionHandler: { [weak self] in
            // hidden: the animation goes too, nothing plays behind the icon
            if !visible, let self, self.showing == nil { self.isHidden = true; self.face.removeAnimation(forKey: "frames") }
        })
    }
}
