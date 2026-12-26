// App menus (File, Edit, View…) through accessibility: list them or click an item by its path,
// without opening anything on screen.
import AppKit
import ApplicationServices

private func menuChildren(_ el: AXUIElement) -> [AXUIElement] {
    let kids = (attr(el, "AXChildren") as? [AXUIElement]) ?? []
    // A menu bar item or a submenu item holds one AXMenu whose children are the items.
    if kids.count == 1, str(attr(kids[0], "AXRole")) == "AXMenu" {
        return (attr(kids[0], "AXChildren") as? [AXUIElement]) ?? []
    }
    return kids
}

private func title(_ el: AXUIElement) -> String { tidyLabel(str(attr(el, "AXTitle")) ?? "") }

private func shortcut(_ el: AXUIElement) -> String {
    guard let ch = str(attr(el, "AXMenuItemCmdChar")), !ch.isEmpty else { return "" }
    let mods = (attr(el, "AXMenuItemCmdModifiers") as? NSNumber)?.intValue ?? 0
    // kAXMenuItemModifier: shift 1, option 2, control 4, no-command 8
    var s = ""
    if mods & 4 != 0 { s += "⌃" }
    if mods & 2 != 0 { s += "⌥" }
    if mods & 1 != 0 { s += "⇧" }
    if mods & 8 == 0 { s += "⌘" }
    return s + ch.uppercased()
}

/// The one item meant by `want`: its exact name, else the only one starting with or containing it.
private func match(_ items: [AXUIElement], _ want: String) -> [AXUIElement] {
    func norm(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces)
    }
    let w = norm(want)
    guard !w.isEmpty else { return [] }
    let named = items.map { ($0, norm(title($0))) }
    for test in [{ $0 == w }, { $0.hasPrefix(w) }, { $0.contains(w) }] as [(String) -> Bool] {
        let hits = named.filter { test($0.1) }
        if !hits.isEmpty { return hits.map { $0.0 } }
    }
    return []
}

func menu(_ path: [String], pid: pid_t) throws -> String {
    let app = appElement(pid)
    guard let bar = axEl(attr(app, "AXMenuBar")) else { throw Fail("this app has no menu bar, or isn't responding") }
    var items = (attr(bar, "AXChildren") as? [AXUIElement]) ?? []
    let owner = NSRunningApplication(processIdentifier: pid).map(appName) ?? "?"
    if path.isEmpty {
        // The first item is the Apple menu; the second is the app menu.
        let names = items.dropFirst().map(title).filter { !$0.isEmpty }
        return "menus of \(quote(owner)): " + names.map(quote).joined(separator: " ")
    }
    var trail: [String] = []
    var current: AXUIElement? = nil
    for (i, want) in path.enumerated() {
        let found = match(items, want)
        if found.count > 1 {
            throw Fail("\(quote(want)) could be: " + found.map { quote(title($0)) }.joined(separator: " ") + "; use the full name")
        }
        guard let hit = found.first else {
            let have = items.map(title).filter { !$0.isEmpty }.prefix(30).map(quote).joined(separator: " ")
            throw Fail("no menu item \(quote(want))" + (trail.isEmpty ? "" : " in " + trail.joined(separator: " › ")) + "; there is: " + have)
        }
        current = hit
        trail.append(title(hit))
        let sub = menuChildren(hit)
        if i == path.count - 1 {
            if !sub.isEmpty {
                // A menu or submenu: list it.
                var lines = ["menu " + trail.map(quote).joined(separator: " ")]
                for it in sub {
                    let t = title(it)
                    if t.isEmpty { continue }   // separators
                    var l = "  " + quote(t)
                    let sc = shortcut(it); if !sc.isEmpty { l += " " + sc }
                    if !menuChildren(it).isEmpty { l += " ›" }
                    if (attr(it, "AXEnabled") as? Bool) == false { l += " [disabled]" }
                    if let mark = str(attr(it, "AXMenuItemMarkChar")), !mark.isEmpty { l += " [on]" }
                    lines.append(l)
                }
                return lines.joined(separator: "\n")
            }
        } else {
            items = sub
        }
    }
    guard let item = current else { throw Fail("menu what?") }
    if (attr(item, "AXEnabled") as? Bool) == false { throw Fail(trail.joined(separator: " › ") + " is disabled") }
    func bare(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces) }
    guard bare(title(item)) == bare(path.last!) else { throw Fail("no item is called exactly \(quote(path.last!)); did you mean \(quote(title(item)))?") }
    try checkKeyWindow(pid)   // menu items act on the window in front
    let name = trail.joined(separator: " › ")
    let before = try showAndRead("click", nil, pid)
    guard title(item) == trail.last else { throw Fail("the menu changed just now; run it again") }
    let clips = NSPasteboard.general.changeCount
    guard perform(item, "AXPress") else { throw Fail("couldn't choose " + name) }
    return try settle(pid, "chose " + name, before: before, focusCounts: true) { NSPasteboard.general.changeCount != clips }
}
