// cute-desktop: fast, compact computer use for small models.
// Reads the macOS accessibility tree and prints one short line per useful element.
import AppKit
import ApplicationServices

// MARK: - small helpers

struct Fail: Error { let msg: String; init(_ m: String) { msg = m } }

func attr(_ el: AXUIElement, _ a: String) -> AnyObject? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, a as CFString, &v) == .success ? v : nil
}

func attrs(_ el: AXUIElement, _ names: [String]) -> [AnyObject?] {
    var out: CFArray?
    let err = AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
    guard err == .success, let arr = out as? [AnyObject], arr.count == names.count else { return names.map { attr(el, $0) } }
    return arr.map { v in
        if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError { return nil }
        if v is NSNull { return nil }
        return v
    }
}

func str(_ v: AnyObject?) -> String? {
    guard let v else { return nil }
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return n.stringValue }
    if let u = v as? URL { return u.absoluteString }
    return nil
}

func axPoint(_ v: AnyObject?) -> CGPoint? {
    guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var p = CGPoint.zero
    return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
}

func axSize(_ v: AnyObject?) -> CGSize? {
    guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var s = CGSize.zero
    return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
}

func clip(_ s: String, _ n: Int) -> String {
    let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    return t.count <= n ? t : String(t.prefix(n - 1)) + "…"
}

func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "'") + "\"" }

func children(_ el: AXUIElement, role: String, kids: AnyObject?) -> [AXUIElement] {
    if role == "AXTable" || role == "AXOutline" || role == "AXList" {
        // Column headers (to sort, and to know what each value is) followed by the visible rows.
        let header = attr(el, "AXHeader").map { [$0 as! AXUIElement] } ?? []
        if let rows = attr(el, "AXVisibleRows") as? [AXUIElement], !rows.isEmpty { return header + rows }
        // Some tables (Activity Monitor) only fill in their rows once the full row list is asked for.
        if let all = attr(el, "AXRows") as? [AXUIElement], !all.isEmpty {
            if let rows = attr(el, "AXVisibleRows") as? [AXUIElement], !rows.isEmpty { return header + rows }
            return header + all   // off-screen rows get dropped by the reader
        }
    }
    return (kids as? [AXUIElement]) ?? []
}

// MARK: - reading the tree

final class Node {
    let el: AXUIElement
    let path: [Int]
    var role = "", sub = "", title = "", desc = "", value: String? = nil, placeholder = ""
    var frame: CGRect? = nil
    var enabled = true, selected = false
    var kids: [Node] = []
    init(_ el: AXUIElement, _ path: [Int]) { self.el = el; self.path = path }
}

let ATTRS = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue", "AXChildren",
             "AXPosition", "AXSize", "AXEnabled", "AXSelected", "AXPlaceholderValue"]

struct Reader {
    var count = 0
    let limit = 5000
    var clipRect: CGRect? = nil

    mutating func read(_ el: AXUIElement, _ path: [Int] = [], depth: Int = 0) -> Node? {
        count += 1
        if count > limit { return nil }
        let v = attrs(el, ATTRS)
        let n = Node(el, path)
        n.role = str(v[0]) ?? ""
        n.sub = str(v[1]) ?? ""
        n.title = str(v[2]) ?? ""
        n.desc = str(v[3]) ?? ""
        n.value = str(v[4])
        if let p = axPoint(v[6]), let s = axSize(v[7]) { n.frame = CGRect(origin: p, size: s) }
        n.enabled = (v[8] as? Bool) ?? true
        n.selected = (v[9] as? Bool) ?? false
        n.placeholder = str(v[10]) ?? ""
        if depth == 0, let f = n.frame { clipRect = f }
        // Closed menus (Zed keeps ~100 in its window) have no size on screen; open ones do.
        if depth > 0, n.role == "AXMenu", (n.frame?.width ?? 0) < 1 || (n.frame?.height ?? 0) < 1 { return nil }
        if depth > 0, let c = clipRect, let f = n.frame, f.width > 0, f.height > 0, !f.intersects(c) { return nil }
        if depth < 60 {
            for (i, c) in children(el, role: n.role, kids: v[5]).enumerated() {
                if let k = read(c, path + [i], depth: depth + 1) { n.kids.append(k) }
            }
        }
        return n
    }
}

// MARK: - turning nodes into short lines

let SKIP_ROLES: Set<String> = ["AXScrollBar", "AXSplitter", "AXValueIndicator", "AXGrowArea", "AXMatte", "AXRuler",
                               "AXRulerMarker", "AXLayoutItem", "AXBusyIndicator"]
let SKIP_SUBROLES: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]

func shortRole(_ n: Node) -> String {
    switch n.sub {
    case "AXSwitch": return "switch"
    case "AXSearchField": return "search"
    case "AXSecureTextField": return "password"
    case "AXTabButton": return "tab"
    case "AXToggle": return "toggle"
    default: break
    }
    switch n.role {
    case "AXButton": return "button"
    case "AXStaticText": return "text"
    case "AXTextField": return "field"
    case "AXTextArea": return "textarea"
    case "AXCheckBox": return "checkbox"
    case "AXRadioButton": return "radio"
    case "AXPopUpButton": return "popup"
    case "AXMenuButton": return "menubutton"
    case "AXComboBox": return "combobox"
    case "AXLink": return "link"
    case "AXRow": return "row"
    case "AXCell": return "cell"
    case "AXImage": return "image"
    case "AXSlider": return "slider"
    case "AXIncrementor": return "stepper"
    case "AXDisclosureTriangle": return "disclosure"
    case "AXTabGroup": return "tabs"
    case "AXToolbar": return "toolbar"
    case "AXScrollArea": return "scroll"
    case "AXWebArea": return "web"
    case "AXHeading": return "heading"
    case "AXWindow": return "window"
    case "AXSheet": return "sheet"
    case "AXPopover": return "popover"
    case "AXMenu": return "menu"
    case "AXMenuItem": return "menuitem"
    case "AXOutline": return "outline"
    case "AXTable": return "table"
    case "AXList": return "list"
    case "AXGroup": return "group"
    case "AXSplitGroup": return "split"
    case "AXRadioGroup": return "segments"
    case "AXDateField": return "date"
    case "AXColorWell": return "color"
    default: return n.role.hasPrefix("AX") ? String(n.role.dropFirst(2)).lowercased() : n.role.lowercased()
    }
}

let INTERACTIVE: Set<String> = ["button", "field", "textarea", "search", "password", "checkbox", "switch", "toggle",
                                "radio", "tab", "popup", "menubutton", "combobox", "link", "row", "slider", "stepper",
                                "disclosure", "menuitem", "date", "color"]
let ALWAYS_CONTAINERS: Set<String> = ["window", "sheet", "popover", "web", "table", "outline", "list", "toolbar", "tabs", "menu"]
let LABELED_CONTAINERS: Set<String> = ["group", "scroll", "split", "segments", "cell"]
let VALUE_ROLES: Set<String> = ["field", "textarea", "search", "combobox", "popup", "date", "menubutton"]
let ONOFF_ROLES: Set<String> = ["checkbox", "switch", "toggle", "radio", "disclosure"]

func hasPress(_ el: AXUIElement) -> Bool {
    var names: CFArray?
    guard AXUIElementCopyActionNames(el, &names) == .success, let a = names as? [String] else { return false }
    return a.contains("AXPress")
}

/// Strip invisible marks and VoiceOver-style spelled-out digits ("+ 9 1,7 4 0" -> "+9174 0").
func tidyLabel(_ s: String) -> String {
    var t = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.properties.generalCategory != .format && $0 != "\u{FFFC}" }))
    t = t.replacingOccurrences(of: "  ", with: " ")
    if t.range(of: #"\d[ ,]\d[ ,]\d"#, options: .regularExpression) != nil {
        t = t.replacingOccurrences(of: #"(?<=\d)[ ,](?=\d)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\+ (?=\d)"#, with: "+", options: .regularExpression)
    }
    return t
}

func baseLabel(_ n: Node, _ r: String) -> String { tidyLabel(rawLabel(n, r)) }

func rawLabel(_ n: Node, _ r: String) -> String {
    if r == "text" || r == "heading" {
        let v = n.value ?? ""
        return !v.isEmpty ? v : (!n.title.isEmpty ? n.title : n.desc)
    }
    if !n.title.isEmpty { return n.title }
    if !n.desc.isEmpty { return n.desc }
    if VALUE_ROLES.contains(r) || r == "password" { return n.placeholder }
    return ""
}

func descendantText(_ n: Node, limit: Int = 90) -> String {
    var parts: [String] = []
    var total = 0
    func walk(_ x: Node) {
        if total > limit { return }
        let r = shortRole(x)
        if (r == "field" || r == "cell"), let v = x.value, !v.isEmpty {
            let t = tidyLabel(v).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, parts.last != t { parts.append(t); total += t.count + 3 }
            return
        }
        if r == "text" || r == "heading" || (r == "image" && !x.desc.isEmpty) || ((r == "field" || r == "cell") && !(x.value ?? "").isEmpty) {
            let t = baseLabel(x, r).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, parts.last != t { parts.append(t); total += t.count + 3 }
        }
        for k in x.kids { walk(k) }
    }
    for k in n.kids { walk(k) }
    return parts.joined(separator: " · ")
}

final class Item {
    let node: Node
    let role: String
    let label: String
    let needsId: Bool
    var kids: [Item] = []
    var id = 0
    var collapsed = 0
    var interactive = false
    var selected = false
    var hint = ""
    init(_ n: Node, _ r: String, _ l: String, _ needsId: Bool) { node = n; role = r; label = l; self.needsId = needsId }
    var size: Int { 1 + (collapsed > 0 ? 0 : kids.reduce(0) { $0 + $1.size }) }
}

func isText(_ it: Item) -> Bool { it.role == "text" || it.role == "heading" }

/// Remove text lines (they were folded into a parent's label); keep interactive things inside.
func dropTexts(_ items: [Item]) -> [Item] {
    items.flatMap { it -> [Item] in
        if isText(it) { return [] }
        it.kids = dropTexts(it.kids)
        if !INTERACTIVE.contains(it.role) && !it.interactive && it.kids.isEmpty { return [] }
        return [it]
    }
}

func build(_ n: Node) -> [Item] {
    if SKIP_ROLES.contains(n.role) || SKIP_SUBROLES.contains(n.sub) { return [] }
    let r = shortRole(n)
    var label = baseLabel(n, r)
    if r == "text" || r == "heading" {
        let t = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let inner = n.kids.flatMap { build($0) }.filter { !isText($0) }
        return (t.isEmpty ? [] : [Item(n, r, t, t.count > 120)]) + inner
    }
    var kids: [Item] = []
    for c in n.kids { kids += build(c) }
    var interactive = INTERACTIVE.contains(r)
    // A pressable group/cell/image counts only if nothing inside it is already clickable (a card, an icon).
    if !interactive, ["image", "cell", "group"].contains(r), !kids.contains(where: { $0.interactive || hasInteractive($0) }),
       hasPress(n.el) {
        interactive = true
    }
    if label.isEmpty, interactive || r == "row" {
        label = descendantText(n, limit: r == "row" ? 140 : 90)
        // A table row's cells are now in its label: drop the cell text and read-only cell fields.
        if !label.isEmpty { kids = dropTexts(kids).filter { !(r == "row" && $0.role == "field") } }
    }
    if label.isEmpty, interactive {
        if let h = str(attr(n.el, "AXHelp")), !h.isEmpty { label = tidyLabel(h) }
        else if let te = attr(n.el, "AXTitleUIElement") {
            let e = te as! AXUIElement
            label = tidyLabel(str(attr(e, "AXValue")) ?? str(attr(e, "AXTitle")) ?? "")
        }
    }
    // A clickable wrapper with no name at all can't be told apart from its neighbours: skip it.
    if interactive, label.isEmpty, ["image", "cell", "group"].contains(r) { interactive = false }
    let show = interactive || ALWAYS_CONTAINERS.contains(r) && !kids.isEmpty
        || LABELED_CONTAINERS.contains(r) && !label.isEmpty && !kids.isEmpty
    if !show { return kids }
    let it = Item(n, r, label, true)
    it.interactive = interactive
    // Drop children that only repeat this element's label; unwrap same-label wrappers.
    let value = n.value.map(tidyLabel) ?? ""
    it.kids = kids.flatMap { k -> [Item] in
        if isText(k), k.label == label || (!value.isEmpty && k.label == value) { return [] }
        if k.label == label, !k.interactive || interactive { return k.kids }
        return [k]
    }
    // A nameless row/cell around one control is just that control (keep the row's selection).
    if label.isEmpty, !VALUE_ROLES.contains(r) {
        if it.kids.isEmpty, ["row", "cell", "group", "image"].contains(r) { return [] }
        if it.kids.count == 1, it.kids[0].interactive {
            if n.selected { it.kids[0].selected = true }
            return it.kids
        }
    }
    disambiguate(&it.kids)
    // A plain wrapper with one child adds nothing.
    if !interactive, it.kids.count == 1, !ALWAYS_CONTAINERS.contains(r) || it.kids[0].role == r { return it.kids }
    return [it]
}

/// Buttons that share a name ("Show Detail") get the text just before them as a hint.
func disambiguate(_ kids: inout [Item]) {
    var counts: [String: Int] = [:]
    for k in kids where k.interactive && !k.label.isEmpty { counts[k.label, default: 0] += 1 }
    var absorbed = Set<Int>()
    for (i, k) in kids.enumerated() where k.interactive && (counts[k.label] ?? 0) > 1 && i > 0 {
        let prev = kids[i - 1]
        if isText(prev) { k.hint = prev.label; absorbed.insert(i - 1) }
    }
    kids = kids.enumerated().filter { !absorbed.contains($0.offset) }.map { $0.element }
}

func hasInteractive(_ it: Item) -> Bool { it.kids.contains { $0.interactive || hasInteractive($0) } }

func line(_ it: Item, depth: Int) -> String {
    let pad = String(repeating: "  ", count: depth)
    if it.role == "text" || it.role == "heading" {
        let t = quote(clip(it.label, 120))
        let head = it.role == "heading" ? "heading " : ""
        return pad + (it.id > 0 ? "\(it.id) \(head)" : head) + t
    }
    var s = pad + "\(it.id) \(it.role)"
    if !it.label.isEmpty { s += " " + quote(clip(it.label, 80)) }
    if !it.hint.isEmpty { s += " (" + clip(it.hint, 50) + ")" }
    let n = it.node
    if VALUE_ROLES.contains(it.role), let v = n.value.map(tidyLabel), !v.isEmpty, v != it.label { s += " = " + quote(clip(v, 60)) }
    if ["slider", "stepper"].contains(it.role) {
        let mm = attrs(n.el, ["AXValue", "AXMinValue", "AXMaxValue"]).map { ($0 as? NSNumber)?.doubleValue }
        func f(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(format: "%.2f", d) }
        if let v = mm[0] { s += " = " + f(v) }
        if let lo = mm[1], let hi = mm[2] { s += " (\(f(lo))–\(f(hi)))" }
    }
    var st: [String] = []
    if ONOFF_ROLES.contains(it.role), n.value == "1" { st.append("on") }
    if n.selected || it.selected { st.append("selected") }
    if !n.enabled { st.append("disabled") }
    if !st.isEmpty { s += " [" + st.joined(separator: ",") + "]" }
    if it.collapsed > 0 { s += " …+\(it.collapsed)" }
    return s
}

func collapse(_ roots: [Item], budget: Int) {
    var total = roots.reduce(0) { $0 + $1.size }
    while total > budget {
        var best: Item? = nil
        var bestSize = 1
        func scan(_ it: Item, _ depth: Int) {
            if it.collapsed > 0 { return }
            let sz = it.size
            if depth > 0 || roots.count > 1, !it.kids.isEmpty, sz > bestSize { best = it; bestSize = sz }
            for k in it.kids { scan(k, depth + 1) }
        }
        for r in roots { scan(r, 0) }
        guard let b = best else { break }
        // collapse the biggest subtree's deepest big child first so the outline keeps its structure
        var target = b
        while let big = target.kids.filter({ !$0.kids.isEmpty && $0.collapsed == 0 }).max(by: { $0.size < $1.size }),
              total - (big.size - 1) <= budget - 0, big.size > 1 {
            target = big
        }
        let before = target.size
        target.collapsed = target.kids.reduce(0) { $0 + $1.size }
        total -= before - 1
    }
}

// MARK: - state between calls

struct Ref: Codable {
    let p: [Int]; let r: String; let l: String
    var pid: Int32? = nil      // owner, when it isn't the current app (menu bar items)
    var root: String? = nil    // "extras" = the right side of the menu bar, "ocr" = text read from a screenshot
    var f: [Double]? = nil     // screen frame (x, y, w, h) for ocr items, which have no accessibility element
}
struct State: Codable {
    var pid: Int32 = 0
    var app = ""
    var window = ""
    var next = 1
    var refs: [String: Ref] = [:]
    var screen = ""
    var front: Int32? = nil   // the app in front when the last command ended
}

/// Remember which app the user had in front, to notice when they switch apps between commands.
func rememberFront() {
    guard let f = frontPid() else { return }
    var st = loadState(); st.front = f; saveState(st)
}

/// CUTE_DESKTOP_STATE lets parallel callers (batch runs, the voice agent) keep separate element ids.
/// CUTE_DESKTOP_WORKER names a parallel worker: it gets its own state file and its own cursor.
let workerName = ProcessInfo.processInfo.environment["CUTE_DESKTOP_WORKER"] ?? ""
let stateURL = ProcessInfo.processInfo.environment["CUTE_DESKTOP_STATE"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        workerName.isEmpty ? ".cute-desktop/state.json" : ".cute-desktop/state-\(workerName).json")

func loadState() -> State {
    guard let d = try? Data(contentsOf: stateURL), let s = try? JSONDecoder().decode(State.self, from: d) else { return State() }
    return s
}

func saveState(_ s: State) {
    try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(s).write(to: stateURL)
}

// MARK: - apps and windows

func regularApps() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
}

/// App names can carry invisible marks (WhatsApp's is "\u{200E}WhatsApp").
func appName(_ a: NSRunningApplication) -> String {
    String(String.UnicodeScalarView((a.localizedName ?? "").unicodeScalars.filter { $0.properties.generalCategory != .format }))
}

func findRunning(_ name: String) -> NSRunningApplication? {
    let q = name.lowercased()
    let apps = regularApps()
    let all = NSWorkspace.shared.runningApplications
    return apps.first { appName($0).lowercased() == q || $0.bundleIdentifier?.lowercased() == q }
        ?? apps.first { appName($0).lowercased().hasPrefix(q) }
        // Background/agent apps (Control Center, menu bar apps) — but only real .app bundles: helpers like
        // ShortcutsViewService.xpc share their app's display name and can't be "opened".
        ?? all.first { ($0.bundleURL?.pathExtension == "app") && (appName($0).lowercased() == q || $0.bundleIdentifier?.lowercased() == q) }
}

func appElement(_ pid: pid_t) -> AXUIElement {
    let a = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(a, 1.5)
    AXUIElementSetAttributeValue(a, "AXManualAccessibility" as CFString, kCFBooleanTrue) // Electron/Chromium
    return a
}

func windowOf(_ app: AXUIElement, title: String? = nil) -> AXUIElement? {
    let wins = (attr(app, "AXWindows") as? [AXUIElement]) ?? []
    if let title, !title.isEmpty, let w = wins.first(where: { str(attr($0, "AXTitle")) == title }) { return w }
    if let w = attr(app, "AXFocusedWindow") { return (w as! AXUIElement) }
    if let w = attr(app, "AXMainWindow") { return (w as! AXUIElement) }
    return wins.first
}

/// The app commands act on: --app, else the app from the last call, else the frontmost app.
func targetPid(_ appName: String?) throws -> pid_t {
    if let appName {
        guard let a = findRunning(appName) else { throw Fail("app \(quote(appName)) is not running; use: open \(appName)") }
        return a.processIdentifier
    }
    let st = loadState()
    // The user switched apps since our last command ("do this here"): follow them.
    if let f = frontPid(), let was = st.front, f != was, f != st.pid { return f }
    if st.pid > 0, NSRunningApplication(processIdentifier: st.pid) != nil { return st.pid }
    guard let f = frontPid() else { throw Fail("no frontmost app") }
    return f
}

// MARK: - commands

var budget = 150
var lastFrames: [Int: CGRect] = [:]   // screen frames of the ids from the last look (for `see`)

func isElectron(_ pid: pid_t) -> Bool {
    guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return false }
    return FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
}

func look(pid: pid_t, rootId: Int? = nil) throws -> String {
    let app = appElement(pid)
    let name = NSRunningApplication(processIdentifier: pid).map(appName) ?? "?"
    var st = loadState()
    let sameApp = st.pid == pid
    guard let win = windowOf(app, title: rootId != nil && sameApp ? st.window : nil) else {
        st.pid = pid; st.app = name; st.refs = [:]; st.next = 1; saveState(st)
        return "app \(quote(name)) has no open window"
    }
    var reader = Reader()
    guard var tree = reader.read(win) else { throw Fail("could not read the window") }
    // Electron apps build their tree only after AXManualAccessibility is set: the first read is
    // nearly empty. Give them a moment and read again.
    func size(_ n: Node) -> Int { 1 + n.kids.reduce(0) { $0 + size($1) } }
    if rootId == nil, isElectron(pid) {
        for _ in 0..<3 where size(tree) < 12 {
            usleep(350_000)
            var r = Reader()
            if let t = r.read(win) { tree = t }
        }
    }
    var root = tree
    var basePath: [Int] = []
    if let rootId {
        guard sameApp, let ref = st.refs[String(rootId)] else { throw Fail("no element \(rootId); run look") }
        var n: Node? = tree
        for i in ref.p { n = n?.kids.first { $0.path.last == i } }
        guard let found = n else { throw Fail("element \(rootId) is gone; run look") }
        root = found
        basePath = ref.p
    }
    _ = basePath
    var items = build(root)
    if rootId == nil, items.count == 1, items[0].role == "window" { items = [items[0]] }
    collapse(items, budget: budget)
    if rootId == nil { st.refs = [:]; st.next = 1; lastFrames = [:] }
    st.pid = pid; st.app = name; st.window = str(attr(win, "AXTitle")) ?? ""  // raw title, used to find the window again
    var out: [String] = rootId == nil ? ["app \(quote(name))"] : []
    func emit(_ it: Item, _ d: Int) {
        if it.needsId {
            it.id = st.next; st.next += 1
            st.refs[String(it.id)] = Ref(p: it.node.path, r: it.node.role, l: it.label)
            if let f = it.node.frame { lastFrames[it.id] = f }
        }
        out.append(line(it, depth: d))
        if it.collapsed == 0 { for k in it.kids { emit(k, d + 1) } }
    }
    for it in items { emit(it, 0) }
    // Apps drawn with the GPU (Zed, games) expose almost nothing: point the agent at OCR.
    if rootId == nil, out.count <= 4 {
        out.append("(this window shows little to accessibility; try: cute-desktop ocr)")
    }
    let text = out.joined(separator: "\n")
    if rootId == nil { st.screen = text }
    saveState(st)
    return text
}

/// Status items of one app's extras bar, flattening wrapper groups (MenuBarAgent wraps each in a group).
func extras(_ app: AXUIElement) -> [(path: [Int], el: AXUIElement)] {
    guard let bar = attr(app, "AXExtrasMenuBar") else { return [] }
    var out: [(path: [Int], el: AXUIElement)] = []
    for (i, c) in ((attr(bar as! AXUIElement, "AXChildren") as? [AXUIElement]) ?? []).enumerated() {
        if str(attr(c, "AXRole")) == "AXGroup" {
            for (j, k) in ((attr(c, "AXChildren") as? [AXUIElement]) ?? []).enumerated() { out.append(([i, j], k)) }
        } else {
            out.append(([i], c))
        }
    }
    return out
}

/// The right side of the menu bar (Control Center, Wi-Fi, battery, app status items).
func lookMenubar() -> String {
    var st = loadState()
    st.refs = [:]; st.next = 1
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
            let v = attrs(it, ["AXTitle", "AXDescription", "AXHelp", "AXIdentifier", "AXValue"])
            var label = [v[0], v[1], v[2]].compactMap { str($0) }.map(tidyLabel).first { !$0.isEmpty } ?? ""
            if label.isEmpty { label = str(v[3]) ?? owner }
            let value = tidyLabel(str(v[4]) ?? "")   // battery 42%, volume 100%, the clock's time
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

/// Find the live element for an id from the last look.
func resolve(_ id: Int) throws -> (AXUIElement, Ref, pid_t) {
    let st = loadState()
    guard let ref = st.refs[String(id)] else { throw Fail("no element \(id); run look") }
    let (el, pid) = try resolveRef(ref, pid: st.pid, window: st.window, id: id)
    return (el, ref, pid)
}

/// Find the live element for a saved ref (also used by the overlay to follow moving elements).
func resolveRef(_ ref: Ref, pid statePid: pid_t, window: String, id: Int = 0) throws -> (AXUIElement, pid_t) {
    if ref.root == "extras", let owner = ref.pid {
        guard let hit = extras(appElement(owner)).first(where: { $0.path == ref.p }) else {
            throw Fail("menu bar item \(id) is gone; run look menubar")
        }
        return (hit.el, owner)
    }
    let app = appElement(statePid)
    guard let win = windowOf(app, title: window) else { throw Fail("window is gone; run look") }
    var el = win
    var role = str(attr(win, "AXRole")) ?? ""
    var ok = true
    for i in ref.p {
        let ch = children(el, role: role, kids: attr(el, "AXChildren"))
        guard i < ch.count else { ok = false; break }
        el = ch[i]
        role = str(attr(el, "AXRole")) ?? ""
    }
    // Same place and role, but also the same label: buttons that shift (Calculator's "AC" → "C")
    // would otherwise hand over a neighbour.
    func label(_ n: Node) -> String {
        var l = baseLabel(n, shortRole(n))
        if l.isEmpty { l = descendantText(n) }
        return l
    }
    var pathHit: AXUIElement? = nil
    if ok, role == ref.r {
        var r1 = Reader()
        if ref.l.isEmpty { return (el, statePid) }
        if let n = r1.read(el), label(n) == ref.l { return (el, statePid) }
        pathHit = el
    }
    // The tree moved: look for a unique element with the same role and label.
    var reader = Reader()
    if let tree = reader.read(win) {
        var hits: [Node] = []
        func walk(_ n: Node) {
            if n.role == ref.r {
                let r = shortRole(n)
                var l = baseLabel(n, r)
                if l.isEmpty { l = descendantText(n) }
                if l == ref.l { hits.append(n) }
            }
            n.kids.forEach(walk)
        }
        walk(tree)
        if hits.count == 1 { return (hits[0].el, statePid) }
    }
    // Labels some rows get from their cells don't always match exactly: keep the old place then.
    if let pathHit { return (pathHit, statePid) }
    throw Fail("element \(id) changed; run look")
}

func frameOf(_ el: AXUIElement) -> CGRect? {
    let v = attrs(el, ["AXPosition", "AXSize"])
    guard let p = axPoint(v[0]), let s = axSize(v[1]) else { return nil }
    return CGRect(origin: p, size: s)
}

/// Inside a chain (`… then …`), steps between the first and last keep the ids of the look the
/// chain was planned from: wait for the screen to settle, but don't renumber.
var quietSettle = false
var chainFirstStep = true

func settleThenLook(_ pid: pid_t, _ msg: String) throws -> String {
    if quietSettle {
        // A step inside a bigger action (type before its keys) asks for no wait at all.
        if ProcessInfo.processInfo.environment["CUTE_DESKTOP_MAX_WAIT_MS"] == "0" { return msg }
        let saved = loadState()
        var prev = try look(pid: pid), stable = 0
        let start = Date()
        while Date().timeIntervalSince(start) < 1.5 {
            usleep(50_000)
            let cur = try look(pid: pid)
            stable = cur == prev ? stable + 1 : 0
            prev = cur
            if stable >= 1 && Date().timeIntervalSince(start) > 0.08 { break }
        }
        var st = saved; st.screen = prev; saveState(st)
        return msg
    }
    usleep(UInt32((Double(ProcessInfo.processInfo.environment["CUTE_DESKTOP_SETTLE_MS"] ?? "") ?? 150) * 1000))
    let target = pid
    // Wait for the screen to change from before the action, then to hold still for ~400 ms.
    let env = ProcessInfo.processInfo.environment
    let maxWait = (Double(env["CUTE_DESKTOP_MAX_WAIT_MS"] ?? "") ?? 3000) / 1000
    let start = Date()
    let before = loadState().screen
    var prev = try look(pid: target)
    var stable = 0
    var changed = prev != before
    while Date().timeIntervalSince(start) < maxWait {
        usleep(200_000)
        let cur = try look(pid: target)
        if cur != before { changed = true }
        stable = cur == prev ? stable + 1 : 0
        prev = cur
        if stable >= 2 && (changed || Date().timeIntervalSince(start) > 1.0) { break }
    }
    // Say so when the action left the window exactly as it was: it may not have worked.
    if !changed && !before.isEmpty { return msg + "\nnote: nothing on screen changed after this; check it worked\n" + prev }
    return msg + "\n" + prev
}

var strictBackground = false
var pendingFocusRestore: pid_t? = nil   // give focus back if killed mid-action
var mouseIsDown: CGPoint? = nil         // release the button if killed mid-click

/// Stop cleanly on SIGTERM/SIGINT (the agent runner kills us when the user says "stop").
func installStopHandlers() {
    for sig in [SIGTERM, SIGINT] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: DispatchQueue.global(qos: .userInteractive))
        src.setEventHandler {
            if let pt = mouseIsDown {
                CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
            }
            if let p = pendingFocusRestore { bringToFront(p) }
            if guideActive { try? sendOverlay(OverlayCmd(op: "clear"), start: false) }
            exit(130)
        }
        src.resume()
        stopSources.append(src)
    }
}
var stopSources: [DispatchSourceSignal] = []

/// NSWorkspace.frontmostApplication goes stale in a CLI (it updates via the run loop); ask AX instead.
func frontPid() -> pid_t? {
    let sys = AXUIElementCreateSystemWide()
    guard let a = attr(sys, "AXFocusedApplication") else { return NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var pid: pid_t = 0
    return AXUIElementGetPid(a as! AXUIElement, &pid) == .success ? pid : nil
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
    if strictBackground { throw Fail("\(what) needs the app in front; run again without --bg") }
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

func center(_ el: AXUIElement) -> CGPoint? {
    guard let p = axPoint(attr(el, "AXPosition")), let s = axSize(attr(el, "AXSize")) else { return nil }
    return CGPoint(x: p.x + s.width / 2, y: p.y + s.height / 2)
}

func mouseClick(_ pt: CGPoint) {
    let src = CGEventSource(stateID: .hidSystemState)
    mouseIsDown = pt
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(30_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
    mouseIsDown = nil
}

/// Did the window change within a moment of an AXPress? (Doesn't renumber: the saved look is kept.)
func pressTookEffect(_ pid: pid_t, before: String) -> Bool {
    guard !before.isEmpty else { return true }
    let saved = loadState()
    defer { saveState(saved) }
    let start = Date()
    while Date().timeIntervalSince(start) < 0.6 {
        usleep(50_000)
        guard let cur = try? look(pid: pid) else { return true }
        if cur != before { return true }
    }
    return false
}

/// Last resort when clicking an element did nothing: its accessibility frame may be wrong, so find
/// its text on a screenshot and click that. Returns how it clicked, or nil if the text wasn't found.
func clickByText(_ el: AXUIElement, _ ref: Ref, _ pid: pid_t, near: CGPoint) throws -> String? {
    var label = ref.l
    var r1 = Reader()
    if label.isEmpty, let n = r1.read(el) { label = descendantText(n) }
    let first = label.split(separator: ",").first.map(String.init) ?? label   // "Flatmates, CU …" -> "Flatmates"
    var fields: [CGRect] = []
    if let win = windowOf(appElement(pid)) {
        var reader = Reader()
        if let tree = reader.read(win) {
            func walk(_ n: Node) { if ["AXTextField", "AXTextArea", "AXSearchField"].contains(n.role), let f = n.frame { fields.append(f) }; n.kids.forEach(walk) }
            walk(tree)
        }
    }
    guard let pt = ocrFind(first, pid: pid, near: near, avoid: fields) else { return nil }
    debug("clicking \(first) by its text at \(pt)")
    try withFocus(pid, "this click") { mouseClick(pt) }
    return "clicked (by its text)"
}

func click(_ id: Int) throws -> String {
    if let ref = loadState().refs[String(id)], ref.root == "ocr" { return try ocrClick(id, ref) }
    let (el, ref, pid) = try resolve(id)
    var names: CFArray?
    AXUIElementCopyActionNames(el, &names)
    let acts = (names as? [String]) ?? []
    var how = ""
    showAct("click", el)
    let before = loadState().screen
    if acts.contains("AXPress"), AXUIElementPerformAction(el, "AXPress" as CFString) == .success {
        how = "clicked"
        // Some apps (WhatsApp's chat and search lists) accept AXPress and do nothing: click it for real.
        if !pressTookEffect(pid, before: before), let pt = center(el) {
            debug("AXPress had no effect on \(id); mouse click")
            try withFocus(pid, "this click") { mouseClick(pt) }
            how = "mouse-clicked"
            if !pressTookEffect(pid, before: before) { how = try clickByText(el, ref, pid, near: pt) ?? how }
        }
    } else if ref.r == "AXRow" || ref.r == "AXCell",
              AXUIElementSetAttributeValue(el, "AXSelected" as CFString, kCFBooleanTrue) == .success {
        how = "selected"
    } else if let a = acts.first(where: { ["AXConfirm", "AXPick", "AXOpen"].contains($0) }),
              AXUIElementPerformAction(el, a as CFString) == .success {
        how = "clicked"
    } else if let pt = center(el) {
        try withFocus(pid, "this click") { mouseClick(pt) }
        how = "mouse-clicked"
        if !pressTookEffect(pid, before: before) { how = try clickByText(el, ref, pid, near: pt) ?? how }
    } else {
        throw Fail("can't click \(id)")
    }
    var target = pid
    if ref.root == "extras" {
        usleep(300_000)
        target = popupOwner(pid)
        var st = loadState(); st.pid = target; st.window = ""; saveState(st)
    }
    return try settleThenLook(target, "\(how) \(id) \(quote(clip(ref.l, 60)))")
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

/// Set a slider/stepper to a number, or a checkbox/switch to on/off.
func setValue(_ id: Int, _ raw: String) throws -> String {
    let (el, ref, pid) = try resolve(id)
    showAct("click", el)
    let role = ref.r
    if ["AXCheckBox", "AXRadioButton", "AXSwitch"].contains(role) || ["on", "off", "true", "false"].contains(raw.lowercased()) {
        let want = ["on", "true", "1", "yes"].contains(raw.lowercased())
        let cur = str(attr(el, "AXValue")) == "1"
        if cur != want { AXUIElementPerformAction(el, "AXPress" as CFString) }
        return try settleThenLook(pid, "set \(id) \(quote(clip(ref.l, 40))) \(want ? "on" : "off")")
    }
    guard let x = Double(raw.replacingOccurrences(of: "%", with: "")) else { throw Fail("set needs a number or on/off") }
    var target = x
    if raw.hasSuffix("%"),
       let lo = (attr(el, "AXMinValue") as? NSNumber)?.doubleValue, let hi = (attr(el, "AXMaxValue") as? NSNumber)?.doubleValue {
        target = lo + (hi - lo) * x / 100
    }
    let before = (attr(el, "AXValue") as? NSNumber)?.doubleValue
    guard AXUIElementSetAttributeValue(el, "AXValue" as CFString, NSNumber(value: target)) == .success else {
        throw Fail("can't set \(id); try click/key instead")
    }
    usleep(80_000)
    let after = (attr(el, "AXValue") as? NSNumber)?.doubleValue
    if after == nil || (after == before && abs((before ?? 0) - target) > 0.0001) {
        throw Fail("set \(id) had no effect (value is still \(after.map { String($0) } ?? "unknown")); try click/key instead")
    }
    return try settleThenLook(pid, "set \(id) \(quote(clip(ref.l, 40))) to \(raw)")
}

let KEYCODES: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
    "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
    "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36,
    "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
    ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
    "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100, "f9": 101, "f11": 103, "f10": 109, "f12": 111,
    "home": 115, "pageup": 116, "forwarddelete": 117, "f4": 118, "end": 119, "f2": 120, "pagedown": 121,
    "f1": 122, "left": 123, "right": 124, "down": 125, "up": 126,
]

/// Validate a combo like "cmd+shift+t" without pressing it.
@discardableResult func keyCode(_ combo: String) throws -> CGKeyCode {
    var key: CGKeyCode? = nil
    for part in combo.lowercased().split(separator: "+").map(String.init) {
        if ["cmd", "command", "shift", "alt", "opt", "option", "ctrl", "control", "fn"].contains(part) { continue }
        guard let k = KEYCODES[part] else { throw Fail("unknown key \(quote(part))") }
        key = k
    }
    guard let key else { throw Fail("no key in \(quote(combo))") }
    return key
}

func sendKey(_ combo: String, pid: pid_t, hid: Bool = false) throws {
    var flags: CGEventFlags = []
    var key: CGKeyCode? = nil
    for part in combo.lowercased().split(separator: "+").map(String.init) {
        switch part {
        case "cmd", "command": flags.insert(.maskCommand)
        case "shift": flags.insert(.maskShift)
        case "alt", "opt", "option": flags.insert(.maskAlternate)
        case "ctrl", "control": flags.insert(.maskControl)
        case "fn": flags.insert(.maskSecondaryFn)
        default:
            guard let k = KEYCODES[part] else { throw Fail("unknown key \(quote(part))") }
            key = k
        }
    }
    guard let key else { throw Fail("no key in \(quote(combo))") }
    let src = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)
        e?.flags = flags
        if hid { e?.post(tap: .cghidEventTap) } else { e?.postToPid(pid) }
        usleep(8_000)
    }
}

func typeText(_ text: String, pid: pid_t, hid: Bool = false) {
    let src = CGEventSource(stateID: .hidSystemState)
    var chunk: [UniChar] = []
    func flush() {
        guard !chunk.isEmpty else { return }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
            e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            if hid { e?.post(tap: .cghidEventTap) } else { e?.postToPid(pid) }
        }
        usleep(6_000)
        chunk = []
    }
    for u in text.utf16 { chunk.append(u); if chunk.count >= 16 { flush() } }
    flush()
}

func type(_ id: Int?, _ text: String, then keys: [String] = []) throws -> String {
    guard !keys.isEmpty else { return try typeOnly(id, text) }
    // Type without the screen read, then press the keys, then read the settled screen once.
    let env = ProcessInfo.processInfo.environment
    setenv("CUTE_DESKTOP_MAX_WAIT_MS", "0", 1)
    _ = try typeOnly(id, text)
    if let v = env["CUTE_DESKTOP_MAX_WAIT_MS"] { setenv("CUTE_DESKTOP_MAX_WAIT_MS", v, 1) } else { unsetenv("CUTE_DESKTOP_MAX_WAIT_MS") }
    let pid = loadState().pid
    showAct("key", nil, keys.map(prettyKeys).joined(separator: "  "))
    func press() throws { for c in keys { try sendKey(c, pid: pid); usleep(25_000) } }
    if strictBackground { try press() } else { try withFocus(pid, "keys") { focusPause(120_000); try press(); afterKeysPause(80_000) } }
    return try settleThenLook(pid, "typed \(quote(clip(text, 40))) and pressed " + keys.joined(separator: " "))
}

func typeOnly(_ id: Int?, _ text: String) throws -> String {
    guard let id else {
        let pid = try targetPid(nil)
        showAct("type", nil, text)
        // Background apps (Calculator, Catalyst apps) drop keys: type with the app briefly in front.
        if strictBackground { typeText(text, pid: pid) }
        else { try withFocus(pid, "typing") { focusPause(150_000); typeText(text, pid: pid); afterKeysPause(100_000) } }
        return try settleThenLook(pid, "typed")
    }
    if let r = loadState().refs[String(id)], r.root == "ocr" {
        // OCR item: click it to focus, then type at the cursor.
        _ = try ocrClick(id, r)
        return try typeOnly(nil, text)
    }
    let (el, ref, pid) = try resolve(id)
    let done = "typed into \(id) \(quote(clip(ref.l, 40)))"
    showAct("type", el, text)
    func current() -> String { str(attr(el, "AXValue")) ?? "" }
    /// Web editors take a while to take in a long burst of keys: wait until the text has arrived or
    /// stopped changing, so a retry never lands on top of keys still coming in.
    func landed() -> Bool {
        let deadline = Date().addingTimeInterval(0.5 + Double(text.count) / 150)
        var last = current(), still = 0
        while Date() < deadline {
            if last.contains(text) { return true }
            usleep(80_000)
            let now = current()
            still = now == last ? still + 1 : 0
            last = now
            if still >= 3 { break }
        }
        return last.contains(text)
    }
    // Real keystrokes, so the app reacts (search filters, buttons enable): press/focus, select all, type.
    var names: CFArray?
    AXUIElementCopyActionNames(el, &names)
    let canPress = ((names as? [String]) ?? []).contains("AXPress")
    if canPress { AXUIElementPerformAction(el, "AXPress" as CFString) }
    AXUIElementSetAttributeValue(el, "AXFocused" as CFString, kCFBooleanTrue)
    usleep(60_000)
    try sendKey("cmd+a", pid: pid)
    typeText(text, pid: pid)
    usleep(120_000)
    debug("bg-typing: value=\(quote(current()))")
    if landed() { return try settleThenLook(pid, done) }
    // Some apps ignore keys sent while they're in the background: bring it forward briefly and retry.
    let typed: Bool = try withFocus(pid, "typing here") {
        usleep(200_000)
        if canPress { AXUIElementPerformAction(el, "AXPress" as CFString) }
        AXUIElementSetAttributeValue(el, "AXFocused" as CFString, kCFBooleanTrue)
        usleep(200_000)
        try sendKey("cmd+a", pid: pid)
        typeText(text, pid: pid)
        usleep(150_000)
        debug("focus-typing: front=\(frontPid() ?? -1) value=\(quote(current()))")
        return landed()
    }
    if typed { return try settleThenLook(pid, done) }
    // Last resort: set the text directly.
    if AXUIElementSetAttributeValue(el, "AXValue" as CFString, text as CFString) == .success {
        return try settleThenLook(pid, done + " (set directly)")
    }
    throw Fail("could not type into \(id)")
}

func scroll(_ id: Int, _ dir: String, _ amount: Int) throws -> String {
    let (el, ref, pid) = try resolve(id)
    showAct("scroll", el, dir)
    let sign: Double = ["up", "left"].contains(dir) ? -1 : 1
    let wantVertical = ["up", "down"].contains(dir)
    // Prefer the scroll area's own scrollbar: no mouse, works when the app isn't in front.
    var area: AXUIElement? = el
    for _ in 0..<6 {
        guard let a = area else { break }
        if str(attr(a, "AXRole")) == "AXScrollArea" { break }
        area = attr(a, "AXParent").map { $0 as! AXUIElement }
    }
    if let a = area, str(attr(a, "AXRole")) == "AXScrollArea",
       let bar = attr(a, wantVertical ? "AXVerticalScrollBar" : "AXHorizontalScrollBar").map({ $0 as! AXUIElement }),
       let cur = (attr(bar, "AXValue") as? NSNumber)?.doubleValue {
        let next = min(1, max(0, cur + sign * 0.25 * Double(amount)))
        if AXUIElementSetAttributeValue(bar, "AXValue" as CFString, NSNumber(value: next)) == .success {
            return try settleThenLook(pid, "scrolled \(id) \(dir)")
        }
    }
    guard let pt = center(el) else { throw Fail("can't scroll \(id)") }
    try withFocus(pid, "scrolling here") {
        let lines = Int32(sign * Double(8 * amount))
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: wantVertical ? 1 : 2,
                        wheel1: wantVertical ? -lines : 0, wheel2: wantVertical ? 0 : -lines, wheel3: 0)
        e?.location = pt
        e?.post(tap: .cghidEventTap)
        usleep(100_000)
    }
    _ = ref
    return try settleThenLook(pid, "scrolled \(id) \(dir)")
}

func read(_ id: Int) throws -> String {
    if let ref = loadState().refs[String(id)], ref.root == "ocr" { return ref.l }
    let (el, _, _) = try resolve(id)
    var reader = Reader()
    guard let n = reader.read(el) else { throw Fail("can't read \(id)") }
    let r = shortRole(n)
    var parts = [baseLabel(n, r)]
    if let v = n.value, !v.isEmpty, v != parts[0] { parts.append(v) }
    var texts: [String] = []
    func walk(_ x: Node) {
        let xr = shortRole(x)
        if xr == "text" || xr == "heading" {
            let t = baseLabel(x, xr)
            if !t.isEmpty { texts.append(t) }
        }
        x.kids.forEach(walk)
    }
    n.kids.forEach(walk)
    return (parts + texts).filter { !$0.isEmpty }.joined(separator: "\n")
}

func findAppURL(_ name: String) -> URL? {
    if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return u }
    let fm = FileManager.default
    let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
    let q = name.lowercased()
    var prefix: URL? = nil
    for d in dirs {
        for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where f.hasSuffix(".app") {
            let base = String(f.dropLast(4)).lowercased()
            if base == q { return URL(fileURLWithPath: d).appendingPathComponent(f) }
            if prefix == nil, base.hasPrefix(q) { prefix = URL(fileURLWithPath: d).appendingPathComponent(f) }
        }
    }
    return prefix
}

func open(_ what: String) throws -> String {
    var pid: pid_t
    let expanded = (what as NSString).expandingTildeInPath
    if what.hasPrefix("/") || what.hasPrefix("~") {
        guard FileManager.default.fileExists(atPath: expanded) else { throw Fail("no file at \(quote(what))") }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        let sem = DispatchSemaphore(value: 0)
        var opened: NSRunningApplication?
        let done: (NSRunningApplication?, Error?) -> Void = { a, _ in opened = a; sem.signal() }
        if let with = openWith, let appURL = findRunning(with)?.bundleURL ?? findAppURL(with) {
            NSWorkspace.shared.open([URL(fileURLWithPath: expanded)], withApplicationAt: appURL, configuration: cfg, completionHandler: done)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: expanded), configuration: cfg, completionHandler: done)
        }
        _ = sem.wait(timeout: .now() + 15)
        guard let a = opened else { throw Fail("could not open \(quote(what))") }
        usleep(700_000)
        var st = loadState(); st.pid = a.processIdentifier; saveState(st)
        return try look(pid: a.processIdentifier)
    }
    // URLs, including scheme-only ones like x-apple.systempreferences:… (settings panes) and mailto:
    if !what.contains(" "), let url = URL(string: what), let scheme = url.scheme, scheme.count > 2,
       what.contains("://") || ["x-apple.systempreferences", "mailto", "tel", "sms", "facetime", "maps", "music", "spotify", "zoommtg", "slack"].contains(scheme.lowercased()) {
        NSWorkspace.shared.open(url)
        usleep(1_200_000)
        guard let f = NSWorkspace.shared.frontmostApplication else { throw Fail("opened, but no app in front") }
        pid = f.processIdentifier
    } else if let running = findRunning(what) {
        pid = running.processIdentifier
        bringToFront(pid)
        if windowOf(appElement(pid)) == nil, let url = running.bundleURL {
            // Re-opening an app with no windows usually makes it show one.
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    } else {
        guard let url = findAppURL(what) else { throw Fail("no app named \(quote(what))") }
        // /usr/bin/open launches like a Dock click; some apps (Shortcuts) show no window when
        // launched through NSWorkspace from a background CLI.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", url.path]
        try p.run()
        p.waitUntilExit()
        let bundleID = Bundle(url: url)?.bundleIdentifier
        var found: NSRunningApplication? = nil
        for _ in 0..<50 {
            found = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == url.standardizedFileURL || ($0.bundleIdentifier != nil && $0.bundleIdentifier == bundleID) }
            if found != nil { break }
            usleep(100_000)
        }
        guard let app = found else { throw Fail("could not open \(quote(what))") }
        pid = app.processIdentifier
    }
    let app = appElement(pid)
    for i in 0..<40 where windowOf(app) == nil {
        // No window yet: send "reopen" + "activate" (what a Dock click does). Background CLIs can't
        // activate apps directly on recent macOS; Apple events can.
        if i == 10, let bid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
           NSRunningApplication(processIdentifier: pid)?.bundleURL?.pathExtension == "app" {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "tell application id \"\(bid)\" to reopen", "-e", "tell application id \"\(bid)\" to activate"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
        if i == 30 { try? sendKey("cmd+n", pid: pid) }   // still nothing: ask for a new window
        usleep(200_000)
    }
    // Tables that are still loading (Activity Monitor samples first): wait for rows, up to ~7 s.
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
    for _ in 0..<14 where emptyTable() { usleep(500_000) }
    var st = loadState(); st.pid = pid; st.screen = ""; saveState(st)
    // Apps often fill their window after it appears (tables, web views): wait for it to settle.
    let name = NSRunningApplication(processIdentifier: pid).map(appName) ?? what
    return try settleThenLook(pid, "opened \(name)")
}

func apps() -> String {
    let front = frontPid()
    return regularApps().compactMap { a in
        let n = appName(a); guard !n.isEmpty else { return nil }
        return a.processIdentifier == front ? "\(n) (front)" : n
    }.joined(separator: "\n")
}

let HELP = """
cute-desktop: see and use Mac apps. Each element in a look has a number.
  open <app|url|path>      open/switch to an app, a url, or a file (~/Downloads/x.pdf [--with Preview]), then look
  look [n]                 show the current window; with n, expand element n (…+N = hidden items)
  see [screen]             look + a screenshot with the element numbers drawn on it (window, or the whole screen)
  click <n>                press a button/link/row/checkbox, then look
  type [n] "text" [press <keys>…]  replace the text of field n (or type at the cursor), optionally then press keys
                           e.g. type 17 "dark mode" press return
  key <combo>… [xN]        keys in one step: "key return", "key cmd+w", "key backspace x4", "key down down return"
  quit <app>               quit an app
  scroll <n> up|down [k]   scroll the area holding n, then look
  set <n> <value|50%|on|off>  set a slider/stepper, or switch a checkbox on/off
  menu [name…]             the app's menu bar: "menu" lists menus, "menu File" lists File, "menu File \"Open Recent\"" goes deeper,
                           and naming a final item clicks it: menu File "New Window"
  look menubar             menu bar items (Control Center, Wi-Fi, battery…); click one to open it
  read <n>                 full text of element n
  ocr                      read the window's text from a screenshot, for apps that show little in look; click its numbers
  point <n> "text"         draw an arrow + label at element n on the user's screen (to show, not click)
  highlight <n> [n…]       outline elements on screen
  spotlight <n>            dim everything except element n
  note "text"              show a message at the top of the screen
  tell "text"              write an answer on the screen, in an empty spot (fades; questions stay)
  guide <n> "text"         point at n and wait for the user to do it; prints the new screen (teach step by step)
  clear                    remove drawings (they also fade after 60 s, or --for <sec>)
  apps                     running apps
Chain steps with "then" (ids from the current look): click 5 then type 7 "hi" then key return
Options: --app <name> to target an app; --all to show every line;
  --bg never bring the app to the front (fail instead).
"""

// MARK: - main

var args = Array(CommandLine.arguments.dropFirst())
var appArg: String? = nil
if let i = args.firstIndex(of: "--app"), i + 1 < args.count { appArg = args[i + 1]; args.removeSubrange(i...(i + 1)) }
if let i = args.firstIndex(of: "--all") { budget = 100_000; args.remove(at: i) }
var openWith: String? = nil
if let i = args.firstIndex(of: "--with"), i + 1 < args.count { openWith = args[i + 1]; args.removeSubrange(i...(i + 1)) }
var forSeconds: Double? = nil
if let i = args.firstIndex(of: "--for"), i + 1 < args.count { forSeconds = Double(args[i + 1]); args.removeSubrange(i...(i + 1)) }
strictBackground = args.contains("--bg")
args.removeAll { $0 == "--bg" }
let timing = args.contains("--time")
args.removeAll { $0 == "--time" }
let t0 = Date()

func num(_ s: String?) throws -> Int {
    guard let s, let n = Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "@#"))) else { throw Fail("expected an element number") }
    return n
}

func runCommand(_ cmd: String, _ rest: [String]) throws -> String {
    var out = ""
    switch cmd {
    case "see":
        let whole = rest.first == "screen"
        // The whole screen is about what's in front, not the app from the last call.
        let pid = try (whole && appArg == nil ? frontPid() : nil) ?? targetPid(appArg)
        out = try see(pid: pid, wholeScreen: whole)
    case "look" where rest.first == "menubar", "menubar":
        out = lookMenubar()
    case "look":
        let pid = try targetPid(appArg)
        out = try look(pid: pid, rootId: rest.first.map { try num($0) })
    case "open":
        guard !rest.isEmpty else { throw Fail("open what?") }
        out = try open(rest.joined(separator: " "))
    case "click":
        if let appArg { _ = try look(pid: try targetPid(appArg)) }
        out = try click(try num(rest.first))
    case "type":
        // type [n] "text" [press <combo>…]   e.g. type 17 "dark mode" press return
        var words = rest
        var after: [String] = []
        if let i = words.lastIndex(of: "press"), i > 0, i + 1 < words.count {
            after = Array(words[(i + 1)...]); words = Array(words[..<i])
            for c in after { _ = try keyCode(c) }   // reject typos before typing anything
        } else if let i = words.lastIndex(where: { $0 == "key" || $0 == "keys" }), i > 0, i + 1 < words.count,
                  words[(i + 1)...].allSatisfy({ (try? keyCode($0)) != nil }) {
            // `type "hi" key return`: models write it like the key command; never type "key return" as text.
            after = Array(words[(i + 1)...]); words = Array(words[..<i])
        }
        if words.count >= 2, let n = Int(words[0]) { out = try type(n, words.dropFirst().joined(separator: " "), then: after) }
        else { out = try type(nil, words.joined(separator: " "), then: after) }
    case "key":
        // key <combo> [<combo>…] [times]   e.g. "key backspace 4", "key down down return"
        var combos = rest
        var times = 1
        if combos.count > 1, let last = combos.last, let mark = last.first, "xX×*".contains(mark),
           let n = Int(last.dropFirst()), n > 0 { times = min(n, 100); combos.removeLast() }
        guard !combos.isEmpty else { throw Fail("key what?") }
        let seq = Array(repeating: combos, count: times).flatMap { $0 }
        for c in Set(seq) { _ = try keyCode(c) }   // reject typos before pressing anything
        let pid = try targetPid(appArg)
        let shown = combos.map(prettyKeys).joined(separator: "  ") + (times > 1 ? "  ×\(times)" : "")
        showAct("key", nil, shown)
        func press() throws { for c in seq { try sendKey(c, pid: pid); usleep(25_000) } }
        // Background apps often drop keys, so keys go in with the app briefly in front (unless --bg).
        if strictBackground { try press() }
        else { try withFocus(pid, "keys") { focusPause(150_000); try press(); afterKeysPause(100_000) } }
        out = try settleThenLook(pid, "pressed " + combos.joined(separator: " ") + (times > 1 ? " ×\(times)" : ""))
    case "scroll":
        out = try scroll(try num(rest.first), rest.count > 1 ? rest[1] : "down", rest.count > 2 ? Int(rest[2]) ?? 1 : 1)
    case "point":
        guard let first = rest.first else { throw Fail("usage: point <n> \"text\"") }
        out = try annotate("point", ids: [try num(first)], text: rest.dropFirst().joined(separator: " "), seconds: forSeconds)
    case "highlight":
        guard !rest.isEmpty else { throw Fail("usage: highlight <n> [n…]") }
        out = try annotate("highlight", ids: try rest.map { try num($0) }, text: nil, seconds: forSeconds)
    case "spotlight":
        guard !rest.isEmpty else { throw Fail("usage: spotlight <n>") }
        out = try annotate("spotlight", ids: try rest.map { try num($0) }, text: nil, seconds: forSeconds)
    case "note":
        guard !rest.isEmpty else { throw Fail("usage: note \"text\"") }
        out = try annotate("note", ids: [], text: rest.joined(separator: " "), seconds: forSeconds)
    case "guide":
        guard let first = rest.first else { throw Fail("usage: guide <n> \"text\"") }
        out = try guide(try num(first), rest.dropFirst().joined(separator: " "), timeout: forSeconds ?? 90)
    case "tell":
        out = try tell(rest.joined(separator: " "), seconds: forSeconds)
    case "clear":
        try sendOverlay(OverlayCmd(op: "clear"), start: false)
        out = "cleared"
    case "overlay-daemon":
        runOverlayDaemon()
    case "menu":
        out = try menu(rest, pid: try targetPid(appArg))
    case "ocr":
        out = try ocrLook(pid: try targetPid(appArg))
    case "set":
        guard rest.count >= 2 else { throw Fail("usage: set <n> <value|on|off|50%>") }
        out = try setValue(try num(rest[0]), rest[1])
    case "read":
        out = try read(try num(rest.first))
    case "apps":
        if let i = rest.firstIndex(of: "--since"), i + 1 < rest.count, let t = Double(rest[i + 1]) {
            // bundle ids of apps launched after a unix time (used to clean up after test tasks)
            out = regularApps().filter { ($0.launchDate?.timeIntervalSince1970 ?? 0) > t }.compactMap { $0.bundleIdentifier }.joined(separator: "\n")
        } else {
            out = apps()
        }
    case "quit":
        guard !rest.isEmpty else { throw Fail("quit what?") }
        let name = rest.joined(separator: " ")
        guard let a = findRunning(name) else { throw Fail("app \(quote(name)) is not running") }
        let pid = a.processIdentifier
        a.terminate()
        var gone = false
        for _ in 0..<30 { if a.isTerminated || kill(pid, 0) != 0 { gone = true; break }; usleep(100_000) }
        // Still running usually means it asked something (unsaved changes): show that.
        out = gone ? "quit \(appName(a))" : try look(pid: pid)
    case "raw":  // debugging: every node as read
        let pid = try targetPid(appArg)
        guard let win = windowOf(appElement(pid)) else { throw Fail("no window") }
        var reader = Reader()
        var lines: [String] = []
        func dump(_ n: Node, _ d: Int) {
            lines.append(String(repeating: " ", count: d) + "\(n.path.last ?? -1) \(n.role)/\(n.sub) t=\(quote(n.title)) d=\(quote(n.desc)) v=\(quote(clip(n.value ?? "", 40)))")
            n.kids.forEach { dump($0, d + 1) }
        }
        if let t = reader.read(win) { dump(t, 0) }
        out = lines.joined(separator: "\n")
    case "help", "--help", "-h":
        out = HELP
    default:
        throw Fail("unknown command \(quote(cmd))\n" + HELP)
    }
    return out
}

if args.first != "overlay-daemon" { installStopHandlers() }
do {
    guard AXIsProcessTrusted() else { throw Fail("needs Accessibility permission for this terminal/app (System Settings → Privacy & Security → Accessibility)") }
    // Several steps in one call: `click 5 then type 7 "hi" then key return`. Ids all come from the
    // look before the chain; only the last step prints the new screen.
    let steps = args.split(separator: "then", omittingEmptySubsequences: true).map(Array.init)
    if steps.count <= 1 {
        print(try runCommand(args.first ?? "help", Array(args.dropFirst())))
        rememberFront()
    } else {
        // Every number in the chain must be on the current screen, or nothing runs: numbers from an
        // older look (e.g. a window's, after a menu bar look) would hit unrelated things.
        let refs = loadState().refs
        for (i, step) in steps.enumerated() where ["click", "type", "set", "scroll", "read"].contains(step[0]) {
            guard step.count > 1, let n = Int(step[1].trimmingCharacters(in: CharacterSet(charactersIn: "@#"))) else { continue }
            if step[0] == "type" && step.count == 2 { continue }   // type "123" at the cursor
            if refs[String(n)] == nil {
                throw Fail("step \(i + 1) uses \(n), which isn't on the current screen (it came from an older look); nothing was done. Run look and use its numbers.")
            }
        }
        var lines: [String] = []
        chainActive = true
        defer { endChainFocus() }
        for (i, step) in steps.enumerated() {
            quietSettle = i < steps.count - 1
            chainFirstStep = i == 0
            do {
                let o = try runCommand(step[0], Array(step.dropFirst()))
                lines.append(quietSettle ? String(o.split(separator: "\n").first ?? "") : o)
            } catch let e as Fail {
                lines.append("error: step \(i + 1) (\(step.joined(separator: " "))) failed: \(e.msg)")
                if i + 1 < steps.count { lines.append("(skipped the rest)") }
                quietSettle = false
                if let pid = try? targetPid(appArg), let l = try? look(pid: pid) { lines.append(l) }
                endChainFocus()
                print(lines.joined(separator: "\n"))
                exit(1)
            }
        }
        print(lines.joined(separator: "\n"))
        rememberFront()
    }
} catch let e as Fail {
    print("error: " + e.msg)
    exit(1)
} catch {
    print("error: \(error)")
    exit(1)
}
if timing { FileHandle.standardError.write("\(Int(Date().timeIntervalSince(t0) * 1000)) ms\n".data(using: .utf8)!) }
