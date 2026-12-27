// Acting: find the live element behind a number, do one thing to it exactly once, and say honestly
// whether it worked. Nothing in this file ever repeats an input: when it can't tell whether something
// landed it reports "unsure" and leaves the choice to the caller.
import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - options (set from the command line)

/// The default: never bring an app forward. --front turns it off.
var strictBackground = true
/// The user wrote --bg themselves: not even "show me" drawings may bring an app forward.
var explicitBackground = false
/// The real mouse moves only when asked: --force-mouse, --by-text (or CUTE_DESKTOP_FRONT=1).
var mouseAllowed = false
var forceMouse = false
var byText = false
/// --direct: click the spot inside the window instead of asking for a press. No pointer involved.
var directArg = false
/// The number was written as @7, so it can't be a name.
var explicitId = false

let TEXT_ROLES: Set<String> = ["field", "textarea", "search", "password", "combobox", "date"]

/// Behind the lock screen, apps can't be read properly and stray keys would land in its password field.
func screenLocked() -> Bool {
    let d = CGSessionCopyCurrentDictionary() as? [String: Any]
    return (d?["CGSSessionScreenIsLocked"] as? Bool) == true || (d?["kCGSSessionOnConsoleKey"] as? Bool) == false
}

// MARK: - one reading of a window

struct Snap {
    var text = ""
    var hash = 0                // everything in the window, including what the text leaves out
    var items: [Item] = []
    var ids: [(id: Int, item: Item)] = []
    var next = 1
    var pid: pid_t = 0
    var app = ""
    var title = ""              // raw, used to find the window again
    var wid: UInt32 = 0
    var focusWid: UInt32 = 0
    var focused: AXUIElement? = nil
    var hasWindow = true
}

func isElectron(_ pid: pid_t) -> Bool {
    guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return false }
    return FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
}

/// Read a window without touching the saved state. `patient` gives web apps time to build their tree.
func snapshot(_ pid: pid_t, window: AXUIElement? = nil, patient: Bool = false) throws -> Snap {
    let t0 = DispatchTime.now().uptimeNanoseconds
    func lap(_ what: String) { debug("  \(what): \((DispatchTime.now().uptimeNanoseconds - t0) / 100_000) x0.1ms") }
    let app = appElement(pid)
    var s = Snap()
    s.pid = pid
    s.app = NSRunningApplication(processIdentifier: pid).map(appName) ?? "?"
    if window == nil {
        let wins = try windowsOf(app)   // throws when the app is busy
        // A window asked for by id is that one or nothing, never the app's front window instead.
        if let p = pinnedWid, pidOfWindow(p) == pid, !wins.contains(where: { windowId($0) == p }) {
            throw Fail("window \(p) is out of reach: it's on another Space or minimized, and the app has another window in front; try --front, or run: cute-desktop windows")
        }
    }
    s.focusWid = windowId(focusedWindow(app))
    s.focused = axEl(attr(app, "AXFocusedUIElement"))
    lap("window")
    guard let win = window ?? windowOf(app) else {
        s.hasWindow = false
        s.text = "app \(quote(s.app)) has no open window"
        return s
    }
    var reader = Reader()
    guard var tree = reader.read(win), !tree.role.isEmpty, !reader.busy else { throw Fail("could not read the window (the app may be busy)") }
    // Electron and Firefox build their tree only once asked: the first read is nearly empty.
    if patient, isElectron(pid) || isGecko(pid) {
        for _ in 0..<3 where reader.count < 12 {
            usleep(350_000)
            var r = Reader()
            if let t = r.read(win), !r.busy { tree = t; reader = r }
        }
    }
    lap("read \(reader.count)")
    // Browsers show the toolbar at once, and the page a moment later.
    if patient, isChromium(pid) {
        func hasPage(_ n: Node) -> Bool { n.role == "AXWebArea" && !n.kids.isEmpty || n.kids.contains(where: hasPage) }
        // Asked once, Chrome turns its pages on about two seconds later; asked again, it starts over.
        if !hasPage(tree) { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        for _ in 0..<18 where !hasPage(tree) {
            usleep(250_000)
            var r = Reader()
            if let t = r.read(win), !r.busy { tree = t; reader = r }
        }
    }
    try checkStillThere(win, pid)
    s.wid = windowId(win)
    s.title = tree.title
    s.hash = reader.hasher.finalize()
    s.items = build(tree)
    lap("build")
    collapse(s.items, budget: budget)
    var out = ["app \(quote(s.app))"]
    func emit(_ it: Item, _ d: Int) {
        if it.needsId { it.id = s.next; s.next += 1; s.ids.append((it.id, it)) }
        out.append(line(it, depth: d))
        if it.collapsed == 0 { for k in it.kids { emit(k, d + 1) } }
    }
    for it in s.items { emit(it, 0) }
    // Apps drawn with the GPU (Zed, games) expose almost nothing: point the agent at OCR.
    if out.count <= 4 { out.append("(this window shows little to accessibility; try: cute-desktop ocr)") }
    if reader.count > reader.limit { out.append("(very big window: only its first \(reader.limit) elements were read)") }
    s.text = out.joined(separator: "\n")
    lap("text")
    return s
}

/// What's needed to find each item again. Names that aren't unique also remember the words beside them.
/// `all` = everything in the window, to count them.
func makeRefs(_ list: [(id: Int, item: Item)], wid: UInt32, all: [Item]) -> [String: Ref] {
    var count: [String: Int] = [:]
    func walk(_ it: Item) { count[it.node.role + "\n" + it.label, default: 0] += 1; it.kids.forEach(walk) }
    all.forEach(walk)
    var refs: [String: Ref] = [:]
    for (id, it) in list {
        var ref = Ref(p: it.node.path, r: it.node.role, l: it.label)
        ref.w = wid
        let k = count[it.node.role + "\n" + it.label] ?? 1
        let near = isText(it) ? "" : nearbyText(it.node)
        if k > 1 || it.label.isEmpty || !near.isEmpty { ref.k = k; ref.c = near }
        refs[String(id)] = ref
    }
    return refs
}

/// The reading the last printed numbers came from (for --json and `see`).
var lastSnap: Snap? = nil
var budget = 150
var lastFrames: [Int: CGRect] = [:]

/// Make a reading the current one: its numbers are what the next command refers to.
@discardableResult func commit(_ s: Snap) -> String {
    var st = loadState()
    st.pid = s.pid; st.app = s.app; st.window = s.title; st.wid = s.wid
    st.pinned = pinnedWid != nil && pinnedWid == s.wid
    st.refs = makeRefs(s.ids, wid: s.wid, all: s.items)
    st.next = s.next
    st.screen = s.text
    saveState(st)
    lastSnap = s
    lastFrames = [:]
    for (id, it) in s.ids { if let f = it.node.frame { lastFrames[id] = f } }
    return s.text
}

func look(pid: pid_t, rootId: Int? = nil) throws -> String {
    guard let rootId else { return commit(try snapshot(pid, patient: true)) }
    // Expand one element: its lines get new numbers, the others keep theirs.
    let (el, ref, owner) = try resolve(rootId)
    var st = loadState()
    guard ref.root == nil else { throw Fail("\(rootId) can't be expanded") }
    var reader = Reader(clip: windowOf(appElement(owner), title: st.window).flatMap(frameOf))
    guard let node = reader.read(el, ref.p) else { throw Fail("element \(rootId) is gone", stale: true) }
    if reader.busy { throw Fail("could not read all of it (the app may be busy)") }
    try checkStillThere(el, owner)
    keepRowFields = true
    let items = build(node)
    keepRowFields = false
    collapse(items, budget: budget)
    var s = Snap()
    s.pid = owner; s.app = st.app; s.wid = ref.w ?? 0; s.title = st.window; s.items = items; s.next = st.next
    var out: [String] = []
    func emit(_ it: Item, _ d: Int) {
        if it.needsId { it.id = s.next; s.next += 1; s.ids.append((it.id, it)) }
        out.append(line(it, depth: d))
        if it.collapsed == 0 { for k in it.kids { emit(k, d + 1) } }
    }
    for it in items { emit(it, 0) }
    let whole = try snapshot(owner, window: try workingWindow(owner))   // names must be counted over the whole window
    st.refs.merge(makeRefs(s.ids, wid: s.wid, all: whole.items)) { $1 }
    st.next = s.next
    saveState(st)
    s.text = out.joined(separator: "\n")
    lastSnap = s
    return s.text
}

// MARK: - finding things by name

/// Items matching `text`, best kind of match only: the exact name or value, else a word starting with it.
func matches(_ s: Snap, _ text: String, clickable: Bool = false, enabled: Bool = false, exactOnly: Bool = false) -> [Item] {
    func norm(_ t: String) -> String {
        var t = t.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for end in ["…", "..."] where t.hasSuffix(end) && t.count > end.count { t = String(t.dropLast(end.count)) }
        return t
    }
    let want = norm(text)
    guard !want.isEmpty else { return [] }
    var exact: [Item] = [], part: [Item] = []
    func startsWord(_ hay: String) -> Bool {
        var from = hay.startIndex
        while let r = hay.range(of: want, range: from..<hay.endIndex) {
            if r.lowerBound == hay.startIndex { return true }
            let before = hay[hay.index(before: r.lowerBound)]
            if !(before.isLetter || before.isNumber) || !(want.first!.isLetter || want.first!.isNumber) { return true }
            from = hay.index(after: r.lowerBound)
        }
        return false
    }
    func walk(_ it: Item) {
        let ok = (!clickable || it.interactive) && (!enabled || it.node.enabled) && !["AXWindow", "AXWebArea"].contains(it.node.role)
        if ok {
            let value = VALUE_ROLES.contains(it.role) ? tidyLabel(it.node.value ?? "") : ""
            let names = [it.label, value].map(norm)
            if names.contains(want) { exact.append(it) } else if (names + [it.hint.lowercased()]).contains(where: startsWord) { part.append(it) }
        }
        it.kids.forEach(walk)
    }
    s.items.forEach(walk)
    return exact.isEmpty && !exactOnly ? part : exact
}

/// The window we were working in, else the app's front one.
func workingWindow(_ pid: pid_t) throws -> AXUIElement? {
    let app = appElement(pid), st = loadState()
    let wins = try windowsOf(app)
    if let pinnedWid { return wins.first { windowId($0) == pinnedWid } }
    if st.pid == pid, let wid = st.wid, wid > 0, let w = wins.first(where: { windowId($0) == wid }) { return w }
    return windowOf(app)
}

/// Give found items numbers that work next to the ones already on screen.
func numbered(_ s: Snap, _ items: [Item]) -> [String] {
    var st = loadState()
    if st.pid != s.pid || st.wid != s.wid { st.refs = [:]; st.next = 1; st.screen = "" }
    st.pid = s.pid; st.app = s.app; st.window = s.title; st.wid = s.wid
    let fresh = makeRefs(items.enumerated().map { ($0.offset, $0.element) }, wid: s.wid, all: s.items)
    var out: [String] = [], snap = s
    snap.ids = []
    for (i, it) in items.enumerated() {
        guard let ref = fresh[String(i)] else { continue }
        if let old = st.refs.first(where: { $0.value.p == ref.p && $0.value.r == ref.r && $0.value.l == ref.l && $0.value.root == nil }) {
            it.id = Int(old.key) ?? 0
        } else {
            it.id = st.next; st.next += 1
            st.refs[String(it.id)] = ref
        }
        snap.ids.append((it.id, it))
        let c = it.collapsed; it.collapsed = 0
        out.append(line(it, depth: 0))
        it.collapsed = c
    }
    saveState(st)
    lastSnap = snap
    return out
}

func find(_ text: String, pid: pid_t) throws -> String {
    let s = try snapshot(pid, window: try workingWindow(pid), patient: true)
    let hits = matches(s, text)
    guard !hits.isEmpty else { throw Fail("nothing here matches \(quote(text))") }
    return numbered(s, Array(hits.prefix(20))).joined(separator: "\n") + (hits.count > 20 ? "\n(\(hits.count - 20) more; use a longer text)" : "")
}

/// Wait until `text` shows up (or, with `gone`, goes away), then print the screen.
func waitFor(_ text: String, _ secs: Double, gone: Bool, pid: pid_t) throws -> String {
    let start = Date()
    var disabledOnly = false
    var last: Snap? = nil
    while true {
        if kill(pid, 0) != 0 { throw Fail("the app quit while waiting") }
        if let s = try? snapshot(pid, window: try workingWindow(pid), patient: last == nil) {
            last = s
            // A greyed-out button isn't there yet.
            let hits = matches(s, text, enabled: !gone)
            disabledOnly = hits.isEmpty && !matches(s, text).isEmpty
            if hits.isEmpty == gone {
                let t = String(format: "%.1f", Date().timeIntervalSince(start))
                if quietSettle { return "done: \(quote(text)) \(gone ? "gone" : "there") after \(t) s" }
                return "done: \(quote(text)) \(gone ? "gone" : "there") after \(t) s\n" + commit(s)
            }
        }
        let spent = Date().timeIntervalSince(start)
        if spent >= secs { break }
        usleep(UInt32(min(spent < 5 ? 0.15 : 0.5, max(0.01, secs - spent)) * 1_000_000))
    }
    let why = gone ? "still there" : disabledOnly ? "there but still disabled" : "not there"
    let screen = last.map { quietSettle ? "" : "\n" + commit($0) } ?? ""
    throw Fail("\(quote(text)) \(why) after \(Int(secs)) s" + screen)
}

func listWindows(_ pids: [pid_t]) -> String {
    var out: [String] = []
    let front = frontPid()
    for pid in pids {
        let app = appElement(pid)
        guard let wins = try? windowsOf(app) else { out.append("(\(NSRunningApplication(processIdentifier: pid).map(appName) ?? "?") isn't responding)"); continue }
        let main = windowId(focusedWindow(app))
        for w in wins {
            let id = windowId(w)
            guard id > 0 else { continue }
            var marks: [String] = []
            if id == main { marks.append(pid == front ? "front" : "app's front") }
            if (attr(w, "AXMinimized") as? Bool) == true { marks.append("minimized") }
            out.append("\(id) \(quote(NSRunningApplication(processIdentifier: pid).map(appName) ?? "?")) \(quote(clip(tidyLabel(str(attr(w, "AXTitle")) ?? ""), 80)))"
                       + (marks.isEmpty ? "" : " [" + marks.joined(separator: ",") + "]"))
        }
    }
    return out.isEmpty ? "no windows" : out.joined(separator: "\n")
}

func pidOfWindow(_ wid: UInt32) -> pid_t? {
    let list = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(wid)) as? [[String: Any]]) ?? []
    return list.first?[kCGWindowOwnerPID as String] as? Int32
}

// MARK: - menu bar items

/// Status items of one app's extras bar, flattening wrapper groups (MenuBarAgent wraps each in a group).
func extras(_ app: AXUIElement) -> [(path: [Int], el: AXUIElement)] {
    guard let bar = axEl(attr(app, "AXExtrasMenuBar")) else { return [] }
    var out: [(path: [Int], el: AXUIElement)] = []
    for (i, c) in ((attr(bar, "AXChildren") as? [AXUIElement]) ?? []).enumerated() {
        if str(attr(c, "AXRole")) == "AXGroup" {
            for (j, k) in ((attr(c, "AXChildren") as? [AXUIElement]) ?? []).enumerated() { out.append(([i, j], k)) }
        } else {
            out.append(([i], c))
        }
    }
    return out
}

func extraLabel(_ it: AXUIElement, owner: String) -> String {
    let v = attrs(it, ["AXTitle", "AXDescription", "AXHelp", "AXIdentifier"])
    return [v[0], v[1], v[2]].compactMap { str($0) }.map(tidyLabel).first { !$0.isEmpty } ?? str(v[3]) ?? owner
}

/// The right side of the menu bar (Control Center, Wi-Fi, battery, app status items).
func lookMenubar() -> String {
    var st = loadState()
    st.refs = [:]; st.next = 1; st.wid = 0
    var out = ["menu bar"]
    // System items first (MenuBarAgent on macOS 27, ControlCenter/SystemUIServer before), then menu bar apps.
    let system = ["com.apple.menubaragent", "com.apple.controlcenter", "com.apple.systemuiserver"]
    let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited || system.contains($0.bundleIdentifier?.lowercased() ?? "") }
        .sorted { a, b in
            let sa = system.contains(a.bundleIdentifier?.lowercased() ?? ""), sb = system.contains(b.bundleIdentifier?.lowercased() ?? "")
            return sa && !sb
        }
    for a in apps {
        let el = AXUIElementCreateApplication(a.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.2)
        let owner = appName(a)
        for (path, it) in extras(el) {
            let label = extraLabel(it, owner: owner)
            let value = tidyLabel(str(attr(it, "AXValue")) ?? "")   // battery 42%, volume 100%, the clock's time
            // Never offer the user's own screen recording controls (an agent once stopped a demo take).
            if a.bundleIdentifier?.lowercased() == "com.apple.screencaptureui" || label.lowercased().contains("stop recording") { continue }
            let id = st.next; st.next += 1
            st.refs[String(id)] = Ref(p: path, r: str(attr(it, "AXRole")) ?? "", l: label, pid: a.processIdentifier, root: "extras")
            let showOwner = !system.contains(a.bundleIdentifier?.lowercased() ?? "") && !label.lowercased().contains(owner.lowercased())
            out.append("  \(id) extra \(quote(clip(label, 60)))" + (value.isEmpty || label.contains(value) ? "" : " = \(clip(value, 40))")
                       + (showOwner ? " (\(owner))" : ""))
        }
    }
    st.screen = out.joined(separator: "\n")
    saveState(st)
    return st.screen
}

// MARK: - number -> live element

/// Find the live element for an id from the last look.
func resolve(_ id: Int) throws -> (AXUIElement, Ref, pid_t) {
    let st = loadState()
    guard let ref = st.refs[String(id)] else { throw Fail("no element \(id)", stale: true) }
    let (el, pid) = try resolveRef(ref, pid: st.pid, window: st.window, id: id)
    return (el, ref, pid)
}

/// Find the live element for a saved ref (also used by the overlay to follow moving elements).
/// Either it's certainly the same one, or this throws: never "whatever is there now".
func resolveRef(_ ref: Ref, pid statePid: pid_t, window: String, id: Int = 0) throws -> (AXUIElement, pid_t) {
    if ref.root == "extras", let owner = ref.pid {
        guard let hit = extras(appElement(owner)).first(where: { $0.path == ref.p }) else {
            throw Fail("menu bar item \(id) is gone; run look menubar")
        }
        let now = extraLabel(hit.el, owner: NSRunningApplication(processIdentifier: owner).map(appName) ?? "")
        guard now == ref.l else { throw Fail("menu bar item \(id) was \(quote(ref.l)), now \(quote(now)); run look menubar") }
        return (hit.el, owner)
    }
    if ref.root != nil { throw Fail("\(id) is text from a screenshot, not an element") }
    let app = appElement(statePid)
    let wins = try windowsOf(app)
    let found = (ref.w ?? 0) > 0 ? wins.first { windowId($0) == ref.w } : windowOf(app, title: window)
    guard let win = found else { throw Fail("the window \(quote(clip(window, 40))) " + (pidOfWindow(ref.w ?? 0) == nil ? "is closed" : "is out of reach (another Space, or another window is in front of it in the app)"), stale: true) }
    let area = frameOf(win)
    // Quick way: walk straight to its old place and check the name.
    if ref.k == nil {
        var el = win
        var role = str(attr(win, "AXRole")) ?? ""
        var ok = true
        for i in ref.p {
            let ch = children(el, role: role, kids: attr(el, "AXChildren"))
            guard i < ch.count else { ok = false; break }
            el = ch[i]
            role = str(attr(el, "AXRole")) ?? ""
        }
        var r1 = Reader(clip: area)
        if ok, role == ref.r, let n = r1.read(el), liveLabel(n) == ref.l { return (el, statePid) }
    }
    // The tree moved, or the name isn't unique: read the window and look for it.
    var reader = Reader()
    guard let tree = reader.read(win), !reader.busy else { throw Fail("could not read the window (the app may be busy)") }
    var hits: [Node] = []
    var there: Node? = nil
    func walk(_ n: Node) {
        if n.path == ref.p { there = n }
        if n.role == ref.r, liveLabel(n) == ref.l { hits.append(n) }
        n.kids.forEach(walk)
    }
    walk(tree)
    if let k = ref.k {
        // Same-named ones ("Delete" on every row): the words beside it must match too.
        let same = hits.filter { sameSurroundings($0, ref.c ?? "", unique: k == 1 && hits.count == 1) }
        if !ref.l.isEmpty, !(ref.c ?? "").isEmpty, same.count == 1 { return (same[0].el, statePid) }
        if let at = same.first(where: { $0.path == ref.p }), ref.l.isEmpty || hits.count == k { return (at.el, statePid) }
    } else {
        if hits.count == 1 { return (hits[0].el, statePid) }
        if let at = hits.first(where: { $0.path == ref.p }) { return (at.el, statePid) }
    }
    let was = "\(id) was \(quote(clip(ref.l, 40)))"
    if let there, liveLabel(there) != ref.l { throw Fail("\(was); that place now has \(quote(clip(liveLabel(there), 40)))", stale: true) }
    throw Fail(hits.isEmpty ? "\(was), which is gone" : "\(was); several look the same now", stale: true)
}

/// Is it still what the caller asked for, right before acting on it?
func stillIs(_ el: AXUIElement, _ ref: Ref, _ pid: pid_t) -> Bool {
    guard let (now, _) = try? resolveRef(ref, pid: pid, window: loadState().window) else { return false }
    return CFEqual(now, el)
}

func frameOf(_ el: AXUIElement) -> CGRect? {
    let v = attrs(el, ["AXPosition", "AXSize"])
    guard let p = axPoint(v[0]), let s = axSize(v[1]) else { return nil }
    return CGRect(origin: p, size: s)
}

func center(_ el: AXUIElement) -> CGPoint? { frameOf(el).map { CGPoint(x: $0.midX, y: $0.midY) } }

func isSettable(_ el: AXUIElement, _ a: String) -> Bool {
    var b = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(el, a as CFString, &b) == .success && b.boolValue
}

func actionsOf(_ el: AXUIElement) -> [String] {
    var names: CFArray?
    AXUIElementCopyActionNames(el, &names)
    return (names as? [String]) ?? []
}

// MARK: - did it work?

/// Inside a chain (`… then …`), steps before the last keep the ids of the look the chain was
/// planned from: wait for the screen to settle, but don't renumber.
var quietSettle = false
/// Set by scrolls when the window's picture changed even if its text didn't.
var pixelsMoved = false
var chainFirstStep = true
/// The window in front after a chain's last step (its numbers still belong to the first look's window).
var chainFocusWid: UInt32? = nil

/// Show the agent's cursor, and use the time it takes to glide there to read the window as it is now:
/// the only fair thing to compare with afterwards.
func showAndRead(_ kind: String, _ el: AXUIElement?, _ pid: pid_t, _ text: String? = nil) throws -> Snap {
    let win = try workingWindow(pid)
    _ = isGecko(pid)
    let box = Box<Result<Snap, Error>>()
    let g = DispatchGroup()
    DispatchQueue.global(qos: .userInitiated).async(group: g) { box.value = Result { try snapshot(pid, window: win) } }
    showAct(kind, el, text)
    g.wait()
    return try box.value!.get()
}

/// Wait for the screen to react and hold still, then print it. The first line says what is known:
/// "done" (it changed, or `check` proves it) or "unsure" (sent once, nothing to show for it).
func settle(_ pid: pid_t, _ msg: String, before: Snap?, focusCounts: Bool = false, still: Double = 0.3, hint: String = "",
            check: (() -> Bool)? = nil) throws -> String {
    let env = ProcessInfo.processInfo.environment
    let maxWait = quietSettle ? 1.5 : (Double(env["CUTE_DESKTOP_MAX_WAIT_MS"] ?? "") ?? 3000) / 1000
    let hold = quietSettle ? 0.12 : still
    usleep(UInt32((Double(env["CUTE_DESKTOP_SETTLE_MS"] ?? "") ?? 40) * 1000))
    let start = Date()
    var last: Snap? = nil
    var lastChange = start
    var changed = before == nil
    var proven = false
    while true {
        if kill(pid, 0) != 0 {
            if msg.lowercased().contains("cmd+q") || msg.contains("› Quit") { return "done: \(msg); the app quit" }
            outcome = .unsure
            return "unsure: \(msg) once, and then the app quit or crashed"
        }
        // Stay with the window acted on, unless a new one came to the front because of it.
        var win: AXUIElement? = nil
        if let before, before.hasWindow, windowId(focusedWindow(appElement(pid))) == before.focusWid {
            win = (try? windowsOf(appElement(pid)))?.first { windowId($0) == before.wid }
        }
        if let cur = try? snapshot(pid, window: win) {
            if let b = before {
                if cur.hash != b.hash || cur.wid != b.wid || (cur.focusWid != b.focusWid && cur.focusWid > 0 && b.focusWid > 0) || cur.hasWindow != b.hasWindow { changed = true }
                if focusCounts, let f = cur.focused, b.focused == nil || !CFEqual(f, b.focused!) { changed = true }
            }
            if cur.text != last?.text { lastChange = Date() }
            last = cur
            if !changed, !proven, let check, check() { proven = true }
            let now = Date()
            if now.timeIntervalSince(lastChange) >= hold, changed || proven || pixelsMoved || now.timeIntervalSince(start) > 1.2 { break }
        }
        // Never answer without a reading: a busy app gets a little longer.
        if Date().timeIntervalSince(start) > (last == nil ? maxWait + 3 : maxWait) { break }
        usleep(50_000)
    }
    guard let s = last else { throw Fail("\(msg); the app isn't responding, so the result is unknown") }
    var head = "done: \(msg)"
    if before == nil, !s.hasWindow {
        outcome = .unsure
        head = "unsure: \(msg), but no window or panel showed up"
    } else if !changed, !proven, !pixelsMoved {
        outcome = .unsure
        head = "unsure: \(msg) once; nothing on screen changed. It may still have worked: check before repeating" + hint
    }
    if quietSettle {
        var st = loadState()
        if st.pid != s.pid { commit(s) } else { st.screen = s.text; saveState(st) }
        chainFocusWid = s.focusWid
        return head
    }
    return head + "\n" + commit(s)
}

/// For callers without their own reading from before (the overlay's `guide`).
func settleThenLook(_ pid: pid_t, _ msg: String) throws -> String { try settle(pid, msg, before: nil) }

// MARK: - bringing an app forward (only with --front or --force-mouse)

var pendingFocusRestore: pid_t? = nil   // give focus back if killed mid-action
var mouseIsDown: CGPoint? = nil         // release the button if killed mid-click

/// Stop cleanly on SIGTERM/SIGINT (the agent runner kills us when the user says "stop").
func installStopHandlers() {
    for sig in [SIGTERM, SIGINT] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: DispatchQueue.global(qos: .userInteractive))
        src.setEventHandler {
            stopping = true
            usleep(60_000)   // let a key that's down come up
            if let pt = mouseIsDown {
                CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
            }
            if clipboardLoan != nil { usleep(400_000) }   // a paste may be on its way: not with the old clipboard
            clipboardLoan?.giveBack()
            if let p = pendingFocusRestore { bringToFront(p) }
            if guideActive { try? sendOverlay(OverlayCmd(op: "clear", worker: workerName), start: false) }
            exit(130)
        }
        src.resume()
        stopSources.append(src)
    }
}
var stopSources: [DispatchSourceSignal] = []

/// NSWorkspace.frontmostApplication goes stale in a CLI (it updates via the run loop); ask AX instead.
func frontPid() -> pid_t? {
    if let p = serverFrontPid() { return p }
    let sys = AXUIElementCreateSystemWide()
    guard let a = attr(sys, "AXFocusedApplication") else { return NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var pid: pid_t = 0
    return axEl(a).map { AXUIElementGetPid($0, &pid) } == .success ? pid : nil
}

func debug(_ m: @autoclosure () -> String) {
    if ProcessInfo.processInfo.environment["CUTE_DESKTOP_DEBUG"] != nil { FileHandle.standardError.write((m() + "\n").data(using: .utf8)!) }
}

/// NSRunningApplication.activate() and AXFrontmost are ignored for CLI callers on recent macOS;
/// asking Launch Services to open the (already running) app does bring it forward, like `open -a`.
func bringToFront(_ pid: pid_t) {
    let t0 = Date(); defer { debug("bringToFront \(pid): \(Int(Date().timeIntervalSince(t0) * 1000)) ms, front=\(frontPid() ?? -1)") }
    guard let app = NSRunningApplication(processIdentifier: pid) else { return }
    if let url = app.bundleURL, url.pathExtension == "app" {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        let sem = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in sem.signal() }
        func waitFront(_ secs: Double) -> Bool {
            let start = Date()
            while Date().timeIntervalSince(start) < secs {
                if frontPid() == pid { return true }
                usleep(15_000)
            }
            return false
        }
        _ = sem.wait(timeout: .now() + 1)
        // macOS sometimes turns this down for a background process (e.g. while the user types in
        // another app); /usr/bin/open isn't refused.
        if !waitFront(0.15) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-a", url.path]
            try? p.run()
            p.waitUntilExit()
            _ = waitFront(1)
        }
    } else {
        app.activate()
    }
}

/// Workers take turns for the moments they need an app in front (keys, mouse), so keys never land
/// in another worker's app. A system-wide flock on ~/.cute-desktop/focus.lock.
func withFocusLock<T>(_ body: () throws -> T) throws -> T {
    let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cute-desktop/focus.lock").path
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    let fd = open(path, O_CREAT | O_RDWR, 0o644)
    guard fd >= 0 else { return try body() }
    defer { flock(fd, LOCK_UN); close(fd) }
    let start = Date()
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
        if Date().timeIntervalSince(start) > 15 { throw Fail("another worker is holding the keyboard; try again") }
        usleep(30_000)
    }
    return try body()
}

func withFocus<T>(_ pid: pid_t, _ what: String, _ body: () throws -> T) throws -> T {
    if strictBackground, !mouseAllowed, frontPid() != pid { throw Fail("\(what) needs the app in front; add --front") }
    return try withFocusLock { try withFocusUnlocked(pid, body) }
}

/// Inside a chain, the app stays in front between steps; the user's app comes back once, at the end.
var chainActive = false
var chainRestore: pid_t? = nil

func endChainFocus() {
    if let p = chainRestore {
        usleep(150_000)
        bringToFront(p)
        chainRestore = nil
        pendingFocusRestore = nil
    }
}

/// Set when withFocus had to switch apps: only then do keys need a moment before they go in.
var focusJustChanged = true
func focusPause(_ us: UInt32) { if focusJustChanged { usleep(us) } }
/// After keys, before giving focus back: in a chain nothing is given back until the end.
func afterKeysPause(_ us: UInt32) { usleep(chainActive ? 30_000 : us) }

private func withFocusUnlocked<T>(_ pid: pid_t, _ body: () throws -> T) throws -> T {
    let prev = frontPid()
    focusJustChanged = prev != pid
    if prev != pid {
        bringToFront(pid)
        for _ in 0..<40 where frontPid() != pid { usleep(25_000) }
        debug("front now \(frontPid() ?? -1) want \(pid)")
        // Never act on whatever else happens to be in front.
        guard frontPid() == pid else { throw Fail("couldn't bring the app to the front") }
        usleep(80_000)
    }
    if chainActive {
        if chainRestore == nil, let prev, prev != pid { chainRestore = prev; pendingFocusRestore = prev }
        return try body()
    }
    if let prev, prev != pid { pendingFocusRestore = prev }
    defer {
        if let prev, prev != pid {
            usleep(150_000)
            bringToFront(prev)
            pendingFocusRestore = nil
        }
    }
    return try body()
}

// MARK: - input, each sent exactly once

/// Ask for an accessibility action. True = it was, or may have been, received. False = certainly not,
/// so another way of doing the same thing is still safe.
func perform(_ el: AXUIElement, _ action: String) -> Bool {
    gate()
    return received { AXUIElementPerformAction(el, action as CFString) }
}

/// The same for setting a value: no answer in time still counts as received.
func put(_ el: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
    gate()
    return received { AXUIElementSetAttributeValue(el, name as CFString, value) }
}

/// Set when we've been told to stop: nothing more may go out while the stop handler cleans up.
var stopping = false
func gate() { while stopping { usleep(50_000) } }   // the handler ends the process

private func received(_ send: () -> AXError) -> Bool {
    let was = sent
    sent = true
    switch send() {
    case .actionUnsupported, .notImplemented, .invalidUIElement, .illegalArgument, .apiDisabled, .attributeUnsupported:
        sent = was
        return false
    default:
        return true   // success, or no answer in time (a menu or dialog opened, the app is busy): it got it
    }
}

/// Which window keys would go to must be the one whose numbers the caller is looking at.
func checkKeyWindow(_ pid: pid_t) throws {
    let st = loadState()
    guard st.pid == pid, let want = chainFocusWid ?? st.wid, want > 0 else { return }
    let app = appElement(pid)
    let cur = focusedWindow(app)
    let now = windowId(cur)
    if now == want || (cur != nil && now == 0) { return }
    if !strictBackground, let w = try windowsOf(app).first(where: { windowId($0) == want }) {
        AXUIElementPerformAction(w, "AXRaise" as CFString)
        AXUIElementSetAttributeValue(w, "AXMain" as CFString, kCFBooleanTrue)
        usleep(120_000)
        if windowId(focusedWindow(app)) == want { return }
    }
    guard let cur else { throw Fail("the app's window isn't in front of it any more, so keys could go anywhere; run look") }
    throw Fail("keys would go to another window, \(quote(clip(str(attr(cur, "AXTitle")) ?? "", 50))); run look, or click in the right one first")
}

/// Send keys: straight to the app in the background, or with it briefly in front when allowed.
func withKeys<T>(_ pid: pid_t, _ body: () throws -> T) throws -> T {
    if strictBackground || frontPid() == pid {
        return try withFocusLock {
            focusJustChanged = false
            // Many apps ignore keys while they think they're inactive.
            if frontPid() != pid { wakeWindow(pid, windowId(focusedWindow(appElement(pid)))) }
            return try body()
        }
    }
    return try withFocus(pid, "keys") { focusPause(150_000); let r = try body(); afterKeysPause(100_000); return r }
}

/// Click the real mouse once, only if the app's own window is what's under it, and put the pointer back.
func mouseClick(_ pt: CGPoint, pid: pid_t) throws {
    guard mouseAllowed else { throw Fail("this needs the real mouse; add --force-mouse") }
    guard pointVisible(pt, pid: pid) else { throw Fail("another window covers that spot, or it's scrolled out of view") }
    // A floating panel of another app can sit on top without counting as "covering".
    var hit: AXUIElement?, owner: pid_t = 0
    if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(pt.x), Float(pt.y), &hit) == .success, let hit,
       AXUIElementGetPid(hit, &owner) == .success, owner != pid, owner != overlayPid(),
       let other = NSRunningApplication(processIdentifier: owner), other.bundleURL?.pathExtension == "app",
       let mine = NSRunningApplication(processIdentifier: pid)?.bundleURL?.path, !(other.bundleURL?.path ?? "").hasPrefix(mine) {
        throw Fail("\(appName(other)) is on top of that spot")
    }
    let src = CGEventSource(stateID: .hidSystemState)
    let home = CGEvent(source: nil)?.location
    gate()
    sent = true
    mouseIsDown = pt
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(30_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
    mouseIsDown = nil
    usleep(30_000)
    if let home { CGWarpMouseCursorPosition(home); CGAssociateMouseAndMouseCursorPosition(1) }
}

/// Does the app agree that `el` is what's at this point? (Some apps report wrong positions.)
func isAt(_ pt: CGPoint, _ el: AXUIElement, _ pid: pid_t) -> Bool {
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(appElement(pid), Float(pt.x), Float(pt.y), &hit) == .success, let hit else { return true }
    func inside(_ a: AXUIElement, _ b: AXUIElement) -> Bool {   // a is b or somewhere in it
        var x: AXUIElement? = a
        for _ in 0..<30 { guard let y = x else { return false }; if CFEqual(y, b) { return true }; x = axEl(attr(y, "AXParent")) }
        return false
    }
    if inside(hit, el) || inside(el, hit) { return true }
    guard let a = frameOf(hit), let b = frameOf(el) else { return true }
    return b.insetBy(dx: -3, dy: -3).contains(a)
}

func click(_ id: Int) throws -> String {
    // Calculator's "7" button is rarely number 7.
    let refs = loadState().refs
    if !explicitId, let named = refs.first(where: { $0.value.l == String(id) && $0.key != String(id) && $0.value.r != "AXStaticText" }) {
        throw Fail("\(id) could mean number \(id)" + (refs[String(id)].map { " (\(quote(clip($0.l, 30))))" } ?? "") + " or the one named \"\(id)\"; click @\(id) for the number, @\(named.key) for the name")
    }
    if let ref = loadState().refs[String(id)], ref.root == "ocr" { return try ocrClick(id, ref) }
    let (el, ref, pid) = try resolve(id)
    return try clickElement(el, ref, pid, "\(id) \(quote(clip(ref.l, 60)))")
}

/// click "Generate": the one live element with that name, or nothing.
func clickNamed(_ text: String, pid: pid_t) throws -> String {
    let s = try snapshot(pid, window: try workingWindow(pid), patient: true)
    var hits = matches(s, text, clickable: true, exactOnly: true)
    if hits.count > 1 { let on = hits.filter { $0.node.enabled }; if !on.isEmpty { hits = on } }
    guard let it = hits.first else {
        // "Save" must never press "Don't Save": anything but the full name is only a suggestion.
        let near = matches(s, text, clickable: true)
        if !near.isEmpty { throw Fail("nothing is called exactly \(quote(text)); close ones:\n" + numbered(s, Array(near.prefix(8))).joined(separator: "\n")) }
        let plain = matches(s, text)
        throw Fail(plain.isEmpty ? "nothing here matches \(quote(text))" : "\(quote(text)) is only text here, not something to click:\n" + numbered(s, Array(plain.prefix(5))).joined(separator: "\n"))
    }
    if hits.count > 1 {
        throw Fail("\(hits.count) things match \(quote(text)); click one by number:\n" + numbered(s, Array(hits.prefix(12))).joined(separator: "\n"))
    }
    _ = numbered(s, [it])
    guard let ref = loadState().refs[String(it.id)] else { throw Fail("could not find \(quote(text)) again") }
    return try clickElement(it.node.el, ref, pid, "\(it.id) \(quote(clip(ref.l, 60)))")
}

func clickElement(_ el: AXUIElement, _ ref: Ref, _ pid: pid_t, _ name: String) throws -> String {
    let probe = Node(el, [])
    let v = attrs(el, ["AXRole", "AXSubrole", "AXEnabled"])
    probe.role = str(v[0]) ?? ""; probe.sub = str(v[1]) ?? ""
    let role = shortRole(probe)
    if (v[2] as? Bool) == false, !forceMouse { throw Fail("\(name) is disabled") }
    let acts = actionsOf(el)
    let extrasItem = ref.root == "extras"
    let before = extrasItem ? nil : try showAndRead("click", el, pid)
    if extrasItem { showAct("click", el) }
    guard stillIs(el, ref, pid) else { throw Fail("\(name) changed just now", stale: true) }
    var how = "clicked"
    func clickInside() throws {
        guard !extrasItem, let pt = center(el) else { throw Fail("\(name) has no position in a window") }
        guard isAt(pt, el, pid) else { throw Fail("the app says something else is where \(name) should be; try --by-text") }
        try directClick(pt, pid: pid, wid: ref.w ?? 0)
        how = "clicked in the window on"
    }
    if byText {
        guard let near = center(el), let pt = ocrFind(ref.l.split(separator: ",").first.map(String.init) ?? ref.l, pid: pid, near: near) else {
            throw Fail("could not find the words of \(name) on a screenshot (or found them more than once)")
        }
        if forceMouse { try withFocus(pid, "this click") { try mouseClick(pt, pid: pid) } }
        else { try directClick(pt, pid: pid, wid: ref.w ?? 0) }
        how = "clicked the words of"
    } else if forceMouse {
        guard let pt = center(el) else { throw Fail("\(name) has no position on screen") }
        try withFocus(pid, "this click") {
            guard isAt(pt, el, pid) else { throw Fail("the app says something else is where \(name) should be; try --by-text") }
            try mouseClick(pt, pid: pid)
        }
        how = "mouse-clicked"
    } else if directArg {
        try clickInside()
    } else if acts.contains("AXPress"), perform(el, "AXPress") {
    } else if ["AXRow", "AXCell"].contains(ref.r), isSettable(el, "AXSelected"),
              put(el, "AXSelected", kCFBooleanTrue) {
        how = "selected"
    } else if let a = acts.first(where: { ["AXConfirm", "AXPick", "AXOpen"].contains($0) }), perform(el, a) {
    } else if TEXT_ROLES.contains(role), put(el, "AXFocused", kCFBooleanTrue) {
        how = "put the cursor in"
    } else {
        try clickInside()   // nothing to press: click the spot itself
    }
    if extrasItem {
        usleep(300_000)
        let target = popupOwner(pid)
        var st = loadState(); st.pid = target; st.window = ""; st.wid = 0; st.refs = [:]; saveState(st)
        return try settle(target, "\(how) \(name)", before: nil)
    }
    let hint = how == "clicked" ? ". If it really did nothing, --direct clicks the spot itself (still in the background)" : ""
    return try settle(pid, "\(how) \(name)", before: before, focusCounts: TEXT_ROLES.contains(role), hint: hint) {
        // Already-selected rows and tabs, focused fields: no change, but the state is what was asked for.
        if TEXT_ROLES.contains(role) { return (attr(el, "AXFocused") as? Bool) == true }
        if ["row", "cell"].contains(role) || how == "selected" { return (attr(el, "AXSelected") as? Bool) == true }
        if ["radio", "tab"].contains(role) { return str(attr(el, "AXValue")) == "1" || (attr(el, "AXSelected") as? Bool) == true }
        return false
    }
}

/// After a menu bar item is clicked, the panel may belong to it or to Control Center / Notification Center.
func popupOwner(_ owner: pid_t) -> pid_t {
    let ids = ["com.apple.controlcenter", "com.apple.notificationcenterui"]
    // System panels first: MenuBarAgent (the owner of system items) also has a tall overflow window.
    var pids: [pid_t] = NSWorkspace.shared.runningApplications
        .filter { ids.contains($0.bundleIdentifier?.lowercased() ?? "") }.map { $0.processIdentifier }
    pids.append(owner)
    for _ in 0..<10 {
        for p in pids {
            let wins = (attr(appElement(p), "AXWindows") as? [AXUIElement]) ?? []
            // The menu bar strip itself is a short window; a panel or menu is taller.
            if wins.contains(where: { (axSize(attr($0, "AXSize"))?.height ?? 0) > 60 }) { return p }
        }
        usleep(100_000)
    }
    return owner
}

/// Set a slider/stepper to a number, or a checkbox/switch to on/off, and report what it really is now.
func setValue(_ id: Int, _ raw: String) throws -> String {
    let (el, ref, pid) = try resolve(id)
    let name = "\(id) \(quote(clip(ref.l, 40)))"
    if (attr(el, "AXEnabled") as? Bool) == false { throw Fail("\(name) is disabled") }
    let word = raw.lowercased()
    let on = ["on", "true", "yes", "enable", "enabled", "checked"], off = ["off", "false", "no", "disable", "disabled", "unchecked"]
    let toggles = ["AXCheckBox", "AXRadioButton", "AXSwitch", "AXDisclosureTriangle"].contains(ref.r) || str(attr(el, "AXSubrole")) == "AXToggle"
    func state() -> Bool? { str(attr(el, "AXValue")).flatMap { $0 == "1" ? true : $0 == "0" ? false : nil } }
    if toggles {
        guard on.contains(word) || off.contains(word) || word == "1" || word == "0" else { throw Fail("\(name) can only be set to on or off") }
        let want = on.contains(word) || word == "1"
        guard let cur = state() ?? (str(attr(el, "AXValue")) == "2" ? !want : nil) else { throw Fail("\(name) doesn't say whether it's on; use click") }
        if cur == want { return quietSettle ? "done: \(name) was already \(word)" : "done: \(name) was already \(word)\n" + commit(try snapshot(pid, window: try workingWindow(pid))) }
        if ref.r == "AXRadioButton", !want { throw Fail("a radio button turns off when you pick another one") }
        let before = try showAndRead("click", el, pid)
        guard stillIs(el, ref, pid), state() == cur || str(attr(el, "AXValue")) == "2" else { throw Fail("\(name) changed just now", stale: true) }
        guard perform(el, "AXPress") else { throw Fail("\(name) can't be pressed in the background; try click \(id) --force-mouse") }
        let out = try settle(pid, "set \(name) \(want ? "on" : "off")", before: before) { state() == want }
        guard let now = state(), now != want else { return out }
        outcome = .unsure
        let rest = out.split(separator: "\n", maxSplits: 1).dropFirst().first.map { "\n" + $0 } ?? ""
        return "unsure: pressed \(name) once, but it still says \(now ? "on" : "off") (it may be asking you something, or refuse)" + rest
    }
    guard let x = Double(raw.replacingOccurrences(of: "%", with: "")), x.isFinite else { throw Fail("\(name) needs a number") }
    let lo = (attr(el, "AXMinValue") as? NSNumber)?.doubleValue, hi = (attr(el, "AXMaxValue") as? NSNumber)?.doubleValue
    func value() -> Double? { (attr(el, "AXValue") as? NSNumber)?.doubleValue }
    guard ["AXSlider", "AXIncrementor", "AXScrollBar", "AXSplitter", "AXLevelIndicator"].contains(ref.r) || value() != nil && isSettable(el, "AXValue") else {
        throw Fail("\(name) has no number to set; use click or type")
    }
    var target = x
    if raw.hasSuffix("%") {
        guard let lo, let hi, hi > lo else { throw Fail("\(name) has no range, so a percentage means nothing; use a number") }
        target = lo + (hi - lo) * x / 100
    }
    if let lo, let hi, target < lo || target > hi { throw Fail("\(raw) is outside \(name)'s range, \(num(lo))–\(num(hi))") }
    let before = try showAndRead("click", el, pid)
    guard stillIs(el, ref, pid) else { throw Fail("\(name) changed just now", stale: true) }
    guard put(el, "AXValue", NSNumber(value: target)) else {
        throw Fail("\(name) can't be set; click it and use keys instead")
    }
    usleep(80_000)
    let near = max(abs((hi ?? target) - (lo ?? 0)) * 0.01, 0.001)
    let out = try settle(pid, "set \(name) to \(num(value() ?? target))", before: before) { value().map { abs($0 - target) <= near } ?? false }
    if let now = value(), abs(now - target) > near {
        outcome = .unsure
        let rest = out.split(separator: "\n", maxSplits: 1).dropFirst().first.map { "\n" + $0 } ?? ""
        return "unsure: asked \(name) for \(num(target)), but it's at \(num(now)) (it may only stop at certain values)" + rest
    }
    return out
}

func num(_ d: Double) -> String { d == d.rounded() ? (Int(exactly: d).map(String.init) ?? String(format: "%g", d)) : String(format: "%.2f", d) }

// MARK: - keys

/// Keys that sit in the same place on every layout. Letters and signs come from `layoutKeys`.
let KEYCODES: [String: CGKeyCode] = [
    "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
    "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100, "f9": 101, "f11": 103, "f10": 109, "f12": 111,
    "home": 115, "pageup": 116, "forwarddelete": 117, "f4": 118, "end": 119, "f2": 120, "pagedown": 121,
    "f1": 122, "left": 123, "right": 124, "down": 125, "up": 126,
]
private let US_KEYS: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
    "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
    "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
    "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
]

/// Where each character is on the user's own keyboard layout: on a French one, the US place of "a" is
/// "q", and ⌘A would quit the app. The Bool = needs shift.
let layoutKeys: [String: (CGKeyCode, Bool)] = {
    var map: [String: (CGKeyCode, Bool)] = [:]
    if let src = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
       let raw = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) {
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        data.withUnsafeBytes { buf in
            guard let layout = buf.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for shift in [false, true] {
                for code in 0..<51 where ![36, 48, 49, 51].contains(code) {
                    var dead: UInt32 = 0, n = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let ok = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), shift ? 2 : 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &n, &chars)
                    guard ok == noErr, n == 1 else { continue }
                    let c = String(utf16CodeUnits: chars, count: 1).lowercased()
                    if map[c] == nil { map[c] = (CGKeyCode(code), shift) }
                }
            }
        }
    }
    if map["a"] == nil { for (k, v) in US_KEYS { map[k] = (v, false) } }
    return map
}()

/// Names models use for keys: page_down, pgdn, backslash, arrow_down, spacebar…
func keyAlias(_ k: String) -> String {
    if KEYCODES[k] != nil || layoutKeys[k] != nil { return k }
    let t = k.replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
    let map = ["pgdn": "pagedown", "pgdown": "pagedown", "pgup": "pageup", "backslash": "\\", "slash": "/", "plus": "+", "minus": "-",
               "equals": "=", "comma": ",", "period": ".", "dot": ".",
               "spacebar": "space", "del": "delete", "fwddelete": "forwarddelete", "ret": "return",
               "arrowdown": "down", "downarrow": "down", "arrowup": "up", "uparrow": "up",
               "arrowleft": "left", "leftarrow": "left", "arrowright": "right", "rightarrow": "right"]
    return map[t] ?? t
}

/// "cmd+shift+t" -> key code and modifiers; throws on anything unknown, before anything is pressed.
func parseKey(_ combo: String) throws -> (CGKeyCode, CGEventFlags) {
    var flags: CGEventFlags = [], key: CGKeyCode? = nil
    var parts = combo.lowercased().split(separator: "+", omittingEmptySubsequences: true).map(String.init)
    if combo.hasSuffix("+") { parts.append("+") }   // cmd++
    for part in parts {
        switch part {
        case "cmd", "command", "meta": flags.insert(.maskCommand)
        case "shift": flags.insert(.maskShift)
        case "alt", "opt", "option": flags.insert(.maskAlternate)
        case "ctrl", "control": flags.insert(.maskControl)
        case "fn": flags.insert(.maskSecondaryFn)
        default:
            guard key == nil else { throw Fail("\(quote(combo)) has two keys; write them as separate combos") }
            let k = keyAlias(part)
            if let c = KEYCODES[k] { key = c }
            else if let (c, shift) = layoutKeys[k] { key = c; if shift { flags.insert(.maskShift) } }
            else { throw Fail("unknown key \(quote(part))") }
        }
    }
    guard let key else { throw Fail("no key in \(quote(combo))") }
    return (key, flags)
}

@discardableResult func keyCode(_ combo: String) throws -> CGKeyCode { try parseKey(combo).0 }

func sendKey(_ combo: String, pid: pid_t) throws {
    let (key, flags) = try parseKey(combo)
    gate()
    let src = CGEventSource(stateID: .hidSystemState)
    sent = true
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)
        e?.flags = flags
        e?.postToPid(pid)
        usleep(8_000)
    }
}

/// One real key press per character, for apps that read keys rather than text (Calculator, games):
/// they only see the first character of a batch.
func typeKeys(_ text: String, pid: pid_t) {
    let src = CGEventSource(stateID: .hidSystemState)
    sent = true
    for ch in text {
        gate()
        let key = layoutKeys[String(ch).lowercased()]
        let shift = key.map { $0.1 || (ch.isUppercase) } ?? false
        let u = Array(String(ch).utf16)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: ch.isNewline ? 36 : key?.0 ?? 0, keyDown: down)
            e?.flags = shift ? .maskShift : []
            if !ch.isNewline { e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
            e?.postToPid(pid)
            usleep(3_000)
        }
        usleep(4_000)
    }
}

func typeText(_ text: String, pid: pid_t) {
    let src = CGEventSource(stateID: .hidSystemState)
    var chunk: [UniChar] = []
    sent = true
    func flush() {
        guard !chunk.isEmpty else { return }
        gate()
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
            e?.flags = []   // the user may be holding a modifier
            e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            e?.postToPid(pid)
        }
        usleep(6_000)
        chunk = []
    }
    // Whole characters only: half an emoji is garbage.
    for ch in text {
        let u = Array(String(ch).utf16)
        if chunk.count + u.count > 16 { flush() }
        chunk += u
    }
    flush()
}

/// Shortcuts that normally leave nothing to see: silence from them isn't a warning sign.
private let SILENT_KEYS: Set<String> = ["cmd+a", "left", "right", "up", "down", "home", "end", "pageup", "pagedown", "shift+left", "shift+right",
                                        "shift+up", "shift+down", "cmd+left", "cmd+right", "cmd+up", "cmd+down", "alt+left", "alt+right"]

func pressKeys(_ combos: [String], times: Int, pid: pid_t) throws -> String {
    let seq = Array(repeating: combos, count: times).flatMap { $0 }
    for c in Set(seq) { _ = try parseKey(c) }   // reject typos before pressing anything
    try checkKeyWindow(pid)
    let shown = combos.map(prettyKeys).joined(separator: "  ") + (times > 1 ? "  ×\(times)" : "")
    let before = try showAndRead("key", nil, pid, shown)
    let clips = NSPasteboard.general.changeCount
    try withKeys(pid) { try checkKeyWindow(pid); for c in seq { try sendKey(c, pid: pid); usleep(20_000) } }
    let silent = seq.allSatisfy { SILENT_KEYS.contains($0.lowercased()) }
    let copies = seq.contains { ["cmd+c", "cmd+x"].contains($0.lowercased()) }
    return try settle(pid, "pressed " + combos.joined(separator: " ") + (times > 1 ? " ×\(times)" : ""), before: before, focusCounts: true,
                      hint: strictBackground && frontPid() != pid ? ". Some apps ignore keys in the background: --front brings it forward" : "") {
        silent || copies && NSPasteboard.general.changeCount != clips
    }
}

// MARK: - typing

/// The clipboard as it was, put back unless someone copied something new meanwhile.
final class ClipboardLoan {
    private var saved: [[NSPasteboard.PasteboardType: Data]] = []
    private var ours = 0
    init(_ text: String) {
        let pb = NSPasteboard.general
        for it in pb.pasteboardItems ?? [] {
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in it.types { if let x = it.data(forType: t) { d[t] = x } }
            saved.append(d)
        }
        pb.clearContents()
        let it = NSPasteboardItem()
        it.setString(text, forType: .string)
        // Ask clipboard managers not to keep it.
        it.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pb.writeObjects([it])
        ours = pb.changeCount
    }
    func giveBack() {
        let pb = NSPasteboard.general
        guard ours > 0, pb.changeCount == ours else { ours = 0; return }
        ours = 0
        pb.clearContents()
        pb.writeObjects(saved.filter { !$0.isEmpty }.map { d in
            let it = NSPasteboardItem()
            for (t, x) in d { it.setData(x, forType: t) }
            return it
        })
    }
}
var clipboardLoan: ClipboardLoan? = nil   // given back if we're killed mid-paste

/// What a field holds. Web editors sometimes keep it in child text elements instead of the value.
func fieldText(_ el: AXUIElement) -> String? {
    let v = attr(el, "AXValue") as? String
    if let v, !v.isEmpty { return v }
    guard ["AXTextArea", "AXGroup"].contains(str(attr(el, "AXRole")) ?? "") else { return v }
    var r = Reader()
    guard let n = r.read(el) else { return v }
    var parts: [String] = []
    func walk(_ x: Node) { if x.role == "AXStaticText", let t = x.value, !t.isEmpty { parts.append(t) }; x.kids.forEach(walk) }
    n.kids.forEach(walk)
    return parts.isEmpty ? v : parts.joined()
}

/// `plain` for long texts, in one pass. nil = a quote or dash carries an accent or invisible mark, which the slow way leaves alone.
private func plainFast(_ s: String) -> String? {
    var s = s
    return s.withUTF8 { b in
        var out: [UInt8] = [], i = 0, marked = false   // marked = the letter before was one of the replaced ones
        out.reserveCapacity(b.count)
        while i < b.count {
            let x = b[i]
            if x < 128 {
                if x != 32, x < 9 || x > 13 { out.append(x) }
                marked = false; i += 1
                continue
            }
            let bytes = b[i..<(i + (x >= 0xF0 ? 4 : x >= 0xE0 ? 3 : 2))], c = String(decoding: bytes, as: UTF8.self).unicodeScalars.first!
            i = bytes.endIndex
            let kind = c.properties.generalCategory
            if marked, kind == .format || "-\(c)".count == 1 { return nil }
            marked = true
            switch c {
            case "“", "”": out.append(34)
            case "‘", "’": out.append(39)
            case "—": out += [45, 45]
            case "–": out.append(45)
            case "…": out += [46, 46, 46]
            default:
                marked = false
                if !CharacterSet.whitespacesAndNewlines.contains(c), kind != .format, c != "\u{FFFC}" { out += bytes }
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Same words, whatever the app did to spaces, line breaks and typographic quotes.
private func plain(_ s: String) -> String {
    if s.utf16.count > LONG, let fast = plainFast(s) { return fast }
    var t = s
    for (a, b) in ["“": "\"", "”": "\"", "‘": "'", "’": "'", "—": "--", "–": "-", "…": "..."] { t = t.replacingOccurrences(of: a, with: b) }
    return String(String.UnicodeScalarView(t.unicodeScalars.filter {
        !CharacterSet.whitespacesAndNewlines.contains($0) && $0.properties.generalCategory != .format && $0 != "\u{FFFC}"
    }))
}

private func times(_ needle: String, in hay: String) -> Int {
    guard !needle.isEmpty else { return 0 }
    return hay.components(separatedBy: needle).count - 1
}

enum Landed { case yes, unreadable, no(String) }

/// Is `text` in the field exactly once? `replacing` = it should be all there is.
func landed(_ now: String?, was: String?, text: String, replacing: Bool, secret: Bool) -> Landed {
    guard let now else { return .unreadable }
    if secret {
        let want = text.count + (replacing ? 0 : (was ?? "").count)
        return now.count == want ? .yes : .no("the password field has \(now.count) characters, expected \(want)")
    }
    let n = plain(now), t = plain(text), w = plain(was ?? "")
    if replacing {
        if n == t { return .yes }
        if t.isEmpty { return .no("the field still has text in it") }
        let c = times(t, in: n)
        if c > 1 { return .no("the text is in the field \(c) times") }
        if c == 1 {
            // An address bar may complete what was typed; old text left behind is a different matter.
            if !w.isEmpty, n == t + w || n == w + t || n.count >= t.count + w.count { return .no("the text was added to what was there instead of replacing it") }
            return n.count <= t.count + 60 ? .yes : .no("the field has \(now.count) characters, expected \(text.count)")
        }
    } else {
        if n.count == w.count + t.count, times(t, in: n) >= 1 { return .yes }
        let c = times(t, in: n) - times(t, in: w)
        if c == 1 { return .yes }
        if c > 1 { return .no("the text went in \(c) times") }
        if n.contains(t), n != w { return .yes }   // it replaced a selection that held the same words
    }
    if n == w { return .no("the field hasn't changed") }
    return .no("the field now has \(now.count) characters: \(quote(clip(now, 60)))")
}

/// Is the keyboard cursor in `el`? nil = the app doesn't say.
private func hasCursor(_ el: AXUIElement, _ pid: pid_t) -> Bool? {
    if (attr(el, "AXFocused") as? Bool) == true { return true }
    guard let f = axEl(attr(appElement(pid), "AXFocusedUIElement")) else { return nil }
    var x: AXUIElement? = f
    for _ in 0..<12 { guard let y = x else { break }; if CFEqual(y, el) { return true }; x = axEl(attr(y, "AXParent")) }
    return false
}

/// Select everything in the field, and make sure of it: typing over half a selection mangles the text.
private func selectAll(_ el: AXUIElement, _ pid: pid_t, _ text: String) throws {
    let want = text.utf16.count
    func selected() -> Int? {
        guard let v = attr(el, "AXSelectedTextRange"), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r.length : nil
    }
    func all() -> Bool { (selected() ?? -1) >= want }
    if isSettable(el, "AXSelectedTextRange") {
        var r = CFRange(location: 0, length: want)
        if let v = AXValueCreate(.cfRange, &r) { AXUIElementSetAttributeValue(el, "AXSelectedTextRange" as CFString, v) }
        for _ in 0..<8 { if all() { return }; usleep(15_000) }
    }
    try sendKey("cmd+a", pid: pid)
    for _ in 0..<12 { if all() { return }; usleep(20_000) }
    // Rich editors count differently or don't say; only a selection that's clearly missing is a stop.
    if let n = selected(), n < want / 2 { throw Fail("couldn't select the old text to replace it; nothing was typed") }
}

/// type [n] "text" [press <keys>]: put the text in once, check that it's there, then press the keys.
/// In a terminal the "field" is the whole scrollback: text can only go in at the prompt.
func isTerminal(_ pid: pid_t) -> Bool {
    let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.lowercased() ?? ""
    return ["com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm"].contains { id.hasPrefix($0) }
}

func type(_ id: Int?, _ text: String, then keys: [String] = []) throws -> String {
    for k in keys { _ = try parseKey(k) }
    if let id, let r = loadState().refs[String(id)], r.root == "ocr" {
        // Text from a screenshot: click it for the cursor, then type there.
        let quiet = quietSettle
        quietSettle = true
        defer { quietSettle = quiet }
        _ = try ocrClick(id, r)
        outcome = .done   // a click into a field rarely shows in the text; the typing is checked below
        quietSettle = quiet
        return try type(nil, text, then: keys)
    }
    var field: AXUIElement? = nil, ref: Ref? = nil
    let pid: pid_t
    if let id {
        let (el, r, p) = try resolve(id)
        field = el; ref = r; pid = p
        if (attr(el, "AXEnabled") as? Bool) == false { throw Fail("\(id) \(quote(clip(r.l, 40))) is disabled") }
        let n = Node(el, []); n.role = r.r; n.sub = str(attr(el, "AXSubrole")) ?? ""
        let role = shortRole(n)
        if INTERACTIVE.contains(role), !TEXT_ROLES.contains(role), !isSettable(el, "AXValue") || ["checkbox", "switch", "slider", "radio"].contains(role) {
            throw Fail("\(id) \(quote(clip(r.l, 40))) is a \(role), not a text field")
        }
    } else {
        pid = try targetPid(appArg, input: true)
        try checkKeyWindow(pid)
        if let f = axEl(attr(appElement(pid), "AXFocusedUIElement")) {
            let n = Node(f, []); n.role = str(attr(f, "AXRole")) ?? ""; n.sub = str(attr(f, "AXSubrole")) ?? ""
            if TEXT_ROLES.contains(shortRole(n)) { field = f }
        }
    }
    let replaces = id != nil && !isTerminal(pid)
    let secret = field.map { str(attr($0, "AXSubrole")) == "AXSecureTextField" } ?? false
    let shown = secret ? "••••" : clip(text, 60)
    let before = try showAndRead("type", id == nil ? nil : field, pid, shown)
    let place = id.map { "into \($0) \(quote(clip(ref?.l ?? "", 40)))" } ?? "at the cursor"
    var was: String? = nil
    var result = Landed.unreadable
    try withKeys(pid) {
        if let id, let el = field, let ref {
            // stillIs would trip over fields named by their own content; role and place were just checked.
            if !ref.l.isEmpty, !stillIs(el, ref, pid) { throw Fail("\(id) \(quote(clip(ref.l, 40))) changed just now", stale: true) }
            if hasCursor(el, pid) != true { AXUIElementSetAttributeValue(el, "AXFocused" as CFString, kCFBooleanTrue); usleep(40_000) }
            if hasCursor(el, pid) != true, actionsOf(el).contains("AXPress") { _ = perform(el, "AXPress"); usleep(80_000) }
            for _ in 0..<8 where hasCursor(el, pid) == false { usleep(25_000) }
            if hasCursor(el, pid) == false { throw Fail("couldn't put the cursor in \(id), so nothing was typed" + (strictBackground ? "; try --front" : "")) }
            if hasCursor(el, pid) == nil { try checkKeyWindow(pid) }   // the app doesn't say: at least the right window
        } else {
            try checkKeyWindow(pid)
        }
        was = field.flatMap(fieldText)
        if replaces, let el = field, let w = was, !w.isEmpty { try selectAll(el, pid, w) }
        if text.isEmpty {
            if replaces, !(was ?? "").isEmpty { try sendKey("delete", pid: pid) }
        } else {
            let long = text.utf16.count > 200 || text.contains(where: \.isNewline)   // typed line breaks can send a message half-written
            if field == nil, !long {
                typeKeys(text, pid: pid)
            } else if secret || !long {
                typeText(text, pid: pid)
            } else if frontPid() != pid, let el = field, isSettable(el, "AXSelectedText"),
                      put(el, "AXSelectedText", text as CFString) {
                // straight into the selection: no clipboard, works in the background
            } else {
                clipboardLoan = ClipboardLoan(text)
                try sendKey("cmd+v", pid: pid)
            }
        }
        defer { clipboardLoan?.giveBack(); clipboardLoan = nil }
        func pressAfter() throws {
            guard !keys.isEmpty else { return }
            guard case .yes = result else {
                throw Fail("typed once \(place), but this app doesn't say what it holds, so \(keys.joined(separator: " ")) wasn't pressed. Check the text on the screen, then: key \(keys.joined(separator: " "))")
            }
            for k in keys {
                try checkKeyWindow(pid)
                if k == keys[0], let el = field, hasCursor(el, pid) == false { throw Fail("typed \(place), but the cursor has moved elsewhere since, so \(keys.joined(separator: " ")) wasn't pressed") }
                try sendKey(k, pid: pid); usleep(25_000)
            }
        }
        // Big texts arrive in pieces: wait for exactly one copy, or until it has clearly stopped coming.
        guard let el = field, was != nil || fieldText(el) != nil else {
            usleep(clipboardLoan == nil ? 60_000 + UInt32(min(text.count, 2000)) * 300 : 800_000)
            try pressAfter()
            return
        }
        let deadline = Date().addingTimeInterval(1.5 + Double(text.count) / 400)
        var last = fieldText(el), lastMove = Date(), good = 0
        while true {
            result = landed(fieldText(el), was: was, text: text, replacing: replaces, secret: secret)
            if case .yes = result { good += 1; if good >= 2 { break } } else { good = 0 }
            if case .unreadable = result { break }
            let now = fieldText(el)
            if now != last { last = now; lastMove = Date() }
            if Date() > deadline || (now != was && Date().timeIntervalSince(lastMove) > 1) { break }
            usleep(25_000)
        }
        if case .no(let why) = result {
            let tip = why.contains("hasn't changed") && strictBackground && frontPid() != pid ? " This app may ignore typing in the background: --front brings it forward." : ""
            throw Fail("typed once \(place), but \(why)." + (keys.isEmpty ? "" : " Didn't press \(keys.joined(separator: " ")).") + " Look before typing again.\(tip)")
        }
        try pressAfter()
    }
    var ok = false
    if case .yes = result { ok = true }
    // Keys that should do something (return to send) have to show it; plain text has been checked.
    let done = secret ? "typed the password \(place)" : text.isEmpty ? "cleared \(id.map(String.init) ?? "nothing")" : "typed \(quote(clip(text, 40))) \(place)"
    return try settle(pid, done + (keys.isEmpty ? "" : " and pressed " + keys.joined(separator: " ")) + (ok || text.isEmpty ? "" : " (this app doesn't say what it holds: check it on the screen)"), before: before) {
        ok && keys.isEmpty
    }
}

// MARK: - scrolling

func scroll(_ id: Int?, _ dir: String, _ amount: Int) throws -> String {
    guard ["up", "down", "left", "right"].contains(dir) else { throw Fail("scroll up, down, left or right (not \(quote(dir)))") }
    let amount = min(max(amount, 1), 50)
    let sign: Double = ["up", "left"].contains(dir) ? -1 : 1
    let vertical = ["up", "down"].contains(dir)
    let el: AXUIElement, pid: pid_t
    if let id { let r = try resolve(id); el = r.0; pid = r.2 }
    else {
        pid = try targetPid(appArg, input: true)
        guard let w = try workingWindow(pid) else { throw Fail("no window to scroll") }
        el = w
    }
    let msg = "scrolled \(id.map { "\($0) " } ?? "")\(dir)" + (amount > 1 ? " ×\(amount)" : "")
    let before = try showAndRead("scroll", id == nil ? nil : el, pid, dir)
    // Prefer the scroll area's own scrollbar: no mouse, works when the app isn't in front.
    var area: AXUIElement? = id == nil ? nil : el
    for _ in 0..<12 {
        guard let a = area, str(attr(a, "AXRole")) != "AXScrollArea" else { break }
        area = axEl(attr(a, "AXParent"))
    }
    if let a = area, let bar = axEl(attr(a, vertical ? "AXVerticalScrollBar" : "AXHorizontalScrollBar")),
       isSettable(bar, "AXValue"), let cur = (attr(bar, "AXValue") as? NSNumber)?.doubleValue {
        // Most of a screenful at a time, so nothing goes by unseen.
        var step = 0.25
        if let view = frameOf(a), let doc = (attr(a, "AXContents") as? [AXUIElement])?.first.flatMap(frameOf) {
            let seen = vertical ? view.height : view.width, all = vertical ? doc.height : doc.width
            if all > seen + 1 { step = min(1, 0.85 * seen / (all - seen)) }
        }
        let next = min(1, max(0, cur + sign * step * Double(amount)))
        if next == cur { return "done: already at the \(sign < 0 ? "start" : "end")" + (quietSettle ? "" : "\n" + commit(before)) }
        if put(bar, "AXValue", NSNumber(value: next)) {
            return try settle(pid, msg + (next == 0 || next == 1 ? " (reached the \(next == 0 ? "start" : "end"))" : ""), before: before) {
                abs(((attr(bar, "AXValue") as? NSNumber)?.doubleValue ?? cur) - cur) > 0.0001
            }
        }
    }
    guard let f = frameOf(el) else { throw Fail("can't scroll \(id.map(String.init) ?? "this window")") }
    let pt = CGPoint(x: f.midX, y: id == nil ? f.minY + f.height * 0.55 : f.midY)
    // iPad-style apps (WhatsApp) ignore the wheel in the background, but offer "scroll a page" themselves.
    let page = ["up": "AXScrollUpByPage", "down": "AXScrollDownByPage", "left": "AXScrollLeftByPage", "right": "AXScrollRightByPage"][dir]!
    var holder: AXUIElement? = el
    if id == nil {
        var hit: AXUIElement?
        holder = AXUIElementCopyElementAtPosition(appElement(pid), Float(pt.x), Float(pt.y), &hit) == .success ? hit : nil
    }
    for _ in 0..<12 {
        guard let h = holder else { break }
        if actionsOf(h).contains(page) {
            for i in 0..<amount { guard perform(h, page) else { break }; if i + 1 < amount { usleep(350_000) } }
            if sent { return try settle(pid, msg, before: before, hint: ". It may be at the end") }
            break
        }
        holder = axEl(attr(h, "AXParent"))
    }
    let shot = windowThumb(pid)
    defer { pixelsMoved = false }
    func wheel(_ post: (CGEvent) throws -> Void) rethrows {
        let lines = Int32(sign) * 8 * Int32(amount)
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: vertical ? 1 : 2,
                              wheel1: vertical ? -lines : 0, wheel2: vertical ? 0 : -lines, wheel3: 0) else { return }
        e.location = pt
        gate()
        try post(e)
        sent = true
        usleep(250_000)
    }
    if strictBackground, frontPid() != pid {
        let wid = windowId(try workingWindow(pid))
        try wheel { try directScroll($0, pt, pid: pid, wid: wid) }
    } else {
        try withFocus(pid, "scrolling") {
            guard pointVisible(pt, pid: pid) else { throw Fail("another window covers the part to scroll") }
            wheel { $0.post(tap: .cghidEventTap) }
        }
    }
    pixelsMoved = thumbsDiffer(shot, windowThumb(pid))
    return try settle(pid, msg, before: before, hint: strictBackground && frontPid() != pid ? ". It may be at the end, or need --front" : ". It may be at the end")
}

// MARK: - reading and opening

func read(_ id: Int) throws -> String {
    if let ref = loadState().refs[String(id)], ref.root == "ocr" { return ref.l }
    let (el, _, pid) = try resolve(id)
    var reader = Reader()
    guard let n = reader.read(el) else { throw Fail("can't read \(id)") }
    if reader.busy { throw Fail("could not read all of it (the app may be busy)") }
    try checkStillThere(el, pid)
    let r = shortRole(n)
    if r == "password" { throw Fail("\(id) is a password field; it can't be read") }
    var parts = [rawLabel(n, r)]
    if let v = n.value, !v.isEmpty, v != parts[0] { parts.append(v) }
    var texts: [String] = []
    func walk(_ x: Node) {
        let xr = shortRole(x)
        if xr == "text" || xr == "heading" {
            let t = rawLabel(x, xr)
            if !t.isEmpty { texts.append(t) }
        }
        x.kids.forEach(walk)
    }
    n.kids.forEach(walk)
    return (parts + texts).filter { !$0.isEmpty }.joined(separator: "\n")
}

func findAppURL(_ name: String, prefix: Bool = true) -> URL? {
    guard !name.isEmpty else { return nil }
    if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return u }
    let fm = FileManager.default
    let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
    let q = plainName(name)
    guard !q.isEmpty else { return nil }
    var starts: [URL] = []
    for d in dirs {
        for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where f.hasSuffix(".app") {
            let url = URL(fileURLWithPath: d).appendingPathComponent(f)
            // The file's name, and the one people see (translated, or spaced differently).
            let names = [plainName(String(f.dropLast(4))), plainName(fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))]
            if names.contains(q) { return url }
            if names.contains(where: { $0.hasPrefix(q) }) { starts.append(url) }
        }
    }
    return prefix && starts.count == 1 ? starts[0] : nil
}

/// Run a helper, but never hang on it (osascript waits for minutes on a stuck app or a permission prompt).
private func run(_ path: String, _ args: [String], limit: Double) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return }
    let end = Date().addingTimeInterval(limit)
    while p.isRunning, Date() < end { usleep(20_000) }
    if p.isRunning { p.terminate() }
}

/// open --own-screen
var ownScreenArg = false
/// open … --profile <name>: a Chrome of our own, with its own windows, tabs and sign-ins.
var profileArg: String? = nil

private func profileDir(_ name: String) throws -> String {
    guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { throw Fail("a profile name is letters, numbers, - and _") }
    let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cute-desktop/profiles/\(name)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return d.path
}

/// The main process of the Chrome using that profile.
private func profilePid(_ dir: String) -> pid_t? {
    for a in NSWorkspace.shared.runningApplications where isChromium(a.processIdentifier) {
        var mib = [CTL_KERN, KERN_PROCARGS2, a.processIdentifier], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { continue }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { continue }
        if buf[..<size].split(separator: 0).contains(where: { String(decoding: $0, as: UTF8.self) == "--user-data-dir=" + dir }) { return a.processIdentifier }
    }
    return nil
}

func open(_ what: String) throws -> String {
    func chromium(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path + "/Contents/Frameworks/Google Chrome Framework.framework") || u.lastPathComponent.contains("Chromium") || u.lastPathComponent.contains("Brave") || u.lastPathComponent.contains("Edge") }
    var pid: pid_t = 0
    var launched = false, page = false
    let expanded = (what as NSString).expandingTildeInPath
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = !strictBackground
    let sem = DispatchSemaphore(value: 0)
    let opened = Box<NSRunningApplication>()
    let done: (NSRunningApplication?, Error?) -> Void = { a, _ in opened.value = a; sem.signal() }
    let schemes = ["x-apple.systempreferences", "mailto", "tel", "sms", "facetime", "maps", "music", "spotify", "zoommtg", "slack"]
    let userFront = frontPid()
    let area = ownScreenArg ? try ensureOwnScreen() : nil
    var url: URL? = nil
    if what.hasPrefix("/") || what.hasPrefix("~") {
        guard FileManager.default.fileExists(atPath: expanded) else { throw Fail("no file at \(quote(what))") }
        url = URL(fileURLWithPath: expanded)
    } else if !what.contains(" "), let u = URL(string: what), let scheme = u.scheme, scheme.count > 2,
              what.contains("://") || schemes.contains(scheme.lowercased()) {
        url = u
        page = true
    }
    if let profileArg {
        let dir = try profileDir(profileArg)
        guard let chrome = findAppURL("Google Chrome") ?? findAppURL("Chromium") else { throw Fail("--profile needs Google Chrome") }
        guard url != nil || what.lowercased().contains("chrom") else { throw Fail("--profile works with a url or \"Google Chrome\"") }
        let had = profilePid(dir)
        var args = ["--user-data-dir=" + dir, "--no-first-run", "--no-default-browser-check"]
        if let a = area { args += ["--window-position=\(Int(a.minX) + 20),\(Int(a.minY) + 40)", "--window-size=1300,820"] }
        if let url { args.append(url.absoluteString) }
        sent = true
        if had == nil || url != nil { run("/usr/bin/open", (strictBackground ? ["-g"] : []) + ["-n", "-a", chrome.path, "--args"] + args, limit: 15) }
        launched = true
        for _ in 0..<100 {
            if let p = profilePid(dir) { pid = p; break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard pid > 0 else { throw Fail("Chrome didn't start") }
    } else if let url {
        if let with = openWith {
            guard let appURL = findRunning(with)?.bundleURL ?? findAppURL(with) else { throw Fail("no app named \(quote(with))") }
            sent = true
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: cfg, completionHandler: done)
        } else {
            sent = true
            NSWorkspace.shared.open(url, configuration: cfg, completionHandler: done)
        }
        _ = sem.wait(timeout: .now() + 15)
        guard let a = opened.value else { throw Fail("could not open \(quote(what)) (no app took it)") }
        pid = a.processIdentifier
        usleep(300_000)
    } else if let running = findRunning(what, exact: true) ?? (findAppURL(what, prefix: false) == nil ? findRunning(what) : nil) {
        pid = running.processIdentifier
        if ownScreenArg { throw Fail("\(appName(running)) is already open, and its windows may be the user's. Open a new window in it, then: screen take") }
        if !strictBackground { bringToFront(pid) }
        if try windowsOf(appElement(pid)).isEmpty, let url = running.bundleURL {
            // Re-opening an app with no windows usually makes it show one.
            NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        }
    } else {
        guard let url = findAppURL(what) else { throw Fail("no app named \(quote(what)) (or several start with that)") }
        // /usr/bin/open launches like a Dock click; some apps (Shortcuts) show no window when
        // launched through NSWorkspace from a background CLI.
        sent = true
        run("/usr/bin/open", (strictBackground ? ["-g"] : []) + ["-a", url.path]
            // Chrome can open right there, so nothing flashes up on the user's screen.
            + (area.map { a in chromium(url) ? ["--args", "--window-position=\(Int(a.minX) + 20),\(Int(a.minY) + 40)", "--window-size=1300,820"] : [] } ?? []), limit: 15)
        launched = true
        let bundleID = Bundle(url: url)?.bundleIdentifier
        var found: NSRunningApplication? = nil
        for _ in 0..<100 {
            found = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == url.standardizedFileURL || ($0.bundleIdentifier != nil && $0.bundleIdentifier == bundleID) }
            if found != nil { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))   // the list only refreshes on the run loop
        }
        guard let app = found else { throw Fail("could not open \(quote(what))") }
        pid = app.processIdentifier
    }
    let app = appElement(pid)
    // Some apps (Chrome, twice) put themselves in front when they start: hand focus straight back.
    var handBacks = strictBackground && userFront != nil && userFront != pid ? 3 : 0
    let guardEnd = Date().addingTimeInterval(launched ? 3 : 0)
    func keepFocus() {
        if handBacks > 0, frontPid() == pid, let userFront { handBacks -= 1; bringToFront(userFront) }
    }
    for i in 0..<40 where windowOf(app) == nil {
        keepFocus()
        // No window yet: send "reopen" (what a Dock click does).
        if i == 10, let bid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
           NSRunningApplication(processIdentifier: pid)?.bundleURL?.pathExtension == "app" {
            run("/usr/bin/osascript", ["-e", "tell application id \"\(bid)\" to reopen"]
                + (strictBackground ? [] : ["-e", "tell application id \"\(bid)\" to activate"]), limit: 3)
        }
        for _ in 0..<10 { keepFocus(); usleep(15_000) }
    }
    if let area, let w = windowOf(app), let f = frameOf(w), !area.contains(CGPoint(x: f.midX, y: f.midY)), !place(w, on: area) {
        throw Fail("opened, but its window couldn't be moved to our own screen")
    }
    while handBacks > 0, Date() < guardEnd { keepFocus(); usleep(15_000) }
    // Tables that are still loading (Activity Monitor samples first): wait for rows, longer after a launch.
    func emptyTable() -> Bool {
        guard let win = windowOf(app) else { return false }
        var r = Reader()
        guard let tree = r.read(win) else { return false }
        var empty = false
        func walk(_ n: Node) {
            if ["AXTable", "AXOutline"].contains(n.role), !n.kids.contains(where: { $0.role == "AXRow" }) { empty = true }
            if !empty { n.kids.forEach(walk) }
        }
        walk(tree)
        return empty
    }
    for _ in 0..<(launched ? 14 : 2) {
        guard emptyTable() else { break }   // each check reads the whole window
        usleep(300_000)
    }
    var st = loadState()
    st.pid = pid; st.screen = ""; st.refs = [:]; st.next = 1; st.wid = 0; st.pinned = nil
    saveState(st)
    pinnedWid = nil
    let name = NSRunningApplication(processIdentifier: pid).map(appName) ?? what
    if quietSettle || launched || page { _ = try? snapshot(pid, patient: true) }
    // Apps often fill their window after it appears (tables, web views): wait for it to settle.
    let out = try settle(pid, "opened \(name)" + (strictBackground && frontPid() != pid ? " in the background" : ""), before: nil,
                         still: page || launched ? 0.6 : 0.2)
    return out
}

/// screen on | off | take | give: the invisible screen, and moving the current window to it and back.
func screenCommand(_ what: String, pid: @autoclosure () throws -> pid_t) throws -> String {
    switch what {
    case "on":
        let r = try ensureOwnScreen()
        return "our own screen is on (\(Int(r.width))x\(Int(r.height)) at \(Int(r.minX)),\(Int(r.minY))); it goes away after 10 minutes without windows"
    case "off": return stopOwnScreen()
    case "take", "give":
        let p = try pid()
        guard let w = try workingWindow(p) else { throw Fail("no window to move") }
        if what == "take", frontPid() == p, windowId(focusedWindow(appElement(p))) == windowId(w) { throw Fail("the user has that window in front; it stays where it is") }
        let area = what == "take" ? try ensureOwnScreen() : CGDisplayBounds(CGMainDisplayID())
        guard place(w, on: area) else { throw Fail("the window wouldn't move") }
        pinnedWid = windowId(w)
        return "done: moved the window to \(what == "take" ? "our own" : "the user's") screen\n" + commit(try snapshot(p, window: w))
    default: throw Fail("usage: screen on | off | take | give")
    }
}

func apps() -> String {
    let front = frontPid()
    return regularApps().compactMap { a in
        let n = appName(a); guard !n.isEmpty else { return nil }
        return a.processIdentifier == front ? "\(n) (front)" : n
    }.joined(separator: "\n")
}

func quit(_ name: String) throws -> String {
    guard let a = findRunning(name, exact: true) else {
        if findAppURL(name, prefix: false) != nil { return "done: \(name) isn't running" }   // already how they want it
        throw Fail("no running app is called exactly \(quote(name))")
    }
    let pid = a.processIdentifier
    sent = true
    a.terminate()
    for _ in 0..<30 { if a.isTerminated || kill(pid, 0) != 0 { return "done: quit \(appName(a))" }; usleep(100_000) }
    // Still running usually means it asked something (unsaved changes): show that.
    outcome = .unsure
    return "unsure: asked \(appName(a)) to quit, but it's still open; it may be asking something\n" + (try look(pid: pid))
}
