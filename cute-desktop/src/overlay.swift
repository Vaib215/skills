// On-screen annotations: arrows, outlines, spotlight and notes drawn over every app.
// `cute-desktop point/highlight/spotlight/note/clear` send commands to a small background
// process (`cute-desktop overlay-daemon`) that owns a transparent click-through window.
import AppKit
import ApplicationServices

let overlayNote = Notification.Name("com.vaib215.cutedesktop.overlay")
let overlayPidURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cute-desktop/overlay.pid")

struct Target: Codable {
    var ref: Ref?
    var pid: Int32
    var window: String
    var frame: [Double]   // x, y, w, h in screen coordinates (top-left origin)
}

struct OverlayCmd: Codable {
    var op: String              // point, highlight, spotlight, note, flash, clear
    var text: String? = nil
    var targets: [Target] = []
    var seconds: Double? = nil
    var kind: String? = nil      // for op "act": click, type, key, scroll
    var worker: String? = nil    // which parallel worker (each gets its own cursor)
}

// MARK: - client side (the CLI)

/// Identifies this build, so a helper left over from an older build gets replaced.
let buildStamp: String = {
    let exe = selfURL.path
    let m = (try? FileManager.default.attributesOfItem(atPath: exe)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    return String(Int(m))
}()

/// Is this process one of our helpers? The pid file outlives them (idle exit, reboot) and macOS hands
/// old pids to other programs, which must never be signalled.
private func isHelper(_ p: pid_t) -> Bool {
    var buf = [CChar](repeating: 0, count: 4096)
    guard p > 1, proc_pidpath(p, &buf, UInt32(buf.count)) > 0 else { return false }
    let name = (String(cString: buf) as NSString).lastPathComponent
    return name == "cute-desktop" || name == selfURL.lastPathComponent
}

func overlayPid() -> pid_t? {
    guard let s = try? String(contentsOf: overlayPidURL, encoding: .utf8) else { return nil }
    let parts = s.split(separator: " ").map(String.init)
    guard let p = parts.first.flatMap({ Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), kill(p, 0) == 0, isHelper(p) else { return nil }
    if parts.count < 2 || parts[1].trimmingCharacters(in: .whitespacesAndNewlines) != buildStamp {
        kill(p, SIGTERM)   // from an older build
        return nil
    }
    return p
}

/// Start the overlay process if it isn't running. It gets its own session so it outlives this command.
func ensureOverlay() throws {
    if overlayPid() != nil { return }
    // One starter at a time (parallel workers), then check again.
    let lockPath = overlayPidURL.deletingLastPathComponent().appendingPathComponent("overlay.lock").path
    try? FileManager.default.createDirectory(at: overlayPidURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let fd = open(lockPath, O_CREAT | O_RDWR, 0o644)
    defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
    if fd >= 0 { flock(fd, LOCK_EX) }
    if overlayPid() != nil { return }
    // Kill any stray helpers (older builds, lost pid files).
    let k = Process()
    k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    // Anchored: an editor or shell that merely mentions these words on its command line isn't ours.
    k.arguments = ["-9", "-f", "^/.*cute-desktop overlay-daemon$"]
    if (try? k.run()) != nil { k.waitUntilExit() }
    try? FileManager.default.removeItem(at: overlayPidURL)
    let exe = selfURL.path
    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    // Reset signals to default: we ignore SIGTERM/SIGINT to clean up on stop, and spawned children
    // would otherwise inherit that and be unkillable.
    var defaults = sigset_t()
    sigemptyset(&defaults)
    sigaddset(&defaults, SIGTERM)
    sigaddset(&defaults, SIGINT)
    posix_spawnattr_setsigdefault(&attr, &defaults)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF
        | POSIX_SPAWN_CLOEXEC_DEFAULT))   // or it keeps focus.lock held if we die while holding it
    var fa: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&fa)
    for fd: Int32 in [0, 1, 2] { posix_spawn_file_actions_addopen(&fa, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0) }
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup(exe), strdup("overlay-daemon"), nil]
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, exe, &fa, &attr, argv, environ)
    argv.forEach { free($0) }
    posix_spawn_file_actions_destroy(&fa)
    posix_spawnattr_destroy(&attr)
    guard rc == 0 else { throw Fail("could not start the overlay (\(rc))") }
    for _ in 0..<100 {   // a busy Mac can take a few seconds
        if overlayPid() == pid { usleep(80_000); return }
        if waitpid(pid, nil, WNOHANG) == pid { break }   // it died
        usleep(50_000)
    }
    throw Fail("overlay did not start")
}

func sendOverlay(_ cmd: OverlayCmd, start: Bool = true) throws {
    if start { try ensureOverlay() } else if overlayPid() == nil { return }
    let json = String(data: try JSONEncoder().encode(cmd), encoding: .utf8) ?? "{}"
    DistributedNotificationCenter.default().postNotificationName(overlayNote, object: nil, userInfo: ["cmd": json],
                                                                 deliverImmediately: true)
    usleep(30_000)
}

func target(_ id: Int) throws -> Target {
    let st = loadState()
    // OCR items have no accessibility element: draw at their saved screen frame.
    if let ref = st.refs[String(id)], ref.root == "ocr" {
        let f = try ocrFrame(ref, st)
        return Target(ref: nil, pid: ref.pid ?? st.pid, window: st.window, frame: f)
    }
    let (el, ref, pid) = try resolve(id)
    guard let f = frameOf(el) else { throw Fail("element \(id) has no position on screen") }
    return Target(ref: ref, pid: pid, window: st.window, frame: [f.minX, f.minY, f.width, f.height])
}

func annotate(_ op: String, ids: [Int], text: String?, seconds: Double?) throws -> String {
    let st = loadState()
    let refs = st.refs
    for id in ids where refs[String(id)] == nil { throw Fail("no element \(id); run look") }   // before switching apps
    // Drawings are for the user to see: bring the app forward unless --bg (menu bar items are always visible).
    let first = ids.first.flatMap { refs[String($0)] }
    if !explicitBackground, let first, first.root != "extras" {
        let pid = first.pid ?? st.pid
        if pid > 0, frontPid() != pid {
            try withFocusLock {   // another worker may be typing into the app that's in front
                bringToFront(pid)
                for _ in 0..<20 where frontPid() != pid { usleep(25_000) }
                usleep(150_000)
            }
        }
    }
    let targets = try ids.map(target)
    try sendOverlay(OverlayCmd(op: op, text: text, targets: targets, seconds: seconds, worker: workerName))
    var names = ids.map { id in "\(id) \(quote(clip(refs[String(id)]?.l ?? "", 40)))" }.joined(separator: ", ")
    if first?.root != "extras", let t = targets.first,
       !pointVisible(CGPoint(x: t.frame[0] + t.frame[2] / 2, y: t.frame[1] + t.frame[3] / 2), pid: t.pid) {
        names += " (its window is covered or hidden, so the user can't see the element)"
    }
    switch op {
    case "point": return "pointing at \(names)"
    case "highlight": return "highlighted \(names)"
    case "spotlight": return "spotlight on \(names)"
    case "note": return "showing note"
    default: return "ok"
    }
}

/// Show what the agent is doing: its cursor glides to the element, then a click ripple / typed text / keys.
/// Off with CUTE_DESKTOP_SHOW=0. CUTE_DESKTOP_SHOW_MS sets how long to wait for the cursor to arrive (default 320).
func showAct(_ kind: String, _ el: AXUIElement?, _ text: String? = nil) {
    let env = ProcessInfo.processInfo.environment
    if env["CUTE_DESKTOP_SHOW"] == "0" { return }
    // Accessibility actions work on covered windows too. Drawing the cursor there would point at
    // whatever is on top, so say where it's happening instead.
    if let el, let f = frameOf(el) {
        var pid: pid_t = 0
        AXUIElementGetPid(el, &pid)
        if pid > 0, !pointVisible(CGPoint(x: f.midX, y: f.midY), pid: pid) {
            let app = NSRunningApplication(processIdentifier: pid).map(appName) ?? "the app"
            let verb = ["click": "Clicking", "type": "Typing", "scroll": "Scrolling", "key": "Pressing keys"][kind] ?? "Working"
            let what = kind == "type" && !(text ?? "").isEmpty ? ": \u{201C}\(clip(text!, 40))\u{201D}" : ""
            _ = try? sendOverlay(OverlayCmd(op: "act", text: "\(verb) in \(app) (in the background)\(what)", targets: [], kind: "bg", worker: workerName))
            usleep(120_000)
            return
        }
    }
    var targets: [Target] = []
    if let el, let f = frameOf(el) { targets = [Target(ref: nil, pid: 0, window: "", frame: [f.minX, f.minY, f.width, f.height])] }
    guard (try? sendOverlay(OverlayCmd(op: "act", text: text, targets: targets, kind: kind, worker: workerName))) != nil else { return }
    // Inside a chain the cursor hops between nearby targets: a short glide is enough.
    let wait = Double(env["CUTE_DESKTOP_SHOW_MS"] ?? "") ?? (chainActive && !chainFirstStep ? 140 : 320)
    usleep(UInt32((targets.isEmpty ? min(wait, 150) : wait) * 1000))
}

/// Is the point on screen showing `pid`'s window, rather than another app's window on top of it?
func pointVisible(_ p: CGPoint, pid: pid_t) -> Bool {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return true }
    for w in list {   // front to back
        guard let bd = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: bd), r.contains(p) else { continue }
        if ((w[kCGWindowAlpha as String] as? Double) ?? 1) < 0.05 { continue }
        let owner = (w[kCGWindowOwnerPID as String] as? Int32) ?? -1
        if owner == pid { return true }
        // Floating panels, overlays and menus of other apps (our own drawings, HUDs) don't hide it.
        if ((w[kCGWindowLayer as String] as? Int) ?? 0) != 0 { continue }
        return false
    }
    // No window there at all: minimized, hidden or on another Space. Menu bar items and Finder's
    // desktop icons are the exceptions, they have no window of their own in this list.
    if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder" { return true }
    var display: CGDirectDisplayID = 0, n: UInt32 = 0
    guard CGGetDisplaysWithPoint(p, 1, &display, &n) == .success, n > 0 else { return false }
    return p.y - CGDisplayBounds(display).minY < 40
}

/// "cmd+shift+t" -> "⌘ ⇧ T"
func prettyKeys(_ combo: String) -> String {
    let names: [String: String] = ["cmd": "⌘", "command": "⌘", "shift": "⇧", "alt": "⌥", "opt": "⌥", "option": "⌥",
                                   "ctrl": "⌃", "control": "⌃", "fn": "fn", "return": "↩", "enter": "↩", "escape": "esc", "esc": "esc",
                                   "tab": "⇥", "delete": "⌫", "backspace": "⌫", "forwarddelete": "⌦", "space": "space",
                                   "up": "↑", "down": "↓", "left": "←", "right": "→", "pageup": "⇞", "pagedown": "⇟",
                                   "home": "↖", "end": "↘"]
    if combo.contains("  ") || combo.contains("×") { return combo }   // already formatted (sequences)
    return combo.lowercased().split(separator: "+").map { names[String($0)] ?? $0.uppercased() }.joined(separator: " ")
}

// MARK: - daemon side

/// The element a drawing points at, held on to so that following it is one question to its app instead of
/// a read of the whole window (which blocks the app's own main thread). Used only on the tracking queue.
final class Follow {
    private var el: AXUIElement? = nil
    private var name = "", at: CGRect? = nil      // as it was when last seen
    private var words: String? = nil              // beside it, for one of several with the same name; nil = can't tell cheaply
    private var askWords = Date.distantPast       // when to read those again
    private var looked = Date.distantPast, changed = Date.distantPast   // when the last proper lookup ended; when it was last lost
    private var took = 0.0, rest = 4.0            // how long that lookup took, and how many times that to wait before the next

    /// Where it is now; nil = unknown, leave the drawing where it is. `sharing` = how many are being followed.
    func frame(_ ref: Ref, _ t: Target, sharing: Int) -> CGRect? {
        if let el {
            let (now, f) = glance(el)
            var same = f != nil && now == name
            // A list may reuse a row for someone else: the same button, but other words beside it.
            if same, words != nil, Date() >= askWords, let w = beside(el), w != words { same = false }
            if same {
                if f != at, ref.k != nil, words == nil { rest = 4 }   // may be a reused row too: check again soon
                at = f
            } else {
                self.el = nil; rest = 4
                // Look right away, unless it keeps changing.
                if Date().timeIntervalSince(changed) >= took * 20 { looked = .distantPast }
                changed = Date()
            }
        }
        let seen = el == nil ? nil : at
        // Held or lost, look it up properly now and then: at most a fifth of the time, a twentieth once it's quiet.
        let start = Date()
        guard start.timeIntervalSince(looked) >= took * rest * Double(sharing) else { return seen }
        var sure = true
        defer { looked = Date(); took = looked.timeIntervalSince(start); rest = sure ? min(20, max(4, rest * 2)) : 0 }
        do {
            let (found, _) = try resolveRef(ref, pid: t.pid, window: t.window)
            let (now, f) = glance(found)
            guard let now, let f else { el = nil; return nil }
            el = found; name = now; at = f
            let w = ref.k != nil && !(ref.c ?? "").isEmpty ? beside(found) : nil
            // Not the words it was seen with: the row may have been reused during the lookup. Look once more before trusting them.
            sure = w == nil || w == ref.c || w == words
            words = w
            return f
        } catch {
            if (error as? Fail)?.stale == true { el = nil; return nil }
            return seen   // the app is busy: that says nothing about the element
        }
    }

    private func ask(_ el: AXUIElement) -> Node? {
        let v = attrs(el, ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue", "AXPlaceholderValue", "AXPosition", "AXSize"])
        guard let role = str(v[0]) else { return nil }
        let n = Node(el, [])
        n.role = role; n.sub = str(v[1]) ?? ""; n.title = str(v[2]) ?? ""; n.desc = str(v[3]) ?? ""
        n.value = str(v[4]); n.placeholder = str(v[5]) ?? ""
        if let p = axPoint(v[6]), let s = axSize(v[7]) { n.frame = CGRect(origin: p, size: s) }
        return n
    }

    /// Its role and name, and its frame. Only an element named by what's inside it (a table row) takes more than one question.
    private func glance(_ el: AXUIElement) -> (String?, CGRect?) {
        guard let n = ask(el), let f = n.frame else { return (nil, nil) }
        let r = shortRole(n)
        var name = baseLabel(n, r)
        if name.isEmpty, INTERACTIVE.contains(r) || ["image", "cell", "group"].contains(r) {
            var inside = Reader(clip: .infinite)
            name = inside.read(el).map(liveLabel) ?? ""
        }
        return ("\(r) \(name)", f)
    }

    /// The words in the smallest box around it that has any (see nearbyText), only to notice that they changed.
    /// nil = none found within a few dozen questions, or the app is slow to answer.
    private func beside(_ el: AXUIElement) -> String? {
        let start = Date()
        defer { askWords = Date().addingTimeInterval(10 * Date().timeIntervalSince(start)) }
        var skip = el, left = 60
        var out: [String] = []
        func walk(_ box: AXUIElement) {
            var kids: CFArray?   // no more than can be read: a list may have thousands
            guard AXUIElementCopyAttributeValues(box, "AXChildren" as CFString, 0, left + 1, &kids) == .success else { return }
            for k in (kids as? [AXUIElement]) ?? [] where !CFEqual(k, skip) {
                left -= 1
                if left < 0 || Date().timeIntervalSince(start) > 0.3 { left = -1; return }
                guard let n = ask(k) else { continue }
                let r = shortRole(n)
                if r == "text" || r == "heading" { out.append(itemLabel(n, r, interactive: false)) }
                else if !VALUE_ROLES.contains(r) { walk(k); if left < 0 { return } }
            }
        }
        for _ in 0..<6 {
            guard let box = axEl(attr(skip, "AXParent")), let role = str(attr(box, "AXRole")), !["AXWindow", "AXWebArea"].contains(role) else { return nil }
            walk(box)
            if left < 0 { return nil }
            out.removeAll { $0.isEmpty }
            if !out.isEmpty { return out.joined(separator: " · ") }
            skip = box
        }
        return nil
    }
}

final class Mark {
    let op: String
    let worker: String
    let kind: String
    let text: String
    var targets: [Target]
    let follows: [Follow]        // one per target
    let born = Date()
    let dies: Date
    init(_ c: OverlayCmd) {
        op = c.op
        text = c.text ?? ""
        targets = c.targets
        follows = c.targets.map { _ in Follow() }
        let life: Double
        switch c.kind ?? c.op {
        case "flash": life = 0.7
        case "click", "scroll": life = 1.1
        case "key": life = 1.6
        case "bg": life = 1.6
        case "type": life = 2.2 + Double((c.text ?? "").count) / 40
        default: life = c.seconds ?? 60
        }
        dies = Date().addingTimeInterval(life)
        kind = c.kind ?? ""
        worker = c.worker ?? ""
    }
    func alpha(_ now: Date) -> CGFloat {
        let fadeIn = min(1, now.timeIntervalSince(born) / 0.18)
        let fadeOut = min(1, max(0, dies.timeIntervalSince(now) / 0.3))
        return CGFloat(min(fadeIn, fadeOut))
    }
    /// Would drawing it again give the same picture? Everything else pulses, moves or types.
    func still(_ now: Date) -> Bool { (op == "tell" || op == "note") && alpha(now) == 1 }
}

let accent = NSColor(calibratedRed: 1.0, green: 0.38, blue: 0.55, alpha: 1)

final class OverlayView: NSView {
    var marks: [Mark] = []
    /// Colour for whatever is being drawn: each worker draws in its own colour.
    var ink = accent
    // One cursor per worker: glides from `from` to `to`, fades after a few idle seconds.
    final class Cursor {
        var from: CGPoint? = nil, to: CGPoint? = nil
        var start = Date.distantPast, last = Date.distantPast
        var dur: Double = 0.3                    // this glide's length: short hops are quick
        var color = accent
    }
    var cursors: [String: Cursor] = [:]
    static let palette: [NSColor] = [accent, NSColor(calibratedRed: 0.3, green: 0.62, blue: 1, alpha: 1),
                                     NSColor(calibratedRed: 0.36, green: 0.85, blue: 0.5, alpha: 1),
                                     NSColor(calibratedRed: 1, green: 0.7, blue: 0.25, alpha: 1),
                                     NSColor(calibratedRed: 0.72, green: 0.5, blue: 1, alpha: 1)]
    func cursor(_ worker: String) -> Cursor {
        if let c = cursors[worker] { return c }
        let c = Cursor()
        // The default worker is pink; named workers get the next colour in order of appearance.
        // Fixed for the voice agent's workers (Cute Touch matches them): voice = pink, voice2 = blue, voice3 = green…
        let named = cursors.keys.filter { !$0.isEmpty }.count
        if worker.isEmpty || worker == "voice" { c.color = accent }
        else if worker.hasPrefix("voice"), let n = Int(worker.dropFirst(5)), n >= 2 { c.color = Self.palette[1 + (n - 2) % (Self.palette.count - 1)] }
        else { c.color = Self.palette[1 + named % (Self.palette.count - 1)] }
        cursors[worker] = c
        return c
    }
    var anyCursorVisible: Bool { cursors.values.contains { Date().timeIntervalSince($0.last) < 4.5 } }
    var mainBottom = CGPoint.zero  // where keys show
    /// Screen point (top-left origin) of this view's top-left corner.
    var origin = CGPoint.zero
    var mainTop = CGPoint.zero  // where notes go
    var screens: [CGRect] = []  // every screen, in this view's coordinates
    override var isFlipped: Bool { true }

    func local(_ f: [Double]) -> CGRect {
        CGRect(x: f[0] - origin.x, y: f[1] - origin.y, width: f[2], height: f[3])
    }

    override func draw(_ dirty: NSRect) {
        let now = Date()
        let pulse = CGFloat((sin(now.timeIntervalSince1970 * 4) + 1) / 2)
        // Spotlights first (they dim the screen), then everything else on top.
        for m in marks where m.op == "spotlight" {
            ink = cursor(m.worker).color
            let a = m.alpha(now)
            let p = NSBezierPath(rect: bounds)
            for t in m.targets { p.append(NSBezierPath(roundedRect: local(t.frame).insetBy(dx: -8, dy: -8), xRadius: 10, yRadius: 10)) }
            p.windingRule = .evenOdd
            NSColor(white: 0, alpha: 0.5 * a).setFill()
            p.fill()
            for t in m.targets { outline(local(t.frame), a, pulse) }
        }
        defer { drawCursors(now) }
        for m in marks where m.op != "spotlight" {
            ink = cursor(m.worker).color
            let a = m.alpha(now)
            switch m.op {
            case "highlight":
                for t in m.targets { outline(local(t.frame), a, pulse) }
            case "flash":
                for t in m.targets { outline(local(t.frame), a, 1) }
            case "point":
                for t in m.targets { point(local(t.frame), m.text, a, pulse) }
            case "act":
                drawAct(m, a, now)
            case "tell":
                // Only on the screen it's on: the shade reaches 47 pt out.
                if let r = m.targets.first.map({ local($0.frame) }), r.insetBy(dx: -60, dy: -50).intersects(dirty) { tell(m.text, r, m.kind, a) }
            case "note":
                let size = bubbleSize(m.text)
                bubble(m.text, CGRect(x: mainTop.x - size.width / 2, y: mainTop.y, width: size.width, height: size.height), a)
            default: break
            }
        }
    }

    func drawAct(_ m: Mark, _ a: CGFloat, _ now: Date) {
        let age = now.timeIntervalSince(m.born)
        let r = m.targets.first.map { local($0.frame) }
        switch m.kind {
        case "click", "scroll":
            guard let r, age > 0.28 else { return }
            // a ripple where the click lands
            let t = CGFloat(min(1, (age - 0.28) / 0.55))
            let c = CGPoint(x: r.midX, y: r.midY)
            let rad = 8 + 26 * t
            let ring = NSBezierPath(ovalIn: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2))
            ink.withAlphaComponent((1 - t) * a).setStroke()
            ring.lineWidth = 3
            ring.stroke()
            if m.kind == "scroll" { bubble(m.text == "up" ? "↑ scroll" : "↓ scroll", CGRect(x: r.midX + 18, y: r.midY + 14, width: 86, height: 30), a) }
        case "type":
            let shown = String(m.text.prefix(max(0, Int((age - 0.25) * 40))))
            let caret = Int(age * 2.5) % 2 == 0 ? "▏" : " "
            let label = shown + (shown.count < m.text.count || age < 1.2 ? caret : "")
            let size = bubbleSize(label)
            let box: CGRect
            if let r { box = CGRect(x: r.minX, y: r.maxY + 10, width: size.width, height: size.height) }
            else { box = CGRect(x: mainBottom.x - size.width / 2, y: mainBottom.y - size.height - 24, width: size.width, height: size.height) }
            if let r { outline(r, a * 0.8, 0.5) }
            bubble(label, box, a)
        case "bg":
            // Something happening in a covered window: a small note above the bottom of the screen.
            let f = NSFont.systemFont(ofSize: 15, weight: .medium)
            let b = (m.text as NSString).size(withAttributes: [.font: f])
            let box = CGRect(x: mainBottom.x - (b.width + 44) / 2, y: mainBottom.y - b.height - 34, width: b.width + 44, height: b.height + 16)
            let p = NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2)
            NSColor(white: 0.07, alpha: 0.88 * a).setFill(); p.fill()
            ink.withAlphaComponent(0.8 * a).setStroke(); p.lineWidth = 1.2; p.stroke()
            let dot = NSBezierPath(ovalIn: CGRect(x: box.minX + 14, y: box.midY - 4, width: 8, height: 8))
            ink.withAlphaComponent(a).setFill(); dot.fill()
            (m.text as NSString).draw(at: CGPoint(x: box.minX + 30, y: box.minY + 8), withAttributes: [.font: f, .foregroundColor: NSColor.white.withAlphaComponent(a)])
        case "key":
            let text = prettyKeys(m.text)
            let f = NSFont.systemFont(ofSize: 26, weight: .semibold)
            let b = (text as NSString).size(withAttributes: [.font: f])
            let box = CGRect(x: mainBottom.x - (b.width + 40) / 2, y: mainBottom.y - b.height - 40, width: b.width + 40, height: b.height + 20)
            let p = NSBezierPath(roundedRect: box, xRadius: 12, yRadius: 12)
            NSColor(white: 0.07, alpha: 0.88 * a).setFill(); p.fill()
            ink.withAlphaComponent(a).setStroke(); p.lineWidth = 1.5; p.stroke()
            (text as NSString).draw(at: CGPoint(x: box.minX + 20, y: box.minY + 10), withAttributes: [.font: f, .foregroundColor: NSColor.white.withAlphaComponent(a)])
        default: break
        }
    }

    func drawCursors(_ now: Date) {
        ink = accent
        let visible = cursors.filter { now.timeIntervalSince($0.value.last) < 4.5 }
        for (name, c) in visible { drawCursor(c, label: visible.count > 1 && !name.isEmpty ? name : "", now) }
    }

    func drawCursor(_ c: Cursor, label: String, _ now: Date) {
        guard let to = c.to else { return }
        let idle = now.timeIntervalSince(c.last)
        let a = CGFloat(max(0, min(1, (4.0 - idle) / 0.5)))
        guard a > 0 else { return }
        let ink = c.color
        let from = c.from ?? to
        var t = CGFloat(min(1, now.timeIntervalSince(c.start) / c.dur))
        t = t * t * (3 - 2 * t)   // ease in-out
        let p = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
        let s: CGFloat = 1.35
        let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, 17), (4.5, 13), (7.5, 20), (10, 19), (7, 12.5), (12.5, 12.5)]
        let path = NSBezierPath()
        for (i, q) in pts.enumerated() {
            let pt = CGPoint(x: p.x + q.0 * s, y: p.y + q.1 * s)
            if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
        }
        path.close()
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.35 * a); sh.shadowBlurRadius = 4; sh.shadowOffset = NSSize(width: 0, height: -1); sh.set()
        ink.withAlphaComponent(a).setFill(); path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(a).setStroke(); path.lineWidth = 1.5; path.stroke()
        if !label.isEmpty {
            let f = NSFont.systemFont(ofSize: 11, weight: .bold)
            let sz = (label as NSString).size(withAttributes: [.font: f])
            let box = CGRect(x: p.x + 14, y: p.y + 22, width: sz.width + 10, height: sz.height + 4)
            ink.withAlphaComponent(a).setFill()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            (label as NSString).draw(at: CGPoint(x: box.minX + 5, y: box.minY + 2), withAttributes: [.font: f, .foregroundColor: NSColor.white.withAlphaComponent(a)])
        }
    }

    func outline(_ r: CGRect, _ a: CGFloat, _ pulse: CGFloat) {
        let path = NSBezierPath(roundedRect: r.insetBy(dx: -5, dy: -5), xRadius: 9, yRadius: 9)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = ink.withAlphaComponent(0.9 * a)
        sh.shadowBlurRadius = 10 + 8 * pulse
        sh.shadowOffset = .zero
        sh.set()
        ink.withAlphaComponent(a).setStroke()
        path.lineWidth = 3
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    let font = NSFont.systemFont(ofSize: 15, weight: .semibold)

    func bubbleSize(_ text: String) -> CGSize {
        let b = (text as NSString).boundingRect(with: NSSize(width: 320, height: 2000), options: [.usesLineFragmentOrigin],
                                                attributes: [.font: font])
        return CGSize(width: ceil(b.width) + 26, height: ceil(b.height) + 18)
    }

    /// An answer written on the screen itself: no card, just text that reads on the calm area under it.
    func tell(_ text: String, _ r: CGRect, _ tone: String, _ a: CGFloat) {
        // White text over a soft, feathered shade: reads on any background, even video that moves
        // after the spot was picked. No edges, so it doesn't look like a card.
        let layers = 24
        let each: CGFloat = (tone == "backed" ? 0.075 : tone == "light" ? 0.034 : 0.026) * a   // backed: over busy content
        // Painting 24 full layers over each other is slow. Paint only the ring each one adds, as dark as the
        // layers up to there make it; adding (plusLighter) keeps the seams between rings invisible.
        func layer(_ i: Int) -> NSBezierPath {
            let grow = CGFloat(layers - i) * 1.6
            let rr = r.insetBy(dx: -8 - grow, dy: -4 - grow * 0.75)
            return NSBezierPath(roundedRect: rr, xRadius: rr.height / 2, yRadius: rr.height / 2)
        }
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            ctx.beginTransparencyLayer(in: r.insetBy(dx: -50, dy: -36), auxiliaryInfo: nil)
            ctx.setBlendMode(.plusLighter)
            for i in 0..<layers {
                let p = layer(i)
                if i + 1 < layers { p.append(layer(i + 1)); p.windingRule = .evenOdd }
                NSColor(white: 0.02, alpha: 1 - pow(1 - each, CGFloat(i + 1))).setFill()
                p.fill()
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.85 * a)
        sh.shadowBlurRadius = 3
        sh.shadowOffset = NSSize(width: 0, height: -0.5)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: tellFont, .paragraphStyle: tellParagraph, .shadow: sh,
            .foregroundColor: NSColor.white.withAlphaComponent(a)]
        // The worker's colour as a small mark at the start, so you know who's talking.
        let dot = NSBezierPath(ovalIn: CGRect(x: r.minX - 14, y: r.minY + 9, width: 7, height: 7))
        ink.withAlphaComponent(a).setFill(); dot.fill()
        (text as NSString).draw(with: r, options: [.usesLineFragmentOrigin], attributes: attrs)
    }

    func bubble(_ text: String, _ box: CGRect, _ a: CGFloat) {
        let p = NSBezierPath(roundedRect: box, xRadius: 11, yRadius: 11)
        NSColor(white: 0.07, alpha: 0.9 * a).setFill()
        p.fill()
        ink.withAlphaComponent(a).setStroke()
        p.lineWidth = 1.5
        p.stroke()
        (text as NSString).draw(with: box.insetBy(dx: 13, dy: 9), options: [.usesLineFragmentOrigin],
                                attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(a)])
    }

    func point(_ r: CGRect, _ text: String, _ a: CGFloat, _ pulse: CGFloat) {
        outline(r, a, pulse)
        guard !text.isEmpty else { return }
        let size = bubbleSize(text)
        let gap: CGFloat = 70
        // Stay on the element's own screen.
        let bounds = screens.first { $0.contains(CGPoint(x: r.midX, y: r.midY)) } ?? self.bounds
        var box: CGRect
        var from: CGPoint, to: CGPoint
        if r.midX > bounds.midX, r.minX - gap - size.width > bounds.minX + 8 {        // bubble on the left
            box = CGRect(x: r.minX - gap - size.width, y: r.midY - size.height / 2, width: size.width, height: size.height)
            from = CGPoint(x: box.maxX, y: box.midY); to = CGPoint(x: r.minX - 8, y: r.midY)
        } else if r.maxX + gap + size.width < bounds.maxX - 8 {          // on the right
            box = CGRect(x: r.maxX + gap, y: r.midY - size.height / 2, width: size.width, height: size.height)
            from = CGPoint(x: box.minX, y: box.midY); to = CGPoint(x: r.maxX + 8, y: r.midY)
        } else {                                                         // below
            box = CGRect(x: max(bounds.minX + 8, min(r.midX - size.width / 2, bounds.maxX - size.width - 8)), y: r.maxY + gap * 0.7, width: size.width, height: size.height)
            from = CGPoint(x: box.midX, y: box.minY); to = CGPoint(x: r.midX, y: r.maxY + 8)
        }
        box.origin.y = min(max(box.origin.y, bounds.minY + 30), bounds.maxY - box.height - 8)
        if box.minY > to.y || box.maxY < to.y { from.y = box.midY }
        arrow(from, to, a)
        bubble(text, box, a)
    }

    func arrow(_ a0: CGPoint, _ b: CGPoint, _ a: CGFloat) {
        ink.withAlphaComponent(a).set()
        let line = NSBezierPath()
        line.move(to: a0); line.line(to: b)
        line.lineWidth = 3; line.lineCapStyle = .round
        line.stroke()
        let ang = atan2(b.y - a0.y, b.x - a0.x), L: CGFloat = 13
        let head = NSBezierPath()
        head.move(to: b)
        head.line(to: CGPoint(x: b.x - L * cos(ang - .pi / 7), y: b.y - L * sin(ang - .pi / 7)))
        head.line(to: CGPoint(x: b.x - L * cos(ang + .pi / 7), y: b.y - L * sin(ang + .pi / 7)))
        head.close()
        head.fill()
    }
}

/// One screen's part of the drawing.
final class ScreenView: NSView {
    let all: OverlayView
    let part: CGRect   // this screen, in `all`'s coordinates
    init(_ all: OverlayView, _ part: CGRect) { self.all = all; self.part = part; super.init(frame: CGRect(origin: .zero, size: part.size)) }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) {
        let t = NSAffineTransform()
        t.translateX(by: -part.minX, yBy: -part.minY)
        t.concat()
        all.draw(part)
    }
}

final class OverlayDaemon: NSObject {
    var windows: [NSWindow] = []
    let view = OverlayView()   // draws everything, in one space covering all screens; shown through a window per screen
    var lastActivity = Date()
    var settled = false   // the last frame asked for is still right: nothing on it moves

    func start() {
        layout()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.layout()
        }
        DistributedNotificationCenter.default().addObserver(forName: overlayNote, object: nil, queue: .main) { [weak self] n in
            guard let s = n.userInfo?["cmd"] as? String, let d = s.data(using: .utf8),
                  let c = try? JSONDecoder().decode(OverlayCmd.self, from: d) else { return }
            self?.handle(c)
        }
        // Redraw for fades/pulse; follow elements that move; quit when idle for a while.
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.track() }
        try? FileManager.default.createDirectory(at: overlayPidURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? "\(getpid()) \(buildStamp)".write(to: overlayPidURL, atomically: true, encoding: .utf8)
    }

    /// One window per screen: with "Displays have separate Spaces" (the default) a window spanning
    /// screens shows on only one of them. Cocoa uses bottom-left coordinates, AX top-left.
    func layout() {
        let screens = NSScreen.screens
        guard let main = screens.first else { return }
        let union = screens.reduce(CGRect.null) { $0.union($1.frame) }
        view.frame = CGRect(origin: .zero, size: union.size)
        view.origin = CGPoint(x: union.minX, y: main.frame.maxY - union.maxY)
        let menuBar = main.frame.maxY - main.visibleFrame.maxY
        view.mainBottom = CGPoint(x: main.frame.midX - union.minX, y: (main.frame.maxY - union.maxY) * -1 + (main.frame.maxY - main.visibleFrame.minY))
        view.mainTop = CGPoint(x: main.frame.midX - union.minX, y: (main.frame.maxY - union.maxY) * -1 + menuBar + 14)
        view.screens = screens.map { CGRect(x: $0.frame.minX - union.minX, y: union.maxY - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
        windows.forEach { $0.orderOut(nil) }
        windows = zip(screens, view.screens).map { screen, part in
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.assistiveTechHighWindow)))
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.contentView = ScreenView(view, part)
            w.setFrame(screen.frame, display: false)
            return w
        }
        if !view.marks.isEmpty { show() }
    }

    func show() { windows.forEach { $0.orderFrontRegardless() }; redraw() }
    func redraw() { windows.forEach { $0.contentView?.needsDisplay = true } }

    func handle(_ c: OverlayCmd) {
        lastActivity = Date()
        settled = false
        switch c.op {
        case "clear":
            // From a worker's `guide`: only its own drawings. The `clear` command names no worker: everything.
            view.marks.removeAll { c.worker == nil || $0.worker == c.worker }
        case "spotlight", "note":
            view.marks.removeAll { $0.op == c.op }
            view.marks.append(Mark(c))
        case "tell":   // one on-screen answer per worker; an empty one just removes it
            view.marks.removeAll { $0.op == "tell" && $0.worker == (c.worker ?? "") }
            if !(c.text ?? "").isEmpty {
                let m = Mark(c)
                // The spot was picked without seeing other workers' answers: move below any in the way.
                let others = view.marks.filter { $0.op == "tell" }.compactMap { $0.targets.first.map { view.local($0.frame) } }
                if let f = m.targets.first?.frame, f.count == 4 {
                    var r = view.local(f)
                    let screen = view.screens.first { $0.intersects(r) } ?? view.bounds
                    for _ in 0...others.count {
                        guard let o = others.first(where: { $0.insetBy(dx: -20, dy: -20).intersects(r) }) else { break }
                        r.origin.y = o.maxY + 21
                    }
                    if r.maxY < screen.maxY { m.targets[0].frame[1] = Double(r.minY + view.origin.y) }
                }
                view.marks.append(m)
            }
        case "act":
            view.marks.append(Mark(c))
            let cur = view.cursor(c.worker ?? "")
            if let f = c.targets.first?.frame {
                let r = view.local(f)
                let to = CGPoint(x: r.midX, y: r.midY)
                cur.from = cur.to.map { now in
                    // start from wherever this cursor is drawn right now
                    let t = min(1, Date().timeIntervalSince(cur.start) / cur.dur)
                    let from = cur.from ?? now
                    return CGPoint(x: from.x + (now.x - from.x) * t, y: from.y + (now.y - from.y) * t)
                } ?? CGPoint(x: to.x - 120, y: to.y + 90)
                cur.to = to
                cur.dur = min(0.3, 0.12 + Double(hypot(to.x - (cur.from?.x ?? to.x), to.y - (cur.from?.y ?? to.y))) / 2500)
                cur.start = Date()
            }
            cur.last = Date()
        default:
            view.marks.append(Mark(c))
        }
        if view.marks.isEmpty { redraw() } else { show() }
    }

    func tick() {
        let now = Date()
        let before = view.marks.count
        view.marks.removeAll { $0.dies < now }
        let cursorVisible = view.anyCursorVisible
        // An answer sits still between its fades: one frame after the last change is enough.
        let still = !cursorVisible && view.marks.allSatisfy { $0.still(now) }
        if !still || !settled || view.marks.count != before { redraw() }
        settled = still
        if view.marks.isEmpty && !cursorVisible {
            for w in windows where w.isVisible { w.orderOut(nil) }
            if now.timeIntervalSince(lastActivity) > 600 { exit(0) }
        } else {
            lastActivity = now
        }
    }

    /// Asking an app where its element is can take long (big window, busy app): never on the drawing thread.
    let trackQueue = DispatchQueue(label: "track", qos: .userInitiated, autoreleaseFrequency: .workItem)
    var tracking = false

    func track() {
        if tracking { return }   // the last round is still waiting for an app
        let todo = view.marks.filter { $0.op != "flash" }.flatMap { m in
            m.targets.indices.compactMap { i in m.targets[i].ref.map { (m, i, $0, m.targets[i]) } }
        }
        if todo.isEmpty { return }
        tracking = true
        follow(todo[...], of: todo.count)
    }

    /// One after the other, each back through the main thread: one cleared meanwhile isn't looked up.
    /// In this process only the queue may ask apps things: the caches behind appElement aren't locked.
    private func follow(_ todo: ArraySlice<(Mark, Int, Ref, Target)>, of n: Int) {
        guard let (m, i, ref, t) = todo.first else { tracking = false; return }
        guard view.marks.contains(where: { $0 === m }) else { return follow(todo.dropFirst(), of: n) }
        trackQueue.async {
            let f = m.follows[i].frame(ref, t, sharing: n)
            DispatchQueue.main.async {
                if let f { m.targets[i].frame = [f.minX, f.minY, f.width, f.height] }
                self.follow(todo.dropFirst(), of: n)
            }
        }
    }
}

func runOverlayDaemon() -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let d = OverlayDaemon()
    d.start()
    app.run()
    exit(0)
}

// MARK: - "show me how": point, then wait for the user to act

let TERMINALS: Set<String> = ["Terminal", "iTerm2", "Ghostty", "Warp", "Zed", "Code", "Cursor"]

var guideActive = false

func guide(_ id: Int, _ text: String, timeout: Double) throws -> String {
    let st0 = loadState()
    guard let ref = st0.refs[String(id)] else { throw Fail("no element \(id); run look") }
    let pid = ref.pid ?? st0.pid
    let home = frontPid()   // often the app running us: going back to it isn't the step
    _ = try annotate("point", ids: [id], text: text, seconds: timeout + 1)
    guideActive = true
    defer {   // also when something below fails: never leave the arrow up
        try? sendOverlay(OverlayCmd(op: "clear", worker: workerName), start: false)
        guideActive = false
    }
    let front0 = frontPid()
    // Compare with the screen as it is now. The saved one may be older, or a different kind of read
    // (ocr, menu bar, --all), and would look like the user had already acted.
    let isOcr = ref.root == "ocr"
    var watch = [pid]
    if ref.root == "extras" {   // the panel a menu bar item opens may belong to one of these (see popupOwner)
        watch += NSWorkspace.shared.runningApplications
            .filter { ["com.apple.controlcenter", "com.apple.notificationcenterui"].contains($0.bundleIdentifier?.lowercased() ?? "") }
            .map { $0.processIdentifier }.filter { $0 != pid }
    }
    var base: [pid_t: String] = [:]
    let shot = isOcr ? windowThumb(pid) : nil
    if !isOcr { for p in watch { base[p] = try? look(pid: p) } }
    let msg = "the user acted (pointer was on \(id) \(quote(clip(ref.l, 40))))"
    let start = Date()
    while Date().timeIntervalSince(start) < timeout {
        usleep(400_000)
        if kill(pid, 0) != 0, errno == ESRCH { return msg + "\nthe app has quit" }
        var hit: pid_t? = nil
        // The user may have switched to another app; follow it (but not to the terminal running us).
        if let f = frontPid(), f != pid, f != front0, f != home, let app = NSRunningApplication(processIdentifier: f),
           app.activationPolicy == .regular, !TERMINALS.contains(appName(app)) {
            hit = f
        } else if isOcr {
            if thumbsDiffer(shot, windowThumb(pid)) { hit = pid }
        } else {
            for p in watch {
                guard let cur = try? look(pid: p) else { continue }   // window closing or app busy: look again
                if let b = base[p], b != cur { hit = p; break }
                base[p] = cur
            }
        }
        guard let hit else { continue }
        // look saved the changed screen; forget it, or the settle below reports that nothing changed.
        // Inside a chain the later steps use the numbers it was planned from.
        var st = quietSettle ? st0 : loadState()
        st.screen = ""
        saveState(st)
        guard isOcr, hit == pid else { return try settleThenLook(hit, msg) }
        let screen = try ocrLook(pid: pid)
        if quietSettle { st.screen = screen; saveState(st) }
        return msg + "\n" + screen
    }
    saveState(st0)   // put the old ids back so the model can keep using them
    throw Fail("timed out: the user didn't act within \(Int(timeout)) s (pointer removed)")
}

/// This binary's real path. Not Bundle.main: inside an app bundle (Cute Touch ships a copy) that is
/// the app, and spawning it would start the app instead of our helper.
let selfURL: URL = {
    var size: UInt32 = 4096
    var buf = [CChar](repeating: 0, count: Int(size))
    if _NSGetExecutablePath(&buf, &size) == 0 { return URL(fileURLWithPath: String(cString: buf)).resolvingSymlinksInPath() }
    return URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
}()
