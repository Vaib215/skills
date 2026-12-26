// Reading: the macOS accessibility tree -> one short line per useful element, and the state kept
// between calls (which number is which element).
import AppKit
import ApplicationServices

// MARK: - small helpers

struct Fail: Error {
    let msg: String
    var stale = false   // the screen moved on: the caller gets the new one straight away
    init(_ m: String, stale: Bool = false) { msg = m; self.stale = stale }
}

/// What an action can honestly claim. Exit codes: done 0, not sent (or a plain error) 1, unsure 2.
enum Outcome: String { case done, notSent = "not_sent", unsure }
var outcome = Outcome.done
/// True from the moment anything (a press, a key, a click, a value) may have reached the app.
var sent = false

/// Private but stable since 10.x, and the only link between an accessibility window and its window number.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ el: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

func windowId(_ el: AXUIElement?) -> UInt32 {
    guard let el else { return 0 }
    var id: CGWindowID = 0
    return _AXUIElementGetWindow(el, &id) == .success ? id : 0
}

/// A cast that can't crash when an app returns something unexpected.
func axEl(_ v: AnyObject?) -> AXUIElement? {
    guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}

func attr(_ el: AXUIElement, _ a: String) -> AnyObject? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, a as CFString, &v) == .success ? v : nil
}

func attrs(_ el: AXUIElement, _ names: [String]) -> [AnyObject?] {
    var out: CFArray?
    let err = AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
    if err == .cannotComplete || err == .invalidUIElement { return names.map { _ in nil } }   // busy or gone: don't wait again per attribute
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

/// Past this many UTF-16 units, only the start of a text is worked on when only its start is shown.
let LONG = 4096

func clip(_ s: String, _ n: Int) -> String {
    func cut(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return t.count <= n ? t : String(t.prefix(n - 1)) + "…"
    }
    if s.utf16.count > LONG {   // a whole document: its start is enough, unless that's nearly all blank
        let t = cut(String(s.prefix(LONG / 2)))
        if t.count == n, t.hasSuffix("…") { return t }
    }
    return cut(s)
}

func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "'") + "\"" }

/// `kids` is only asked for when needed: as AXChildren, a table hands over every row it has.
func children(_ el: AXUIElement, role: String, kids: @autoclosure () -> AnyObject?) -> [AXUIElement] {
    if role == "AXTable" || role == "AXOutline" || role == "AXList" {
        // Column headers (to sort, and to know what each value is) followed by the visible rows.
        let header = axEl(attr(el, "AXHeader")).map { [$0] } ?? []
        if let rows = attr(el, "AXVisibleRows") as? [AXUIElement], !rows.isEmpty { return header + rows }
        // Some tables (Activity Monitor) only fill in their rows once the full row list is asked for.
        if let all = attr(el, "AXRows") as? [AXUIElement], !all.isEmpty {
            if let rows = attr(el, "AXVisibleRows") as? [AXUIElement], !rows.isEmpty { return header + rows }
            return header + all   // off-screen rows get dropped by the reader
        }
    }
    return (kids() as? [AXUIElement]) ?? []
}

/// Private: one question that brings back an element and everything under it, instead of one question each.
private typealias CopyHierarchy = @convention(c) (AXUIElement, CFArray, CFDictionary?, UnsafeMutablePointer<CFTypeRef?>) -> AXError
private let copyHierarchy = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "AXUIElementCopyHierarchy").map { unsafeBitCast($0, to: CopyHierarchy.self) }

/// The position and size of everything under an element, following `list` (AXChildren, or a table's AXRows) down.
private func framesUnder(_ el: AXUIElement, _ list: String, _ ask: CopyHierarchy) -> (AXError, NSDictionary?) {
    var out: CFTypeRef?
    // AXCHAA = the lists to follow, AXCHMAC = the longest one to take whole (100 unless told).
    let err = ask(el, ["AXPosition", "AXSize"] as CFArray, ["AXCHAA": [list], "AXCHMAC": 1_000_000] as CFDictionary, &out)
    return (err, err == .success ? out as? NSDictionary : nil)
}

// MARK: - reading the tree

final class Node {
    let el: AXUIElement
    let path: [Int]
    var role = "", sub = "", title = "", desc = "", value: String? = nil, placeholder = ""
    var frame: CGRect? = nil
    var enabled = true, selected = false
    var kids: [Node] = []
    weak var parent: Node? = nil
    /// The naming text inside, worked out once. It lives on the node, so it's gone with the reading it came from.
    /// Only ask when the whole tree has been read.
    lazy var inside = Names(in: kids)
    init(_ el: AXUIElement, _ path: [Int]) { self.el = el; self.path = path }
}

let ATTRS = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue",
             "AXPosition", "AXSize", "AXEnabled", "AXSelected", "AXPlaceholderValue", "AXChildren"]

struct Reader {
    var count = 0
    let limit = 5000
    var clipRect: CGRect? = nil
    var hasher = Hasher()
    /// The app stopped answering partway: what was read is incomplete and must not be used.
    var busy = false
    private let started = Date()

    init(clip: CGRect? = nil) { clipRect = clip }

    /// Not on screen, by the one test everything here goes by. No size or no answer: can't tell, so it's read.
    private func isOff(_ f: CGRect?) -> Bool {
        guard let f, let c = clipRect else { return false }
        return f.width > 0 && f.height > 0 && !f.intersects(c)
    }

    /// Which children of a web page's element show, as WebKit itself sees it. For a page too long to read whole: before,
    /// only its first 5000 elements were read, whatever was on screen. nil = can't tell.
    private func showing(_ el: AXUIElement, _ kids: [AXUIElement]) -> [Int]? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(el, &pid) == .success, !isChromium(pid), !isElectron(pid) else { return nil }   // not tried there
        func search(direct: Bool) -> [AXUIElement]? {
            var v: CFTypeRef?
            let q: [String: Any] = ["AXSearchKey": "AXAnyTypeSearchKey", "AXDirection": "AXDirectionNext", "AXVisibleOnly": true,
                                    "AXImmediateDescendantsOnly": direct, "AXResultsLimit": limit]
            return AXUIElementCopyParameterizedAttributeValue(el, "AXUIElementsForSearchPredicate" as CFString, q as CFDictionary, &v) == .success ? v as? [AXUIElement] : nil
        }
        guard let top = search(direct: true), let inside = search(direct: false) else { return nil }
        let place = Dictionary(zip(kids, kids.indices), uniquingKeysWith: { a, _ in a })
        var hit = Set(top.compactMap { place[$0] })
        // Something can show out of a part that has no size of its own: go up from everything that shows.
        var seen: Set<AXUIElement> = [el]
        for x in inside {
            var up: AXUIElement? = x
            while let e = up, seen.insert(e).inserted {
                if let i = place[e] { hit.insert(i); break }
                up = axEl(attr(e, "AXParent"))
            }
        }
        // One under the title bar counts as on screen here: from each that shows, go on until one is off.
        for i in hit {
            for d in [-1, 1] {
                var j = i + d
                while kids.indices.contains(j), !hit.contains(j), !isOff(frameOf(kids[j])) { hit.insert(j); j += d }
            }
        }
        return hit.isEmpty ? nil : hit.sorted()
    }

    /// Which of an element's children to read. A long page or list has thousands above and below what shows, and asking
    /// each where it is takes one question apiece: get all their frames in one. Every child goes through the same test
    /// as before and keeps its place in the list. All of them, when that can't be done or wouldn't be quicker.
    private mutating func worthReading(_ el: AXUIElement, _ role: String, _ kids: [AXUIElement]) -> [Int] {
        let all = Array(kids.indices)
        guard kids.count > 200, clipRect != nil else { return all }
        var names: CFArray?
        if AXUIElementCopyParameterizedAttributeNames(el, &names) == .success, (names as? [String])?.contains("AXUIElementsForSearchPredicate") == true {
            // Web pages answer one by one about as fast as all at once.
            return count + kids.count > limit ? showing(el, kids) ?? all : all
        }
        guard let ask = copyHierarchy, count + kids.count <= limit else { return all }
        // Try a few: are most of them off screen, and is what's inside them small enough to come along?
        let some = (0..<8).map { kids[(2 * $0 + 1) * kids.count / 16] }
        func time(_ f: () -> Void) -> Double { let t = Date(); f(); return Date().timeIntervalSince(t) }
        var off = 0, each: [Double] = [], under: [Double] = []
        for k in some {
            each.append(time { let v = attrs(k, ATTRS); if let p = axPoint(v[5]), let s = axSize(v[6]), isOff(CGRect(origin: p, size: s)) { off += 1 } })
            if each.last! > 1 { return all }   // not answering: the reader finds out for itself
        }
        guard off >= 4 else { return all }
        var rows: CFIndex = 0
        let isTable = role == "AXTable" || role == "AXOutline"
        let list = isTable && AXUIElementGetAttributeValueCount(el, "AXRows" as CFString, &rows) == .success && rows > 0 ? "AXRows" : "AXChildren"
        for k in some { under.append(time { _ = framesUnder(k, list, ask) }) }
        func typical(_ t: [Double]) -> Double { (t.reduce(0, +) - t.max()!) / Double(t.count - 1) }
        // It must fit well within the 1.5 s an app gets to answer (it takes less than this: here each has its own trip).
        guard typical(under) < 1.5 * typical(each), typical(under) * Double(kids.count) < 1.5 else { return all }
        let asked = Date()
        let (err, found) = framesUnder(el, list, ask)
        if err == .cannotComplete, Date().timeIntervalSince(asked) > 1 { busy = true; return [] }
        guard let found else { return all }
        return all.filter { i in
            guard let v = found[kids[i]] as? NSDictionary, let p = axPoint((v["AXPosition"] as? NSDictionary)?["value"] as AnyObject?),
                  let s = axSize((v["AXSize"] as? NSDictionary)?["value"] as AnyObject?) else { return true }
            return !isOff(CGRect(origin: p, size: s))
        }
    }

    mutating func read(_ el: AXUIElement, _ path: [Int] = [], depth: Int = 0, inScroll: Bool = false) -> Node? {
        count += 1
        if count > limit || busy { return nil }
        let asked = Date()
        // What scrolls may be a table: see children().
        let v = attrs(el, inScroll ? ATTRS.dropLast() : ATTRS)
        // One unanswered question means the rest would each wait as long.
        if v[0] == nil, Date().timeIntervalSince(asked) > 1 || Date().timeIntervalSince(started) > 10 { busy = true; return nil }
        let n = Node(el, path)
        n.role = str(v[0]) ?? ""
        n.sub = str(v[1]) ?? ""
        n.title = str(v[2]) ?? ""
        n.desc = str(v[3]) ?? ""
        n.value = str(v[4])
        if let p = axPoint(v[5]), let s = axSize(v[6]) { n.frame = CGRect(origin: p, size: s) }
        n.enabled = (v[7] as? Bool) ?? true
        n.selected = (v[8] as? Bool) ?? false
        n.placeholder = str(v[9]) ?? ""
        if depth == 0, clipRect == nil, let f = n.frame { clipRect = f }
        // Closed menus (Zed keeps ~100 in its window) have no size on screen; open ones do.
        if depth > 0, n.role == "AXMenu", (n.frame?.width ?? 0) < 1 || (n.frame?.height ?? 0) < 1 { return nil }
        if depth > 0, isOff(n.frame) { return nil }
        for s in [n.role, n.title, n.desc, n.value ?? ""] { hasher.combine(s) }
        hasher.combine(n.enabled); hasher.combine(n.selected)
        if depth < 60 {
            let kids = children(el, role: n.role, kids: inScroll ? attr(el, "AXChildren") : v[10])
            for i in worthReading(el, n.role, kids) {
                if let k = read(kids[i], path + [i], depth: depth + 1, inScroll: n.role == "AXScrollArea") { k.parent = n; n.kids.append(k) }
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
    var t = s
    var digits = 0
    if s.utf8.allSatisfy({ if $0 >= 48 && $0 <= 57 { digits += 1 }; return $0 < 128 }) == false {
        t = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.properties.generalCategory != .format && $0 != "\u{FFFC}" }))
        digits = t.utf8.reduce(0) { $0 + ($1 >= 48 && $1 <= 57 ? 1 : 0) }
    }
    if t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
    if digits < 6 || !maySpellDigits(t) { return t }   // the pattern below is slow, and this runs for every label
    // One pass: joined digits can't be part of another match.
    let all = t as NSString
    var out = "", at = 0
    for m in SPELLED.matches(in: t, range: NSRange(location: 0, length: all.length)) {
        out += all.substring(with: NSRange(location: at, length: m.range.location - at))
        out += all.substring(with: m.range).filter { $0 != " " && $0 != "," }
        at = m.range.location + m.range.length
    }
    return at == 0 ? t : out + all.substring(from: at)
}

/// Only a long run of single digits is a spelled-out number; "1 2 3 items, 10 20" stays as it is.
private let SPELLED = try! NSRegularExpression(pattern: #"(\+ ?)?(?<!\d)\d([ ,]\d(?!\d)){5,}"#)

/// Could SPELLED match? Six digits with one space or comma between each (any letter outside ASCII may be a digit).
private func maySpellDigits(_ s: String) -> Bool {
    var s = s
    return s.withUTF8 { b in
        func digit(_ i: Int) -> Bool { i < b.count && (b[i] >= 48 && b[i] <= 57 || b[i] >= 0xC0) }
        var run = 0, i = 0
        while i < b.count {
            var end = i + 1
            while end < b.count, b[end] & 0xC0 == 0x80 { end += 1 }
            run = digit(i) ? run + 1 : 0
            if run >= 6 { return true }
            if run > 0, end < b.count, b[end] == 32 || b[end] == 44, digit(end + 1) { i = end + 1 } else { run = 0; i = end }
        }
        return false
    }
}

/// tidyLabel for a value that's clipped to `n` characters anyway: a long one is only tidied at its start.
func tidyStart(_ s: String, _ n: Int) -> String {
    if s.utf16.count <= LONG { return tidyLabel(s) }
    let start = String(s.prefix(LONG / 2)), t = tidyLabel(start)
    // The cut can only change the last few characters (a digit run or double space across it), so they must not show.
    // tidyLabel counts ASCII digits in the whole text before it joins other ones.
    if t.trimmingCharacters(in: .whitespacesAndNewlines).count < n + 40
        || start.unicodeScalars.contains(where: { $0.value > 127 && $0.properties.generalCategory == .decimalNumber }) { return tidyLabel(s) }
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

/// The name an element is shown with and found again by. `interactive` = it can be acted on.
func itemLabel(_ n: Node, _ r: String, interactive: Bool) -> String {
    var label = baseLabel(n, r)
    if r == "text" || r == "heading" { return label.trimmingCharacters(in: .whitespacesAndNewlines) }
    if label.isEmpty, interactive || r == "row" { label = descendantText(n, limit: r == "row" ? 140 : 90) }
    if label.isEmpty, interactive {
        if let h = str(attr(n.el, "AXHelp")), !h.isEmpty { label = tidyLabel(h) }
        else if let e = axEl(attr(n.el, "AXTitleUIElement")) { label = tidyLabel(str(attr(e, "AXValue")) ?? str(attr(e, "AXTitle")) ?? "") }
    }
    return label
}

/// The same, for an element found again later.
func liveLabel(_ n: Node) -> String {
    let r = shortRole(n)
    return itemLabel(n, r, interactive: INTERACTIVE.contains(r) || ["image", "cell", "group"].contains(r))
}

/// Are these still the words beside it? In a table row they must be the same; elsewhere a counter may tick.
func sameSurroundings(_ n: Node, _ was: String, unique: Bool) -> Bool {
    let now = nearbyText(n)
    if now == was { return true }
    var up = n.parent, inRow = false
    while let p = up { if ["AXRow", "AXCell"].contains(p.role) { inRow = true }; up = p.parent }
    if inRow || !unique { return false }
    func words(_ s: String) -> String { s.filter { !$0.isNumber && !",.".contains($0) } }
    return !words(was).trimmingCharacters(in: .whitespaces).isEmpty && words(now) == words(was)
}

/// The texts and headings somewhere inside a box, for `nearbyText`.
struct Names {
    var letters = 0            // each child counts for 201 at most
    var named: [Node] = []     // the children that have any
    var text = ""              // all of it, when it's 200 letters or less

    init(in kids: [Node]) {
        for k in kids {
            let c = Names.of(k).letters
            if c > 0 { named.append(k); letters += c }
            if letters > 401 { return }   // more than 200 whichever child is left out
        }
        if letters <= 200 { text = joined() }
    }

    func joined(without skip: Node? = nil) -> String {
        named.filter { $0 !== skip }.map { Names.of($0).text }.joined(separator: " · ")
    }

    /// What one element adds to its box's names; 201 letters = more than 200, and then `text` isn't used.
    static func of(_ n: Node) -> (letters: Int, text: String) {
        let r = shortRole(n)
        if r == "text" || r == "heading" {
            let t = itemLabel(n, r, interactive: false)
            return (min(t.count, 201), t)
        }
        if VALUE_ROLES.contains(r) { return (0, "") }   // what's typed in a field isn't a name
        return (min(n.inside.letters, 201), n.inside.text)
    }
}

/// The words next to an element ("Alice" beside a "Delete" button), to tell same-named ones apart.
/// Empty when nothing close by names it.
func nearbyText(_ n: Node) -> String {
    var skip = n, up = n.parent
    for _ in 0..<6 {
        guard let box = up, !["AXWindow", "AXWebArea"].contains(box.role) else { return "" }
        let own = Names.of(skip).letters
        let letters = box.inside.letters - own
        if letters > 200 { return "" }
        if letters > 0 { return own == 0 ? box.inside.text : box.inside.joined(without: skip) }
        skip = box; up = box.parent
    }
    return ""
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

/// `look <row>`: show its editable fields too, so they can be typed into.
var keepRowFields = false

func build(_ n: Node) -> [Item] {
    if SKIP_ROLES.contains(n.role) || SKIP_SUBROLES.contains(n.sub) { return [] }
    let r = shortRole(n)
    if r == "text" || r == "heading" {
        let t = itemLabel(n, r, interactive: false)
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
    let own = baseLabel(n, r)
    let label = itemLabel(n, r, interactive: interactive)
    // A table row's cells are now in its label: drop the cell text and read-only cell fields.
    if own.isEmpty, !label.isEmpty { kids = dropTexts(kids).filter { !(r == "row" && $0.role == "field" && !keepRowFields) } }
    // A clickable wrapper with no name at all can't be told apart from its neighbours: skip it.
    if interactive, label.isEmpty, ["image", "cell", "group"].contains(r) { interactive = false }
    let show = interactive || ALWAYS_CONTAINERS.contains(r) && !kids.isEmpty
        || LABELED_CONTAINERS.contains(r) && !label.isEmpty && !kids.isEmpty
    if !show { return kids }
    let it = Item(n, r, label, true)
    it.interactive = interactive
    // Drop children that only repeat this element's label; unwrap same-label wrappers.
    let raw = n.value ?? "", long = raw.utf16.count > LONG
    lazy var value = tidyLabel(raw)
    lazy var start = clip(tidyStart(raw, 60), 60)
    it.kids = kids.flatMap { k -> [Item] in
        if isText(k), k.label == label || (!raw.isEmpty && (!long || clip(k.label, 60) == start) && !value.isEmpty && k.label == value) { return [] }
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
    if VALUE_ROLES.contains(it.role), let raw = n.value {
        let v = tidyStart(raw, 60), shown = clip(v, 60)
        // Two long texts that start the same still have to be compared in full.
        let same = raw.utf16.count <= LONG ? v == it.label : clip(it.label, 60) == shown && tidyLabel(raw) == it.label
        if !v.isEmpty, !same { s += " = " + quote(shown) }
    }
    if ["slider", "stepper"].contains(it.role) {
        let mm = attrs(n.el, ["AXValue", "AXMinValue", "AXMaxValue"]).map { ($0 as? NSNumber)?.doubleValue }
        func f(_ d: Double) -> String { d == d.rounded() ? (Int(exactly: d).map(String.init) ?? String(format: "%g", d)) : String(format: "%.2f", d) }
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
    if total <= budget { return }
    // Fold the biggest first (the first on screen when equal). A part is always smaller than the one it's in,
    // so only the outermost ones are ever the biggest, and folding one leaves the others as they were.
    let parts = (roots.count > 1 ? roots : roots.flatMap { $0.kids }).filter { !$0.kids.isEmpty }
    let bySize = parts.enumerated().map { (at: $0.offset, size: $0.element.size, item: $0.element) }
        .sorted { $0.size != $1.size ? $0.size > $1.size : $0.at < $1.at }
    for part in bySize {
        if total <= budget { return }
        // When folding less is enough, fold its deepest big child instead so the outline keeps its structure.
        var target = part.item
        while let big = target.kids.filter({ !$0.kids.isEmpty }).max(by: { $0.size < $1.size }),
              total - (big.size - 1) <= budget {
            target = big
        }
        target.collapsed = target.size - 1
        total -= target.collapsed
    }
}

// MARK: - state between calls

struct Ref: Codable {
    let p: [Int]; let r: String; let l: String
    var pid: Int32? = nil      // owner, when it isn't the current app (menu bar items)
    var root: String? = nil    // "extras" = the right side of the menu bar, "ocr" = text read from a screenshot
    var w: UInt32? = nil       // the window it was seen in
    var k: Int? = nil          // how many elements had this name, when it wasn't the only one (or has none)
    var c: String? = nil       // the words next to it, for those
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
    var wid: UInt32? = nil    // the window last shown
    var pinned: Bool? = nil   // chosen with --window: stay on it
    var at: Double? = nil     // when the last command ended
}

/// Remember which app the user had in front, to notice when they switch apps between commands.
func rememberFront() {
    var st = loadState()
    if let f = frontPid() { st.front = f }
    st.at = Date().timeIntervalSince1970
    saveState(st)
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

/// Why the numbers just printed can't be used, if they couldn't be saved.
var saveProblem: String? = nil

func saveState(_ s: State) {
    try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    do {
        // It holds what's on screen: only this user may read it. Atomic, so nobody reads half a file.
        try JSONEncoder().encode(s).write(to: stateURL, options: .atomic)
        chmod(stateURL.path, 0o600)
        saveProblem = nil
    } catch {
        // The old file's numbers belong to another screen, and the next click would trust them: no numbers is safer.
        let cleared = unlink(stateURL.path) == 0 || errno == ENOENT || truncate(stateURL.path, 0) == 0
        saveProblem = "the element numbers couldn't be saved (\(error.localizedDescription)), so they won't work in the next command"
            + (cleared ? "" : "; older ones are still in \(stateURL.path): delete that file before using any number")
    }
}

// MARK: - apps and windows

func regularApps() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
}

/// App names can carry invisible marks (WhatsApp's is "\u{200E}WhatsApp").
func appName(_ a: NSRunningApplication) -> String {
    String(String.UnicodeScalarView((a.localizedName ?? "").unicodeScalars.filter { $0.properties.generalCategory != .format }))
}

let cleanName = appName

/// "Find My" is FindMy.app: names are compared without spaces, dots or case.
func plainName(_ n: String) -> String {
    String(n.lowercased().unicodeScalars.filter { !CharacterSet.whitespaces.contains($0) && $0 != "." && $0 != "-" && $0.properties.generalCategory != .format })
}

func findRunning(_ name: String, exact: Bool = false) -> NSRunningApplication? {
    let q = name.lowercased(), p = plainName(name)
    guard !p.isEmpty else { return nil }
    func same(_ a: NSRunningApplication) -> Bool {
        a.bundleIdentifier?.lowercased() == q || plainName(appName(a)) == p
            || a.bundleURL.map { plainName($0.deletingPathExtension().lastPathComponent) == p } == true
    }
    let apps = regularApps()
    return apps.first(where: same)
        ?? { let hits = exact ? [] : apps.filter { plainName(appName($0)).hasPrefix(p) }; return hits.count == 1 ? hits[0] : nil }()
        // Background/agent apps (Control Center, menu bar apps) — but only real .app bundles: helpers like
        // ShortcutsViewService.xpc share their app's display name and can't be "opened".
        ?? NSWorkspace.shared.runningApplications.first { ($0.bundleURL?.pathExtension == "app") && same($0) }
}

private var appCache: [pid_t: AXUIElement] = [:]
func appElement(_ pid: pid_t) -> AXUIElement {
    if let a = appCache[pid] { return a }
    let a = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(a, 1.5)
    AXUIElementSetAttributeValue(a, "AXManualAccessibility" as CFString, kCFBooleanTrue) // Electron/Chromium
    // Firefox-based browsers (Zen, Firefox) show their pages only once an assistive app asks.
    if isGecko(pid) { AXUIElementSetAttributeValue(a, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
    appCache[pid] = a
    return a
}

func isChromium(_ pid: pid_t) -> Bool {
    guard let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.lowercased() else { return false }
    return ["com.google.chrome", "org.chromium", "com.brave.browser", "com.microsoft.edgemac", "com.vivaldi", "company.thebrowser", "com.operasoftware"].contains { id.hasPrefix($0) }
}

private var geckoCache: [pid_t: Bool] = [:]
func isGecko(_ pid: pid_t) -> Bool {
    if let v = geckoCache[pid] { return v }
    let url = NSRunningApplication(processIdentifier: pid)?.bundleURL
    let v = url.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/MacOS/XUL").path) } ?? false
    geckoCache[pid] = v
    return v
}

/// Every window of an app; throws when the app doesn't answer, so "busy" is never read as "no window".
func windowsOf(_ app: AXUIElement) throws -> [AXUIElement] {
    var v: CFTypeRef?
    let e = AXUIElementCopyAttributeValue(app, "AXWindows" as CFString, &v)
    if e == .cannotComplete { throw Fail("the app isn't responding right now") }
    var wins = (v as? [AXUIElement]) ?? []
    // The list leaves out windows on other Spaces (someone working full screen); the app still names its front one.
    for w in [axEl(attr(app, "AXFocusedWindow")), axEl(attr(app, "AXMainWindow"))].compactMap({ $0 }) where !wins.contains(where: { CFEqual($0, w) }) { wins.append(w) }
    return wins
}

/// A window that closes, or an app that quits, while it's being read answers "nothing here" for the rest
/// of it, which looks just like a smaller window. Ask `el` once more after reading it.
func checkStillThere(_ el: AXUIElement, _ pid: pid_t) throws {
    if kill(pid, 0) != 0 { throw Fail("the app quit while it was being read") }
    let asked = Date()
    var v: CFTypeRef?
    let e = AXUIElementCopyAttributeValue(el, "AXRole" as CFString, &v)
    // A busy app only fails after a wait, and what was read before that is whole.
    if e == .invalidUIElement || e == .cannotComplete && Date().timeIntervalSince(asked) < 1 {
        throw Fail("it closed, or the app quit, while it was being read", stale: true)
    }
}

/// The window chosen with --window (now or in an earlier call).
var pinnedWid: UInt32? = nil

func focusedWindow(_ app: AXUIElement) -> AXUIElement? { axEl(attr(app, "AXFocusedWindow")) ?? axEl(attr(app, "AXMainWindow")) }

func windowOf(_ app: AXUIElement, title: String? = nil) -> AXUIElement? {
    let wins = (try? windowsOf(app)) ?? []
    if let title, !title.isEmpty, let w = wins.first(where: { str(attr($0, "AXTitle")) == title }) { return w }
    if let pinnedWid, let w = wins.first(where: { windowId($0) == pinnedWid }) { return w }
    return focusedWindow(app) ?? wins.first
}

/// The app commands act on: --app, else the app from the last call, else the frontmost app.
/// `input` = something will be sent there, so there must be no doubt about which app is meant.
func targetPid(_ appName: String?, input: Bool = false) throws -> pid_t {
    if let appName {
        if appName.lowercased() == "front", let f = frontPid() { return f }
        guard let a = findRunning(appName) else { throw Fail("app \(quote(appName)) is not running (or several match); use: open \(appName)") }
        return a.processIdentifier
    }
    let st = loadState()
    let alive = st.pid > 0 && NSRunningApplication(processIdentifier: st.pid) != nil
    // Its app is gone: never let input fall through to whatever is in front.
    if input, st.pid > 0, !alive { throw Fail("\(quote(st.app)) has quit; run look, or add --app") }
    // The user switched apps since our last command. With --front we work where they are ("do this
    // here"); in the background they're just getting on with their own things, unless it's been a while.
    if let f = frontPid(), let was = st.front, f != was, f != st.pid {
        if !strictBackground { return f }
        if !alive { return f }
        if Date().timeIntervalSince1970 - (st.at ?? 0) > 300 {
            if input {
                let now = NSRunningApplication(processIdentifier: f).map(cleanName) ?? "another app"
                throw Fail("not clear which app: last used \(quote(st.app)), but \(quote(now)) is in front now; run look, or add --app")
            }
            return f
        }
    }
    if alive { return st.pid }
    // Nothing chosen yet: reading the front app is fine, but input there would land in whatever the user is doing.
    if input, strictBackground { throw Fail("no app chosen yet, so this would go into whatever the user has in front; open or look at an app first, or add --app") }
    guard let f = frontPid() else { throw Fail("no frontmost app") }
    return f
}
