// Working without the user's pointer, keyboard or screen:
//  - input addressed to one window (macOS delivers it there, wherever the real pointer and focus are)
//  - a screen of our own, invisible to the user, for windows to live on
// Both rest on undocumented macOS functions. Each is looked up at run time, and when one is missing
// the command says so before anything is sent.
import AppKit
import ApplicationServices

private func symbol<T>(_ name: String, _ type: T.Type) -> T? {
    _ = skyLight
    guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) ?? skyLight.flatMap({ dlsym($0, name) }) else { return nil }
    return unsafeBitCast(p, to: type)
}
private let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)

private struct PSN { var high: UInt32 = 0, low: UInt32 = 0 }
private let getFront = symbol("GetFrontProcess", (@convention(c) (UnsafeMutableRawPointer) -> Int16).self)
private let pidOfPSN = symbol("GetProcessPID", (@convention(c) (UnsafeRawPointer, UnsafeMutablePointer<pid_t>) -> Int32).self)
private let psnOfPid = symbol("GetProcessForPID", (@convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32).self)
private let makeASN = symbol("_LSASNCreate", (@convention(c) (CFAllocator?, UInt32, UInt32) -> Unmanaged<AnyObject>?).self)
private let asnInfo = symbol("_LSCopyApplicationInformationItem", (@convention(c) (Int32, AnyObject, CFString) -> Unmanaged<AnyObject>?).self)
private let postRecord = symbol("SLPSPostEventRecordTo", (@convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> Int32).self)
private let setWindowLocation = symbol("CGEventSetWindowLocation", (@convention(c) (CGEvent, CGPoint) -> Void).self)

/// The pid behind a process number, from Launch Services. GetProcessPID gives the same answer, but its first
/// call in a process takes ~40 ms (it connects to the window server). nil = not sure: ask GetProcessPID.
private func quickPid(_ psn: PSN) -> pid_t? {
    guard let makeASN, let asnInfo, let asn = makeASN(nil, psn.high, psn.low)?.takeRetainedValue(),
          let p = (asnInfo(-2, asn, "pid" as CFString)?.takeRetainedValue() as? NSNumber)?.int32Value,   // -2: this login session
          p > 0, kill(p, 0) == 0 || errno == EPERM else { return nil }
    return p
}

/// The front app according to the window server.
func serverFrontPid() -> pid_t? {
    guard let getFront, let pidOfPSN else { return nil }
    var psn = PSN(), pid: pid_t = 0
    guard getFront(&psn) == 0 else { return nil }
    if let p = quickPid(psn) { return p }
    guard pidOfPSN(&psn, &pid) == 0, pid > 0 else { return nil }
    return pid
}

/// Let the app treat this window as active, without making it the front app: apps drop clicks in
/// inactive windows, and Chrome jumps to the front on one.
@discardableResult func wakeWindow(_ pid: pid_t, _ wid: UInt32) -> Bool {
    guard wid > 0, let psnOfPid, let postRecord else { return false }
    var psn = PSN()
    guard psnOfPid(pid, &psn) == 0 else { return false }
    func send(_ fill: (inout [UInt8]) -> Void) -> Bool {
        var b = [UInt8](repeating: 0, count: 0xf8)
        b[4] = 0xf8
        withUnsafeBytes(of: wid.littleEndian) { for (i, x) in $0.enumerated() { b[0x3c + i] = x } }
        fill(&b)
        return postRecord(&psn, b) == 0
    }
    gate()
    let ok = send { $0[8] = 0x0d; $0[0x8a] = 1 }   // "you're active"
    usleep(40_000)
    for phase in [UInt8(1), 2] {                   // "this is your key window"
        _ = send { $0[8] = phase; $0[0x3a] = 0x10; for i in 0x20..<0x30 { $0[i] = 0xff } }
    }
    usleep(50_000)
    return ok
}

/// Can we send input to this window without getting in the user's way?
private func readyDirect(_ pid: pid_t, _ wid: UInt32) throws -> CGRect {
    guard postRecord != nil, setWindowLocation != nil, psnOfPid != nil else { throw Fail("this macOS version doesn't allow clicks in the background; add --force-mouse") }
    guard let win = try windowsOf(appElement(pid)).first(where: { windowId($0) == wid }), let f = frameOf(win) else { throw Fail("that window is out of reach", stale: true) }
    if frontPid() == pid {
        let now = windowId(focusedWindow(appElement(pid)))
        if now != wid { throw Fail("the user is working in another window of this app; a click here would take the keyboard from them") }
    } else {
        guard wakeWindow(pid, wid) else { throw Fail("couldn't reach the window in the background; add --force-mouse") }
    }
    return f
}

private func address(_ e: CGEvent, _ pt: CGPoint, _ wid: UInt32, _ frame: CGRect) {
    for f: UInt32 in [51, 91, 92] { if let field = CGEventField(rawValue: f) { e.setIntegerValueField(field, value: Int64(wid)) } }
    e.location = pt
    setWindowLocation?(e, CGPoint(x: pt.x - frame.minX, y: pt.y - frame.minY))
}

/// One click inside one window. The real pointer stays where it is; covered windows are fine.
func directClick(_ pt: CGPoint, pid: pid_t, wid: UInt32) throws {
    let frame = try readyDirect(pid, wid)
    guard frame.contains(pt) else { throw Fail("that spot is outside the window (scrolled out of view?)") }
    guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
          let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left) else { throw Fail("couldn't make a click") }
    for e in [down, up] { e.setIntegerValueField(.mouseEventClickState, value: 1); address(e, pt, wid, frame) }
    gate()
    sent = true
    down.postToPid(pid)
    usleep(40_000)
    up.postToPid(pid)
    usleep(30_000)
}

func directScroll(_ e: CGEvent, _ pt: CGPoint, pid: pid_t, wid: UInt32) throws {
    let frame = try readyDirect(pid, wid)
    address(e, pt, wid, frame)
    gate()
    sent = true
    e.postToPid(pid)
}

// MARK: - a screen of our own

private let screenFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cute-desktop/screen.pid")

/// Its bounds, if it's on.
func ownScreen() -> CGRect? {
    guard let s = try? String(contentsOf: screenFile, encoding: .utf8) else { return nil }
    let v = s.split(separator: " ").compactMap { Int($0) }
    guard v.count == 2, kill(pid_t(v[0]), 0) == 0 else { return nil }
    var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
    CGGetActiveDisplayList(16, &ids, &n)
    let id = CGDirectDisplayID(v[1])
    return ids.prefix(Int(n)).contains(id) ? CGDisplayBounds(id) : nil
}

func ensureOwnScreen() throws -> CGRect {
    if let r = ownScreen() { return r }
    guard NSClassFromString("CGVirtualDisplay") != nil else { throw Fail("this macOS version can't make a screen of our own") }
    try? FileManager.default.removeItem(at: screenFile)
    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    var defaults = sigset_t(); sigemptyset(&defaults); sigaddset(&defaults, SIGTERM); sigaddset(&defaults, SIGINT)
    posix_spawnattr_setsigdefault(&attr, &defaults)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))
    var fa: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&fa)
    for fd: Int32 in [0, 1, 2] { posix_spawn_file_actions_addopen(&fa, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0) }
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup(selfURL.path), strdup("screen-daemon"), nil]
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, selfURL.path, &fa, &attr, argv, environ)
    argv.forEach { free($0) }
    posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&attr)
    guard rc == 0 else { throw Fail("couldn't start our own screen (\(rc))") }
    for _ in 0..<100 { if let r = ownScreen() { usleep(300_000); return r }; usleep(100_000) }
    kill(pid, SIGTERM)
    throw Fail("our own screen didn't come up")
}

func stopOwnScreen() -> String {
    guard ownScreen() != nil, let s = try? String(contentsOf: screenFile, encoding: .utf8), let p = s.split(separator: " ").first.flatMap({ pid_t($0) }) else { return "our own screen was already off" }
    kill(p, SIGTERM)
    try? FileManager.default.removeItem(at: screenFile)
    return "our own screen is off; macOS moves any windows on it back to the user's"
}

/// Put a window on our screen (or back on the main one).
func place(_ win: AXUIElement, on area: CGRect) -> Bool {
    var p = CGPoint(x: area.minX + 20, y: area.minY + 40)
    guard let v = AXValueCreate(.cgPoint, &p), put(win, "AXPosition", v) else { return false }
    for _ in 0..<20 { if let f = frameOf(win), area.contains(CGPoint(x: f.minX + 5, y: f.minY + 5)) { return true }; usleep(25_000) }
    return false
}

/// The process that keeps the screen alive. It ends by itself once nothing has been on it for 10 minutes.
func runScreenDaemon() -> Never {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    func make(_ name: String) -> NSObject { (NSClassFromString(name) as! NSObject.Type).init() }
    func alloc(_ name: String) -> AnyObject { (NSClassFromString(name) as AnyObject).perform(NSSelectorFromString("alloc"))!.takeUnretainedValue() }
    let d = make("CGVirtualDisplayDescriptor")
    d.setValue(DispatchQueue.main, forKey: "queue")
    d.setValue("Cute Desktop", forKey: "name")
    d.setValue(1440, forKey: "maxPixelsWide"); d.setValue(900, forKey: "maxPixelsHigh")
    d.setValue(NSValue(size: NSSize(width: 340, height: 212)), forKey: "sizeInMillimeters")
    d.setValue(0x4344, forKey: "productID"); d.setValue(0x4355, forKey: "vendorID"); d.setValue(1, forKey: "serialNum")
    let raw = alloc("CGVirtualDisplayMode"), modeSel = NSSelectorFromString("initWithWidth:height:refreshRate:")
    typealias ModeInit = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> Unmanaged<AnyObject>
    let mode = unsafeBitCast(raw.method(for: modeSel), to: ModeInit.self)(raw, modeSel, 1440, 900, 60).takeUnretainedValue()
    let settings = make("CGVirtualDisplaySettings")
    settings.setValue(0, forKey: "hiDPI"); settings.setValue([mode], forKey: "modes")
    let display = alloc("CGVirtualDisplay").perform(NSSelectorFromString("initWithDescriptor:"), with: d)!.takeUnretainedValue() as! NSObject
    typealias Apply = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
    let applySel = NSSelectorFromString("applySettings:")
    guard unsafeBitCast(display.method(for: applySel), to: Apply.self)(display, applySel, settings),
          let id = (display.value(forKey: "displayID") as? NSNumber)?.uint32Value, id > 0 else { exit(1) }
    var tries = 0, empty = 0
    Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { t in
        tries += 1
        if tries > 30 { exit(1) }
        guard CGDisplayIsActive(id) != 0 else { return }
        t.invalidate()
        // Touch the user's screen only at its bottom-right corner, so their pointer can't drift across.
        let main = CGDisplayBounds(CGMainDisplayID())
        var cfg: CGDisplayConfigRef?
        if CGBeginDisplayConfiguration(&cfg) == .success {
            CGConfigureDisplayOrigin(cfg, id, Int32(main.maxX), Int32(main.maxY))
            CGCompleteDisplayConfiguration(cfg, .forAppOnly)
        }
        try? "\(getpid()) \(id)".write(to: screenFile, atomically: true, encoding: .utf8)
    }
    Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
        let area = CGDisplayBounds(id)
        let wins = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let used = wins.contains { w in
            (w[kCGWindowLayer as String] as? Int) == 0 && (w[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }?.intersects(area) == true
        }
        empty = used ? 0 : empty + 1
        if empty >= 20 { try? FileManager.default.removeItem(at: screenFile); exit(0) }
    }
    withExtendedLifetime((display, settings, d)) { RunLoop.main.run() }
    exit(0)
}
