// `cute-desktop see [screen]`: a screenshot for models that can look at images, with every element
// number from the look drawn on it as a small tag, so what the model sees maps straight to `click n`.
// Saves a downscaled JPEG and prints its path, then the usual look text.
import AppKit
import ScreenCaptureKit

/// The main display (menu bar one), or the one holding `pt`, as an image plus its frame in global top-left coordinates.
func captureMainDisplay(containing pt: CGPoint? = nil) throws -> (CGImage, CGRect) {
    let perm = "see needs Screen Recording permission for this terminal/app (System Settings → Privacy & Security → Screen & System Audio Recording)"
    guard CGPreflightScreenCaptureAccess() else { throw Fail(perm) }
    let sem = DispatchSemaphore(value: 0)
    let content = Box<SCShareableContent>()
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in content.value = c; sem.signal() }
    guard sem.wait(timeout: .now() + 4) == .success, let c = content.value else { throw Fail("screen capture timed out; \(perm)") }
    let mainID = CGMainDisplayID()
    let there = pt.flatMap { p in c.displays.first { CGDisplayBounds($0.displayID).contains(p) } }
    guard let d = there ?? c.displays.first(where: { $0.displayID == mainID }) ?? c.displays.first else { throw Fail("no display") }
    // Leave our own drawings (overlay, agent cursor) out of the picture.
    let overlay = overlayPid() ?? -1
    let mine = c.windows.filter { w in
        let owner = w.owningApplication?.processID ?? -2
        return owner == overlay || owner == getpid()
    }
    let filter = SCContentFilter(display: d, excludingWindows: mine)
    let cfg = SCStreamConfiguration()
    let scale = CGFloat(SCShareableContent.info(for: filter).pointPixelScale)
    cfg.width = Int(CGFloat(d.width) * scale); cfg.height = Int(CGFloat(d.height) * scale)
    cfg.showsCursor = false
    let img = Box<CGImage>()
    SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { i, _ in img.value = i; sem.signal() }
    guard sem.wait(timeout: .now() + 4) == .success, let image = img.value else { throw Fail("screen capture failed; \(perm)") }
    return (image, CGDisplayBounds(d.displayID))
}

let seePink = CGColor(red: 1, green: 0.22, blue: 0.5, alpha: 1)

/// Scale to at most `maxPx` on the long side and draw the element tags.
private func tagged(_ image: CGImage, area: CGRect, frames: [Int: CGRect], maxPx: CGFloat) -> CGImage? {
    let s = min(1, maxPx / CGFloat(max(image.width, image.height)))
    let w = max(1, Int(CGFloat(image.width) * s)), h = max(1, Int(CGFloat(image.height) * s))
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let k = CGFloat(w) / area.width   // output pixels per screen point
    // Flip so we can draw in the screen's top-left coordinates.
    ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
    let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
    defer { NSGraphicsContext.restoreGraphicsState() }
    let font = NSFont.monospacedDigitSystemFont(ofSize: max(10, 11 * min(k, 1.3)), weight: .bold)
    var taken: [CGRect] = []
    // Small elements last, so their tags sit on top of the big containers'.
    for (id, f) in frames.sorted(by: { $0.value.width * $0.value.height > $1.value.width * $1.value.height }) {
        let r = CGRect(x: (f.minX - area.minX) * k, y: (f.minY - area.minY) * k, width: f.width * k, height: f.height * k)
        guard r.width >= 3, r.height >= 3, r.intersects(CGRect(x: 0, y: 0, width: w, height: h)) else { continue }
        ctx.setStrokeColor(seePink.copy(alpha: 0.75)!); ctx.setLineWidth(1)
        ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
        let label = NSAttributedString(string: "\(id)", attributes: [.font: font, .foregroundColor: NSColor.white])
        let sz = label.size()
        var tag = CGRect(x: r.minX, y: r.minY, width: sz.width + 4, height: sz.height)
        if taken.contains(where: { $0.intersects(tag) }) { tag.origin.x = max(0, r.maxX - tag.width) }  // dodge a neighbour's tag
        ctx.setFillColor(seePink); ctx.fill(tag)
        label.draw(at: CGPoint(x: tag.minX + 2, y: tag.minY))
        taken.append(tag)
    }
    return ctx.makeImage()
}

func see(pid: pid_t, wholeScreen: Bool) throws -> String {
    lastFrames = [:]   // look leaves an earlier look's frames in place when the app has no window
    let text = try look(pid: pid)
    let image: CGImage, area: CGRect
    if wholeScreen {
        // With several displays, the one the app is on: its elements are the ones being tagged.
        let f = windowOf(appElement(pid)).flatMap(frameOf)
        (image, area) = try captureMainDisplay(containing: f.map { CGPoint(x: $0.midX, y: $0.midY) })
    } else {
        let win: (id: CGWindowID, frame: CGRect, title: String)
        do { win = try ocrWindow(pid) } catch { return text + "\n(no window to see; try: cute-desktop see screen)" }
        image = try captureWindow(win.id, win.frame)
        area = win.frame
    }
    let env = ProcessInfo.processInfo.environment
    let maxPx = CGFloat(Double(env["CUTE_DESKTOP_SEE_PX"] ?? "") ?? 1280)
    guard let out = tagged(image, area: area, frames: lastFrames, maxPx: maxPx) else { throw Fail("could not draw the screenshot") }
    let path = env["CUTE_DESKTOP_SEE_OUT"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            ".cute-desktop/" + (workerName.isEmpty ? "see.jpg" : "see-\(workerName).jpg"))
    try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(path as CFURL, "public.jpeg" as CFString, 1, nil) else { throw Fail("can't write \(path.path)") }
    CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw Fail("can't write \(path.path)") }
    return "screenshot \(path.path) (\(out.width)x\(out.height); pink tags = element numbers)\n" + text
}
