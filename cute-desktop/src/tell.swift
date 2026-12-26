// `cute-desktop tell "text"`: write an answer straight onto the screen, in the calmest empty area big
// enough for it (no card), like Skydive's on-screen notes. Answers fade; questions stay a minute.
// An empty text removes this worker's note.
import AppKit

let tellFont = NSFont.systemFont(ofSize: 20, weight: .semibold)
let tellMaxWidth: CGFloat = 420
/// Measured and drawn with the same style, so no line gets cut off.
let tellParagraph: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineSpacing = 3; return p }()

/// The text's size when wrapped to `width`.
func tellSize(_ text: String, width: CGFloat) -> CGSize {
    let r = (text as NSString).boundingRect(with: CGSize(width: width, height: 2000), options: [.usesLineFragmentOrigin],
                                            attributes: [.font: tellFont, .paragraphStyle: tellParagraph])
    return CGSize(width: ceil(r.width) + 6, height: ceil(r.height) + 8)
}

/// Grayscale pixels of a downscaled screenshot.
private struct Gray {
    let w: Int, h: Int
    var px: [Float]
    init?(_ img: CGImage, width: Int) {
        w = width
        h = max(1, Int(Double(img.height) * Double(width) / Double(img.width)))
        px = [Float](repeating: 0, count: w * h)
        var bytes = [UInt8](repeating: 0, count: w * h)
        let (cols, rows) = (w, h)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: cols,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: cols, height: rows))
            return true
        }
        guard ok else { return nil }
        // The bitmap's first row in memory is the top of the picture, so no flip.
        for i in 0..<(w * h) { px[i] = Float(bytes[i]) / 255 }
    }
    subscript(x: Int, y: Int) -> Float { px[y * w + x] }
}

/// The screenshot `tell` is placing its text on, shared by its tries at different sizes.
private var tellShot: (g: Gray, area: CGRect)? = nil

/// The calmest place on screen for a box of `size` points: (rect in screen points, top-left origin; dark background?).
func emptySpot(for size: CGSize, near anchor: CGPoint?) -> (CGRect, Bool)? {
    if tellShot == nil, let (img, area) = try? captureMainDisplay(), let g = Gray(img, width: 240) { tellShot = (g, area) }
    guard let (g, area) = tellShot else { return nil }
    let k = area.width / CGFloat(g.w)                    // screen points per pixel
    // Busy = edges: the larger of the horizontal and vertical change around each pixel.
    let cell = 3                                         // pixels per grid cell (~18 pt)
    let cw = g.w / cell, ch = g.h / cell
    var busy = [Int](repeating: 0, count: cw * ch), lum = [Float](repeating: 0, count: cw * ch)
    for cy in 0..<ch {
        for cx in 0..<cw {
            var edge: Float = 0, sum: Float = 0
            for y in (cy * cell)..<min(g.h - 1, (cy + 1) * cell) {
                for x in (cx * cell)..<min(g.w - 1, (cx + 1) * cell) {
                    let v = g[x, y]
                    sum += v
                    edge = max(edge, abs(v - g[x + 1, y]), abs(v - g[x, y + 1]))
                }
            }
            busy[cy * cw + cx] = edge > 0.06 ? 1 : 0
            lum[cy * cw + cx] = sum / Float(cell * cell)
        }
    }
    // Keep clear of the menu bar and the Dock.
    let visible = NSScreen.screens.first.map { s -> CGRect in
        let v = s.visibleFrame, f = s.frame
        return CGRect(x: v.minX, y: f.maxY - v.maxY, width: v.width, height: v.height)   // top-left origin
    } ?? area
    // Prefix sums for "any busy cell in this window?"
    var ps = [Int](repeating: 0, count: (cw + 1) * (ch + 1))
    for y in 0..<ch { for x in 0..<cw {
        ps[(y + 1) * (cw + 1) + x + 1] = busy[y * cw + x] + ps[y * (cw + 1) + x + 1] + ps[(y + 1) * (cw + 1) + x] - ps[y * (cw + 1) + x]
    } }
    func busyIn(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Int {
        ps[(y + h) * (cw + 1) + x + w] - ps[y * (cw + 1) + x + w] - ps[(y + h) * (cw + 1) + x] + ps[y * (cw + 1) + x]
    }
    let cellPt = CGFloat(cell) * k
    let pad: CGFloat = 18                                // breathing room around the text
    let needW = Int(ceil((size.width + pad * 2) / cellPt)), needH = Int(ceil((size.height + pad * 2) / cellPt))
    guard needW <= cw, needH <= ch else { return nil }
    let target = anchor ?? CGPoint(x: area.midX, y: area.minY + area.height * 0.4)
    var best: (CGRect, Float, CGFloat)? = nil            // rect, luminance, distance
    for y in 0...(ch - needH) {
        for x in 0...(cw - needW) {
            let r = CGRect(x: area.minX + CGFloat(x) * cellPt + pad, y: area.minY + CGFloat(y) * cellPt + pad,
                           width: size.width, height: size.height)
            guard visible.contains(r), busyIn(x, y, needW, needH) == 0 else { continue }
            let d = hypot(r.midX - target.x, r.midY - target.y)
            if best == nil || d < best!.2 {
                var l: Float = 0
                for yy in y..<(y + needH) { for xx in x..<(x + needW) { l += lum[yy * cw + xx] } }
                best = (r, l / Float(needW * needH), d)
            }
        }
    }
    guard let b = best else { return nil }
    return (b.0, b.1 < 0.5)
}

func tell(_ text: String, seconds: Double?) throws -> String {
    let worker = workerName
    if text.isEmpty {
        try sendOverlay(OverlayCmd(op: "tell", text: "", worker: worker), start: false)
        return "cleared"
    }
    let question = text.hasSuffix("?")
    let life = seconds ?? (question ? 60 : min(20, 5 + Double(text.count) / 15))
    // Near the agent's last action if there was one (the front window otherwise).
    var anchor: CGPoint? = nil
    if let w = (try? targetPid(nil)).flatMap({ windowOf(appElement($0)) }), let f = frameOf(w) { anchor = CGPoint(x: f.midX, y: f.midY) }
    tellShot = nil
    defer { tellShot = nil }
    var size = tellSize(text, width: tellMaxWidth)
    var spot = emptySpot(for: size, near: anchor)
    if spot == nil {   // narrower, taller
        size = tellSize(text, width: 300)
        spot = emptySpot(for: size, near: anchor)
    }
    guard let s = NSScreen.screens.first else { throw Fail("no display to write on") }
    let (rect, dark) = spot ?? ({
        // Nowhere calm: top right under the menu bar, on a dark backing.
        let top = s.frame.maxY - s.visibleFrame.maxY
        return (CGRect(x: s.frame.maxX - size.width - 30, y: top + 24, width: size.width, height: size.height), true)
    })()
    let tone = spot == nil ? "backed" : (dark ? "dark" : "light")
    try sendOverlay(OverlayCmd(op: "tell", text: text, targets: [Target(ref: nil, pid: 0, window: "", frame: [rect.minX, rect.minY, rect.width, rect.height])],
                               seconds: life, kind: tone, worker: worker))
    return "told at \(Int(rect.minX)),\(Int(rect.minY)) (\(tone))"
}
