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
    let wid = windowId(win)
    let title = win.flatMap { str(attr($0, "AXTitle")) } ?? ""
    let list = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    var best: (id: CGWindowID, frame: CGRect, score: Double)? = nil
    for w in list {
        guard (w[kCGWindowOwnerPID as String] as? Int32) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
              let id = w[kCGWindowNumber as String] as? CGWindowID,
              let bd = w[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: bd), r.width > 40, r.height > 40 else { continue }
        if wid > 0, id == wid { return (id, r, title) }   // else (no id from accessibility) the best match by place
        if ((w[kCGWindowAlpha as String] as? Double) ?? 1) < 0.05 { continue }   // invisible helper windows
        let onScreen = (w[kCGWindowIsOnscreen as String] as? Bool) ?? false
        // Windows stacked at the same place (tabs, two maximized windows): the title tells them apart.
        let name = (w[kCGWindowName as String] as? String) ?? ""
        let wrongTitle = !name.isEmpty && !title.isEmpty && name != title
        // An app without windows still owns small hidden ones (Finder: a blank 64x64).
        if axFrame == nil, !onScreen, r.width < 100 || r.height < 100 { continue }
        // Lower is better: distance from the AX frame, else prefer the biggest on-screen window.
        let score: Double
        if let f = axFrame {
            score = abs(r.minX - f.minX) + abs(r.minY - f.minY) + abs(r.width - f.width) + abs(r.height - f.height) + (onScreen ? 0 : 5) + (wrongTitle ? 3 : 0)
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

/// Windows already listed by this process: listing them all again costs more than the capture itself.
private var listedWindows: [CGWindowID: SCWindow] = [:]

/// Screenshot one window (even if covered) with ScreenCaptureKit, at the display's backing scale.
func captureWindow(_ id: CGWindowID, _ frame: CGRect) throws -> CGImage {
    let perm = "ocr needs Screen Recording permission for this terminal/app (System Settings → Privacy & Security → Screen & System Audio Recording)"
    guard CGPreflightScreenCaptureAccess() else { throw Fail(perm) }
    // Only while it hasn't moved or changed size: the listing holds the window's old frame and scale.
    if let w = listedWindows[id], w.frame == frame, let img = try? shoot(w, frame, perm) { return img }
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
    listedWindows[id] = scw
    return try shoot(scw, frame, perm)
}

private func shoot(_ scw: SCWindow, _ frame: CGRect, _ perm: String) throws -> CGImage {
    let t = Date()
    let sem = DispatchSemaphore(value: 0)
    let err = Box<Error>()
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

/// The builds that are warm, one per line: another copy (Cute Touch ships one) must not undo ours.
private func warmBuilds() -> [String] {
    ((try? String(contentsOf: warmMark, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
}
private func isWarm() -> Bool { warmBuilds().contains(buildStamp) }
private func setWarm(_ warm: Bool) {
    let rest = warmBuilds().filter { $0 != buildStamp }.suffix(4)
    try? (rest + (warm ? [buildStamp] : [])).joined(separator: "\n").write(to: warmMark, atomically: true, encoding: .utf8)
}

/// Lock held by the warmer for its whole run; returns the fd, or nil when another warmer has it.
private func takeWarmLock() -> Int32? {
    try? FileManager.default.createDirectory(at: ocrDir, withIntermediateDirectories: true)
    let fd = open(warmLock, O_CREAT | O_RDWR, 0o644)
    guard fd >= 0 else { return nil }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return nil }
    return fd
}

// On some Macs the accurate model never loads, and each try costs over a minute of CPU. So a try is noted
// before it starts (one that crashes or is killed counts too) and only success removes the note. The
// next one waits 30 min, then 2 h, 8 h, a day; a new build or macOS update doesn't wait.
private let triesFile = ocrDir.appendingPathComponent("ocr-warm-tries")   // "build macOS tries time" per line
private let warmKey: String = {
    var os = [CChar](repeating: 0, count: 64), size = 63
    sysctlbyname("kern.osversion", &os, &size, nil, 0)
    return buildStamp + " " + String(cString: os)
}()

private func warmTries() -> [String] {
    ((try? String(contentsOf: triesFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
}
/// How many tries this build made on this macOS, and how long until the next may start (0: now).
private func warmWait() -> (tries: Int, wait: Double) {
    guard let l = warmTries().last(where: { $0.hasPrefix(warmKey + " ") }) else { return (0, 0) }
    let f = l.split(separator: " ")
    guard f.count == 4, let n = Int(f[2]), n > 0, let at = Double(f[3]) else { return (0, 0) }
    let tries = min(n, 9), ago = Date().timeIntervalSince1970 - at
    let pause = min(1800 * pow(4, Double(tries - 1)), 86400)
    return (tries, ago >= 0 && ago < pause ? pause - ago : 0)   // noted in the future: the clock was set back
}
/// Only called with the warm lock held. False when it can't be saved and read back.
private func noteTries(_ n: Int) -> Bool {
    let rest = warmTries().filter { !$0.hasPrefix(warmKey + " ") }.suffix(4)
    let line = "\(warmKey) \(n) \(Int(Date().timeIntervalSince1970))"
    try? (rest + (n > 0 ? [line] : [])).joined(separator: "\n").write(to: triesFile, atomically: true, encoding: .utf8)
    return warmTries().contains(line) == (n > 0)
}

private func startWarmer() {
    let (tries, wait) = warmWait()
    if wait > 0 { return debug("ocr warmer: tried \(tries) times, next in \(Int(wait / 60)) min") }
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
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))   // don't inherit our lock files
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
    // Look again under the lock: another warmer may have just finished. With nowhere to save the note,
    // success couldn't be saved either, so there's no point in trying.
    let (tries, wait) = warmWait()
    guard !isWarm(), wait == 0, noteTries(tries + 1) else { return "" }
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
            setWarm(true)
            if isWarm() { _ = noteTries(0) }
            return ""
        }
    }
    return ""
}

// Being stopped mid-read ends in exit(), which skips `defer`: don't leave a picture of the user's
// window or a running child behind.
private var ocrTemp: String? = nil
private var ocrChild: pid_t = 0
private let ocrCleanup: Void = {
    atexit {
        if ocrChild > 0 { kill(ocrChild, SIGKILL) }
        if let p = ocrTemp { unlink(p) }
    }
}()

/// When accurate hangs mid-run, Vision in this process stays blocked behind it, so a fresh
/// `cute-desktop ocr` with CUTE_DESKTOP_OCR_FAST=1 reads the screenshot instead (and saves the state).
/// It gets the image as a file: a second capture from a child process tends to time out.
private func ocrInChild(_ pid: pid_t, _ image: CGImage, _ win: (id: CGWindowID, frame: CGRect, title: String)) throws -> String {
    let png = FileManager.default.temporaryDirectory.appendingPathComponent("cute-desktop-ocr-\(getpid()).png")
    _ = ocrCleanup
    ocrTemp = png.path
    defer { try? FileManager.default.removeItem(at: png); ocrTemp = nil }
    guard let d = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil) else { throw Fail("ocr failed") }
    CGImageDestinationAddImage(d, image, nil)
    guard CGImageDestinationFinalize(d) else { throw Fail("ocr failed") }
    let p = Process()
    p.executableURL = selfURL
    p.arguments = ["ocr"] + (budget > 150 ? ["--all"] : [])
    var env = ProcessInfo.processInfo.environment
    env["CUTE_DESKTOP_OCR_FAST"] = "1"
    env["CUTE_DESKTOP_OCR_PID"] = "\(pid)"   // not a name: that can find another copy of the app
    env["CUTE_DESKTOP_OCR_IMAGE"] = png.path
    env["CUTE_DESKTOP_OCR_WIN"] = [win.frame.minX, win.frame.minY, win.frame.width, win.frame.height, CGFloat(win.id)].map { "\($0)" }.joined(separator: ",")
    env["CUTE_DESKTOP_OCR_TITLE"] = win.title
    p.environment = env
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    try p.run()
    let child = p.processIdentifier
    ocrChild = child
    // Vision can hang in the child too: never wait for it forever.
    let watchdog = DispatchWorkItem { kill(child, SIGKILL) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    watchdog.cancel()
    ocrChild = 0
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    if p.terminationStatus != 0 {
        for prefix in ["not sent: ", "unsure: ", "error: "] where text.hasPrefix(prefix) { throw Fail(String(text.dropFirst(prefix.count))) }
        throw Fail("ocr failed")
    }
    return text
}

private var readFast = false   // which model the last read used: the two spell some lines differently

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
                setWarm(false)
                startWarmer()
                ocrDebug(t, "vision accurate timed out")
                return nil
            }
            if let found = try? r.get() { obs = found; how = "accurate" }   // else fall back to fast
        } else {
            startWarmer()
            how = "fast (accurate model not ready)"
        }
    }
    readFast = obs == nil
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
    let pid = ProcessInfo.processInfo.environment["CUTE_DESKTOP_OCR_PID"].flatMap { pid_t($0) } ?? pid   // set by ocrInChild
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
        if v.count >= 4 {
            win = (v.count > 4 ? CGWindowID(v[4]) : 0, CGRect(x: v[0], y: v[1], width: v[2], height: v[3]), env["CUTE_DESKTOP_OCR_TITLE"] ?? "")
        } else {
            name = (path as NSString).lastPathComponent
            win = (0, CGRect(x: 0, y: 0, width: img.width / 2, height: img.height / 2), name)
        }
    } else {
        do { win = try ocrWindow(pid) } catch {
            var st = loadState()
            st.pid = pid; st.app = name; st.window = ""; st.wid = 0; st.pinned = false; st.refs = [:]; st.next = 1
            st.screen = "app \(quote(name)) has no open window"
            saveState(st)
            return st.screen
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
    st.wid = win.id; st.pinned = pinnedWid != nil && pinnedWid == win.id   // as look does: later commands stay on this window
    st.refs = [:]; st.next = 1
    // Remember which window it was and where, so a click can follow it if it moves (and which model read it).
    st.refs["ocrwin"] = Ref(p: [Int(win.id), readFast ? 1 : 0], r: "OCRWindow", l: win.title, pid: pid, root: "ocrwin",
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

/// Where an ocr item is now: its window may have moved since the ocr.
func ocrFrame(_ ref: Ref, _ st: State) throws -> [Double] {
    guard var f = ref.f, f.count == 4 else { throw Fail("that text has no position; run ocr") }
    guard let win = st.refs["ocrwin"], let old = win.f, old.count == 4 else { return f }
    var now: CGRect? = nil
    if let id = win.p.first, id > 0 {
        // The very window that was read, not whichever of the app's windows has the focus by now.
        let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]])?.first
        now = (info?[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        if now == nil { throw Fail("the window that text was in is closed; run ocr again") }
    } else {
        now = (try? ocrWindow(ref.pid ?? st.pid))?.frame
    }
    if let now {
        if abs(now.width - old[2]) > 2 || abs(now.height - old[3]) > 2 { throw Fail("the window changed size; run ocr again") }
        f[0] += now.minX - old[0]; f[1] += now.minY - old[1]
    }
    return f
}

/// Of the app's own windows, is `id` the one on top at this point?
private func windowOnTop(_ id: CGWindowID, _ pt: CGPoint, pid: pid_t) -> Bool {
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    for w in list {   // front to back
        guard (w[kCGWindowOwnerPID as String] as? Int32) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
              ((w[kCGWindowAlpha as String] as? Double) ?? 1) >= 0.05,
              let bd = w[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: bd), r.contains(pt) else { continue }
        return (w[kCGWindowNumber as String] as? CGWindowID) == id
    }
    return false
}

func ocrClick(_ id: Int, _ ref: Ref) throws -> String {
    let st = loadState()
    let pid = ref.pid ?? st.pid
    guard NSRunningApplication(processIdentifier: pid) != nil else { throw Fail("app is gone; run ocr") }
    _ = try ocrFrame(ref, st)   // fail before switching apps when the window is gone
    func spot() throws -> (CGPoint, [Double]) {
        let f = try ocrFrame(ref, st)
        return (CGPoint(x: f[0] + f[2] / 2, y: f[1] + f[3] / 2), f)
    }
    let win = UInt32(st.refs["ocrwin"]?.p.first ?? 0)
    if !forceMouse {
        // Straight into the window: it can be covered, and the pointer stays put.
        showActAt("click", try spot().1)
        try directClick(try spot().0, pid: pid, wid: win)
    } else {
        try withFocus(pid, "this click") {
            // Placed once the app is in front: coming forward can move or switch its windows.
            let (pt, f) = try spot()
            if win > 0, !windowOnTop(CGWindowID(win), pt, pid: pid) { throw Fail("another window of the app covers that text now; run ocr again") }
            showActAt("click", f)
            try mouseClick(pt, pid: pid)
        }
    }
    return try ocrSettle(pid, before: st.screen, msg: "clicked \(id) \(quote(clip(ref.l, 60)))")
}

/// The same text? One of the two may have been cut short ("… 40 more lines"): then compare what both have.
private func sameScreen(_ a: String, _ b: String) -> Bool {
    if a == b { return true }
    func parts(_ s: String) -> (lines: [Substring], total: Int) {
        var l = s.split(separator: "\n", omittingEmptySubsequences: false)
        guard let last = l.last, last.hasPrefix("… "), let more = last.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else { return (l, l.count) }
        l.removeLast()
        return (l, l.count + more)
    }
    let x = parts(a), y = parts(b), n = min(x.lines.count, y.lines.count)
    return x.total == y.total && x.lines.prefix(n) == y.lines.prefix(n)
}

/// After a click on ocr text: read the window again and say whether anything changed.
func ocrSettle(_ pid: pid_t, before: String, msg: String) throws -> String {
    let saved = loadState()
    let mode = saved.refs["ocrwin"]?.p.dropFirst().first
    // Read with the model that read `before`: the other one spells some lines differently, which
    // would look like a change.
    let envFast = ProcessInfo.processInfo.environment["CUTE_DESKTOP_OCR_FAST"]
    if mode == 1 { setenv("CUTE_DESKTOP_OCR_FAST", "1", 1) }
    func resetEnv() { if let envFast { setenv("CUTE_DESKTOP_OCR_FAST", envFast, 1) } else { unsetenv("CUTE_DESKTOP_OCR_FAST") } }
    defer {
        resetEnv()
        // Inside a chain the later steps use the numbers it was planned from.
        if quietSettle { var s = saved; s.screen = loadState().screen; saveState(s) }
    }
    var text = "", same = true
    do {
        usleep(400_000)
        let start = Date()
        while true {
            text = try ocrLook(pid: pid)
            same = sameScreen(text, before)
            if !same || Date().timeIntervalSince(start) > 1.5 { break }
            usleep(250_000)
        }
        let after = loadState().refs["ocrwin"]?.p.dropFirst().first
        if !same, let mode, let after, mode != after {
            outcome = .unsure
            return "unsure: \(msg) once; can't tell whether the screen changed. Check before repeating\n" + text
        }
        // The better model is ready by now: give its reading (and numbers) from here on.
        if mode == 1, envFast != "1", !quietSettle, isWarm() { resetEnv(); text = try ocrLook(pid: pid) }
    } catch {
        // The click went out: never let this look like it wasn't sent.
        outcome = .unsure
        return "unsure: \(msg) once; couldn't read the screen after it (\((error as? Fail)?.msg ?? "\(error)")). Check before repeating"
    }
    if same {
        outcome = .unsure
        return "unsure: \(msg) once; nothing on screen changed. It may still have worked: check before repeating\n" + text
    }
    return "done: \(msg)\n" + text
}

/// Where `label` really is in the app's window (screen points), nearest to `near`. For apps whose
/// accessibility frames are wrong (WhatsApp's search results sit over the sidebar): find the text on
/// a screenshot instead. Text fields are skipped (a search box holding the same words).
/// Nil when several places match equally well: with wrong frames, "nearest" would be a guess.
func ocrFind(_ label: String, pid: pid_t, near: CGPoint, avoid: [CGRect] = []) -> CGPoint? {
    guard let (id, frame, _) = try? ocrWindow(pid), let img = try? captureWindow(id, frame),
          let boxes = (try? recognize(img, size: frame.size)) ?? nil else { return nil }
    func norm(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
    let want = norm(label)
    guard want.count >= 2 else { return nil }
    let head = String(want.prefix(24))
    var hits: [[CGPoint]] = [[], [], []]   // exact, starts with the label, start of the label
    for b in boxes {
        let t = norm(b.text)
        guard t == want || (t.count >= 3 && (t.hasPrefix(head) || (want.hasPrefix(t) && t.count >= min(want.count, 4)))) else { continue }
        let p = CGPoint(x: frame.minX + b.rect.midX, y: frame.minY + b.rect.midY)
        if avoid.contains(where: { $0.contains(p) }) { continue }
        hits[t == want ? 0 : t.hasPrefix(head) ? 1 : 2].append(p)
    }
    let best = hits.first { !$0.isEmpty } ?? []
    debug("ocrFind \(label): \(best)")
    return best.count == 1 ? best[0] : nil
}

/// A tiny grayscale picture of the app's window, to tell whether scrolling moved anything when the
/// accessibility text stays the same (web pages keep the whole page in their tree).
func windowThumb(_ pid: pid_t) -> [UInt8]? {
    guard let (id, frame, _) = try? ocrWindow(pid), let img = try? captureWindow(id, frame) else { return nil }
    let w = 96, h = 64
    var px = [UInt8](repeating: 0, count: w * h)
    // The context writes into the array, so it may only live as long as the array's pointer.
    let ok = px.withUnsafeMutableBytes { buf -> Bool in
        guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    return ok ? px : nil
}

func thumbsDiffer(_ a: [UInt8]?, _ b: [UInt8]?) -> Bool {
    guard let a, let b, a.count == b.count else { return false }
    var moved = 0
    for i in 0..<a.count where abs(Int(a[i]) - Int(b[i])) > 12 { moved += 1 }
    return moved > a.count / 100   // more than 1% of the picture changed
}
