// Reads a window's text from a screenshot for apps that expose little to accessibility
// (Zed, games, canvas apps). `cute-desktop ocr` lists the text; `click n` clicks it with the mouse.
import AppKit
import ScreenCaptureKit
import Vision

/// Result holder for callbacks that finish on another thread (the CLI waits on a semaphore).
final class Box<T>: @unchecked Sendable { var value: T? }

private func ocrDebug(_ t: Date, _ what: String) { debug("ocr \(what): \(Int(Date().timeIntervalSince(t) * 1000)) ms") }

/// The app's front window: AX frame and title, plus the matching CGWindowID.
func ocrWindow(_ pid: pid_t) throws -> (id: CGWindowID, frame: CGRect, title: String) {
    let win = windowOf(appElement(pid))
    let axFrame = win.flatMap(frameOf)
    let title = win.flatMap { str(attr($0, "AXTitle")) } ?? ""
    let list = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    var best: (id: CGWindowID, frame: CGRect, score: Double)? = nil
    for w in list {
        guard (w[kCGWindowOwnerPID as String] as? Int32) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
              let id = w[kCGWindowNumber as String] as? CGWindowID,
              let bd = w[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: bd), r.width > 40, r.height > 40 else { continue }
        let onScreen = (w[kCGWindowIsOnscreen as String] as? Bool) ?? false
        // Lower is better: distance from the AX frame, else prefer the biggest on-screen window.
        let score: Double
        if let f = axFrame {
            score = abs(r.minX - f.minX) + abs(r.minY - f.minY) + abs(r.width - f.width) + abs(r.height - f.height) + (onScreen ? 0 : 5)
        } else {
            score = (onScreen ? 0 : 1e9) - r.width * r.height
        }
        if best == nil || score < best!.score { best = (id, r, score) }
    }
    guard let b = best, axFrame == nil || b.score < 40 else {
        throw Fail("app has no open window to read")
    }
    return (b.id, b.frame, title)
}

/// Screenshot one window (even if covered) with ScreenCaptureKit, at the display's backing scale.
func captureWindow(_ id: CGWindowID, _ frame: CGRect) throws -> CGImage {
    let perm = "ocr needs Screen Recording permission for this terminal/app (System Settings → Privacy & Security → Screen & System Audio Recording)"
    guard CGPreflightScreenCaptureAccess() else { throw Fail(perm) }
    let t = Date()
    let sem = DispatchSemaphore(value: 0)
    let content = Box<SCShareableContent>()
    let err = Box<Error>()
    SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { c, e in
        content.value = c; err.value = e; sem.signal()
    }
    guard sem.wait(timeout: .now() + 4) == .success else { throw Fail("screen capture timed out; \(perm)") }
    guard let c = content.value else { throw Fail("could not list windows (\(err.value?.localizedDescription ?? "?")); \(perm)") }
    guard let scw = c.windows.first(where: { $0.windowID == id }) else { throw Fail("window is not capturable (minimized or hidden?)") }
    ocrDebug(t, "list windows")

    let filter = SCContentFilter(desktopIndependentWindow: scw)
    let scale = CGFloat(SCShareableContent.info(for: filter).pointPixelScale)
    let cfg = SCStreamConfiguration()
    cfg.width = max(1, Int((frame.width * scale).rounded()))
    cfg.height = max(1, Int((frame.height * scale).rounded()))
    cfg.showsCursor = false
    cfg.ignoreShadowsSingleWindow = true
    cfg.captureResolution = .best
    let img = Box<CGImage>()
    SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { i, e in
        img.value = i; err.value = e; sem.signal()
    }
    guard sem.wait(timeout: .now() + 4) == .success else { throw Fail("screen capture timed out; \(perm)") }
    guard let image = img.value else { throw Fail("screen capture failed (\(err.value?.localizedDescription ?? "?")); \(perm)") }
    ocrDebug(t, "capture \(image.width)x\(image.height) @\(scale)x")
    return image
}

private struct TextBox { var text: String; var rect: CGRect; var conf: Float }   // rect in window points, top-left origin

/// One Vision pass. `.accurate` reads UI text much better than `.fast` (Finder: 114 vs 85 lines, no
/// merged columns) and takes ~0.3 s, but only once its model is compiled for this binary.
private func runVision(_ image: CGImage, accurate: Bool) throws -> [VNRecognizedTextObservation] {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = accurate ? .accurate : .fast
    req.usesLanguageCorrection = ProcessInfo.processInfo.environment["CUTE_DESKTOP_OCR_CORRECT"] != "0"
    // Hindi is in the accurate model (macOS 14+). Not checked with supportedRecognitionLanguages():
    // that call alone can cost a ~60 s model compile.
    req.recognitionLanguages = accurate ? ["en-US", "hi-IN"] : ["en-US"]
    do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([req]) } catch where accurate {
        req.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
    }
    return req.results ?? []
}

// The first `.accurate` request from a new binary (every ./build.sh) waits ~60 s while
// ANECompilerService compiles the model; later runs reuse the compiled copy. So: `.accurate` once a
// marker says this build is warm; until then `.fast`, while a detached `cute-desktop ocr` with
// CUTE_DESKTOP_OCR_WARM=1 compiles the model in the background (~1 min) and writes the marker.
private let ocrDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cute-desktop")
private let warmMark = ocrDir.appendingPathComponent("ocr-warm")
private let warmLock = ocrDir.appendingPathComponent("ocr-warm.lock").path

private func isWarm() -> Bool { (try? String(contentsOf: warmMark, encoding: .utf8)) == buildStamp }

/// Lock held by the warmer for its whole run; returns the fd, or nil when another warmer has it.
private func takeWarmLock() -> Int32? {
    try? FileManager.default.createDirectory(at: ocrDir, withIntermediateDirectories: true)
    let fd = open(warmLock, O_CREAT | O_RDWR, 0o644)
    guard fd >= 0 else { return nil }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return nil }
    return fd
}

private func startWarmer() {
    guard let fd = takeWarmLock() else { return }   // already warming
    flock(fd, LOCK_UN); close(fd)
    let exe = selfURL.path
    var env = ProcessInfo.processInfo.environment
    env["CUTE_DESKTOP_OCR_WARM"] = "1"
    env["CUTE_DESKTOP_STATE"] = ocrDir.appendingPathComponent("ocr-warm-state.json").path   // never touch the caller's ids
    env["CUTE_DESKTOP_SHOW"] = "0"
    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    var defaults = sigset_t()
    sigemptyset(&defaults); sigaddset(&defaults, SIGTERM); sigaddset(&defaults, SIGINT)
    posix_spawnattr_setsigdefault(&attr, &defaults)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF))
    var fa: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&fa)
    for f: Int32 in [0, 1, 2] { posix_spawn_file_actions_addopen(&fa, f, "/dev/null", f == 0 ? O_RDONLY : O_WRONLY, 0) }
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup(exe), strdup("ocr"), nil]
    let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, exe, &fa, &attr, argv, envp)
    argv.forEach { free($0) }; envp.forEach { free($0) }
    posix_spawn_file_actions_destroy(&fa)
    posix_spawnattr_destroy(&attr)
    debug("ocr warmer \(rc == 0 ? "started \(pid)" : "failed \(rc)")")
}

/// The warmer: run accurate on a window-sized image of text until a run is quick (the models are
/// compiled and cached; under load a compile can time out and Vision quietly runs uncompiled), then
/// mark this build warm.
private func warmUp() -> String {
    guard let fd = takeWarmLock() else { return "" }
    defer { flock(fd, LOCK_UN); close(fd) }
    let w = 2400, h = 1400
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return "" }
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let lines = ["Open File", "Recent Projects", "नमस्ते दुनिया", "Settings 42", "main.rs  lib.rs", "हिंदी टेक्स्ट"]
    for (i, s) in lines.enumerated() {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: CGFloat(26 + 6 * (i % 3)))]))
        ctx.textPosition = CGPoint(x: 60 + (i % 2) * 1100, y: h - 120 - i * 200)
        CTLineDraw(line, ctx)
    }
    guard let img = ctx.makeImage() else { return "" }
    for _ in 0..<6 {
        let t = Date()
        guard (try? runVision(img, accurate: true)) != nil else { return "" }
        if Date().timeIntervalSince(t) < 2 {
            try? buildStamp.write(to: warmMark, atomically: true, encoding: .utf8)
            return ""
        }
    }
    return ""
}

/// When accurate hangs mid-run, Vision in this process stays blocked behind it, so a fresh
/// `cute-desktop ocr` with CUTE_DESKTOP_OCR_FAST=1 reads the screenshot instead (and saves the state).
/// It gets the image as a file: a second capture from a child process tends to time out.
private func ocrInChild(_ pid: pid_t, _ image: CGImage, _ win: (id: CGWindowID, frame: CGRect, title: String)) throws -> String {
    guard let app = NSRunningApplication(processIdentifier: pid) else { throw Fail("app is gone") }
    let png = FileManager.default.temporaryDirectory.appendingPathComponent("cute-desktop-ocr-\(getpid()).png")
    defer { try? FileManager.default.removeItem(at: png) }
    guard let d = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil) else { throw Fail("ocr failed") }
    CGImageDestinationAddImage(d, image, nil)
    guard CGImageDestinationFinalize(d) else { throw Fail("ocr failed") }
    let p = Process()
    p.executableURL = selfURL
    p.arguments = ["ocr", "--app", app.bundleIdentifier ?? appName(app)]
    var env = ProcessInfo.processInfo.environment
    env["CUTE_DESKTOP_OCR_FAST"] = "1"
    env["CUTE_DESKTOP_OCR_IMAGE"] = png.path
    env["CUTE_DESKTOP_OCR_WIN"] = [win.frame.minX, win.frame.minY, win.frame.width, win.frame.height].map { "\($0)" }.joined(separator: ",")
    env["CUTE_DESKTOP_OCR_TITLE"] = win.title
    p.environment = env
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    if p.terminationStatus != 0 { throw Fail(text.hasPrefix("error: ") ? String(text.dropFirst(7)) : "ocr failed") }
    return text
}

/// Text boxes, or nil when accurate hung (the caller then reads the window in a child process).
private func recognize(_ image: CGImage, size: CGSize) throws -> [TextBox]? {
    let t = Date()
    let env = ProcessInfo.processInfo.environment
    var obs: [VNRecognizedTextObservation]? = nil
    var how = "fast"
    if env["CUTE_DESKTOP_OCR_FAST"] != "1" {
        if isWarm() {
            // Warm: accurate, with a deadline in case the compiled model was purged.
            let sem = DispatchSemaphore(value: 0)
            let box = Box<Result<[VNRecognizedTextObservation], Error>>()
            DispatchQueue.global(qos: .userInitiated).async { box.value = Result { try runVision(image, accurate: true) }; sem.signal() }
            let wait = (Double(env["CUTE_DESKTOP_OCR_WAIT_MS"] ?? "") ?? 3000) / 1000
            guard sem.wait(timeout: .now() + wait) == .success, let r = box.value else {
                try? FileManager.default.removeItem(at: warmMark)
                startWarmer()
                ocrDebug(t, "vision accurate timed out")
                return nil
            }
            obs = try r.get(); how = "accurate"
        } else {
            startWarmer()
            how = "fast (accurate model warming)"
        }
    }
    if obs == nil { obs = try runVision(image, accurate: false) }
    ocrDebug(t, "vision \(how)")
    return (obs ?? []).compactMap { o in
        guard let c = o.topCandidates(1).first else { return nil }
        let b = o.boundingBox   // normalized, bottom-left origin
        let r = CGRect(x: b.minX * size.width, y: (1 - b.maxY) * size.height, width: b.width * size.width, height: b.height * size.height)
        debug(String(format: "  raw %4.0f,%4.0f %4.0fx%3.0f %.2f ", r.minX, r.minY, r.width, r.height, c.confidence) + c.string)
        return TextBox(text: c.string.trimmingCharacters(in: .whitespacesAndNewlines), rect: r, conf: c.confidence)
    }
}

/// Icons read as text: a leading "{}", "@", "•", "=" or similar before the real label.
private func stripIconNoise(_ s: String) -> String {
    var words = s.split(separator: " ", omittingEmptySubsequences: true)
    while words.count > 1, let w = words.first, w.count <= 2, !w.contains(where: { $0.isLetter || $0.isNumber }) { words.removeFirst() }
    return words.joined(separator: " ")
}

/// Same-line boxes close together become one item.
private func mergeLines(_ boxes: [TextBox]) -> [TextBox] {
    let good = boxes.map { b -> TextBox in var b = b; b.text = stripIconNoise(b.text); return b }
        .filter { $0.conf >= 0.3 && $0.text.count >= 2 && $0.text.contains(where: { $0.isLetter || $0.isNumber }) }
    // Group into rows: a box joins a row when their vertical centers are within half a line height.
    var rows: [[TextBox]] = []
    for b in good.sorted(by: { $0.rect.midY < $1.rect.midY }) {
        if let i = rows.indices.last, let r = rows[i].last,
           abs(r.rect.midY - b.rect.midY) < min(r.rect.height, b.rect.height) * 0.5 {
            rows[i].append(b)
        } else {
            rows.append([b])
        }
    }
    var out: [TextBox] = []
    for row in rows {
        var cur: TextBox? = nil
        for b in row.sorted(by: { $0.rect.minX < $1.rect.minX }) {
            if var c = cur {
                let h = min(c.rect.height, b.rect.height)
                let gap = b.rect.minX - c.rect.maxX
                let similar = max(c.rect.height, b.rect.height) / max(h, 1) < 1.5
                // Vision already joins words a normal space apart; a split it left is usually a real gap.
                if gap < h * 0.3 && gap > -h && similar {
                    c.text += " " + b.text
                    c.rect = c.rect.union(b.rect)
                    c.conf = min(c.conf, b.conf)
                    cur = c
                    continue
                }
                out.append(c)
            }
            cur = b
        }
        if let c = cur { out.append(c) }
    }
    return out
}

/// Plain reading order: rows top to bottom, each row left to right.
private func rowOrder(_ bs: [TextBox]) -> [TextBox] {
    var rows: [[TextBox]] = []
    for b in bs.sorted(by: { $0.rect.midY < $1.rect.midY }) {
        if let i = rows.indices.last, let r = rows[i].last, abs(r.rect.midY - b.rect.midY) < min(r.rect.height, b.rect.height) * 0.5 {
            rows[i].append(b)
        } else { rows.append([b]) }
    }
    return rows.flatMap { $0.sorted { $0.rect.minX < $1.rect.minX } }
}

/// Reading order that keeps panes together (a sidebar is read before the editor beside it):
/// split at a wide empty vertical band when the two sides' lines don't line up (panes, not a
/// table or form), else at the widest empty horizontal band, recursively.
private func readingOrder(_ bs: [TextBox], depth: Int = 0) -> [TextBox] {
    if bs.count <= 2 || depth > 200 { return rowOrder(bs) }
    let hs = bs.map { $0.rect.height }.sorted()
    let lineH = max(hs[hs.count / 2], 6)
    // Empty vertical bands (x gaps), widest first.
    let byX = bs.sorted { $0.rect.minX < $1.rect.minX }
    var xGaps: [(at: CGFloat, w: CGFloat)] = []
    var reach = byX[0].rect.maxX
    for b in byX.dropFirst() {
        if b.rect.minX - reach >= max(14, lineH * 1.2) { xGaps.append(((reach + b.rect.minX) / 2, b.rect.minX - reach)) }
        reach = max(reach, b.rect.maxX)
    }
    for g in xGaps.sorted(by: { $0.w > $1.w }) {
        let left = bs.filter { $0.rect.midX < g.at }, right = bs.filter { $0.rect.midX >= g.at }
        let (small, big) = left.count <= right.count ? (left, right) : (right, left)
        // Table/form columns share rows: most lines on both sides sit ~1 pt from a partner. Panes
        // have their own line spacing, or (same spacing) only a few of the longer side's lines line up.
        func offs(_ a: [TextBox], _ b: [TextBox]) -> [CGFloat] {
            a.map { s in b.map { abs($0.rect.midY - s.rect.midY) }.min() ?? .infinity }.sorted()
        }
        let os = offs(small, big), ob = offs(big, small)
        let table = !os.isEmpty && os[os.count / 2] <= lineH * 0.2 && ob[ob.count / 2] <= lineH * 0.25
        if !table {
            // A lone label beside a pane (or misaligned panes): only split when it isn't a single row.
            if Set(bs.map { Int($0.rect.midY / lineH) }).count > 1 {
                return readingOrder(left, depth: depth + 1) + readingOrder(right, depth: depth + 1)
            }
        }
    }
    // Widest empty horizontal band.
    let byY = bs.sorted { $0.rect.minY < $1.rect.minY }
    var best: (at: CGFloat, w: CGFloat)? = nil
    var low = byY[0].rect.maxY
    for b in byY.dropFirst() {
        let w = b.rect.minY - low
        if w > 0, best == nil || w > best!.w { best = ((low + b.rect.minY) / 2, w) }
        low = max(low, b.rect.maxY)
    }
    guard let cut = best else { return rowOrder(bs) }
    return readingOrder(bs.filter { $0.rect.midY < cut.at }, depth: depth + 1) + readingOrder(bs.filter { $0.rect.midY >= cut.at }, depth: depth + 1)
}

func ocrLook(pid: pid_t) throws -> String {
    if ProcessInfo.processInfo.environment["CUTE_DESKTOP_OCR_WARM"] == "1" { return warmUp() }
    let t = Date()
    var name = NSRunningApplication(processIdentifier: pid).map(appName) ?? "?"
    let win: (id: CGWindowID, frame: CGRect, title: String)
    let image: CGImage
    let env = ProcessInfo.processInfo.environment
    if let path = env["CUTE_DESKTOP_OCR_IMAGE"] {   // a screenshot from the parent (see ocrInChild), or a saved 2x one for testing
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw Fail("can't read \(path)") }
        image = img
        let v = (env["CUTE_DESKTOP_OCR_WIN"] ?? "").split(separator: ",").compactMap { Double($0) }
        if v.count == 4 {
            win = (0, CGRect(x: v[0], y: v[1], width: v[2], height: v[3]), env["CUTE_DESKTOP_OCR_TITLE"] ?? "")
        } else {
            name = (path as NSString).lastPathComponent
            win = (0, CGRect(x: 0, y: 0, width: img.width / 2, height: img.height / 2), name)
        }
    } else {
        do { win = try ocrWindow(pid) } catch {
            var st = loadState()
            st.pid = pid; st.app = name; st.window = ""; st.refs = [:]; st.next = 1; saveState(st)
            return "app \(quote(name)) has no open window"
        }
        ocrDebug(t, "find window")
        image = try captureWindow(win.id, win.frame)
    }
    if let p = env["CUTE_DESKTOP_OCR_SAVE"],   // debugging: keep the screenshot
       let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: p) as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(d, image, nil); CGImageDestinationFinalize(d)
    }
    guard let boxes = try recognize(image, size: win.frame.size) else { return try ocrInChild(pid, image, win) }
    let items = readingOrder(mergeLines(boxes))
    var st = loadState()
    st.pid = pid; st.app = name; st.window = win.title
    st.refs = [:]; st.next = 1
    // Remember where the window was, so a click can follow it if it moves.
    st.refs["ocrwin"] = Ref(p: [], r: "OCRWindow", l: win.title, pid: pid, root: "ocrwin",
                            f: [win.frame.minX, win.frame.minY, win.frame.width, win.frame.height])
    var out = ["app \(quote(name)) (ocr)"]
    if items.isEmpty { out.append("(no text found)") }
    for (i, it) in items.enumerated() {
        if i >= budget { out.append("… \(items.count - i) more lines (use --all)"); break }
        let n = st.next; st.next += 1
        let f = [win.frame.minX + it.rect.minX, win.frame.minY + it.rect.minY, it.rect.width, it.rect.height].map { Double(($0 * 10).rounded() / 10) }
        st.refs[String(n)] = Ref(p: [], r: "OCRText", l: it.text, pid: pid, root: "ocr", f: f)
        out.append("\(n) text \(quote(clip(it.text, 100)))")
    }
    let text = out.joined(separator: "\n")
    st.screen = text
    saveState(st)
    ocrDebug(t, "total")
    return text
}

/// Glide the agent cursor to a screen rect and show a click there (showAct takes an AX element).
private func showActAt(_ kind: String, _ f: [Double]) {
    let env = ProcessInfo.processInfo.environment
    if env["CUTE_DESKTOP_SHOW"] == "0" { return }
    let tg = Target(ref: nil, pid: 0, window: "", frame: f)
    guard (try? sendOverlay(OverlayCmd(op: "act", targets: [tg], kind: kind, worker: workerName))) != nil else { return }
    usleep(UInt32((Double(env["CUTE_DESKTOP_SHOW_MS"] ?? "") ?? 320) * 1000))
}

func ocrClick(_ id: Int, _ ref: Ref) throws -> String {
    let st = loadState()
    guard var f = ref.f, f.count == 4 else { throw Fail("element \(id) has no position; run ocr") }
    let pid = ref.pid ?? st.pid
    guard NSRunningApplication(processIdentifier: pid) != nil else { throw Fail("app is gone; run ocr") }
    // If the window moved since the ocr, move the point with it.
    if let old = st.refs["ocrwin"]?.f, old.count == 4, let now = try? ocrWindow(pid).frame {
        if abs(now.width - old[2]) > 2 || abs(now.height - old[3]) > 2 { throw Fail("the window changed size; run ocr again") }
        f[0] += now.minX - old[0]; f[1] += now.minY - old[1]
    }
    let pt = CGPoint(x: f[0] + f[2] / 2, y: f[1] + f[3] / 2)
    showActAt("click", f)
    try withFocus(pid, "this click") { mouseClick(pt) }
    usleep(400_000)
    return "clicked \(id) \(quote(clip(ref.l, 60)))\n" + (try ocrLook(pid: pid))
}

/// Where `label` really is in the app's window (screen points), nearest to `near`. For apps whose
/// accessibility frames are wrong (WhatsApp's search results sit over the sidebar): find the text on
/// a screenshot instead. Text fields are skipped (a search box holding the same words).
func ocrFind(_ label: String, pid: pid_t, near: CGPoint, avoid: [CGRect] = []) -> CGPoint? {
    guard let (id, frame, _) = try? ocrWindow(pid), let img = try? captureWindow(id, frame),
          let boxes = (try? recognize(img, size: frame.size)) ?? nil else { return nil }
    func norm(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
    let want = norm(label)
    guard want.count >= 2 else { return nil }
    let head = String(want.prefix(24))
    var best: (CGPoint, CGFloat)? = nil
    for b in boxes {
        let t = norm(b.text)
        guard t.count >= 3, t == want || t.hasPrefix(head) || (want.hasPrefix(t) && t.count >= min(want.count, 4)) else { continue }
        let p = CGPoint(x: frame.minX + b.rect.midX, y: frame.minY + b.rect.midY)
        if avoid.contains(where: { $0.contains(p) }) { continue }
        // Wrong frames are mostly off sideways, so up/down distance counts more.
        let d = hypot((p.x - near.x) * 0.3, p.y - near.y)
        if best == nil || d < best!.1 { best = (p, d) }
    }
    debug("ocrFind \(label): \(best.map { "\(Int($0.0.x)),\($0.0.y)" } ?? "none")")
    return best?.0
}
