import AppKit
// tools/check_settings_blink.sh: the light orange of a lit settings row (orange at 0.45 over the row) counted in each
// screenshot given, one number per file
// counts the light orange of a lit settings row in a screenshot (orange at 0.45 over the light row): one number per file
for path in CommandLine.arguments.dropFirst() {
    guard let img = NSImage(contentsOfFile: path), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print(path, -1); continue }
    let w = cg.width, h = cg.height
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    let p = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
    var n = 0
    for i in stride(from: 0, to: w * h, by: 1) {
        let r = Int(p[i*4]), g = Int(p[i*4+1]), b = Int(p[i*4+2])
        if r > 225 && g > 150 && g < 238 && b > 90 && b < 215 && r - b > 40 && r - g > 15 { n += 1 }
    }
    print(n)
}
