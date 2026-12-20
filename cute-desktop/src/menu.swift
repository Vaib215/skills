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

private func match(_ items: [AXUIElement], _ want: String) -> AXUIElement? {
    let w = want.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
        .trimmingCharacters(in: .whitespaces)
    let named = items.map { ($0, title($0).lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
        .trimmingCharacters(in: .whitespaces)) }
    return named.first { $0.1 == w }?.0 ?? named.first { $0.1.hasPrefix(w) }?.0 ?? named.first { !w.isEmpty && $0.1.contains(w) }?.0
}

func menu(_ path: [String], pid: pid_t) throws -> String {
    let app = appElement(pid)
    guard let barRef = attr(app, "AXMenuBar") else { throw Fail("this app has no menu bar") }
    let bar = barRef as! AXUIElement
    var items = (attr(bar, "AXChildren") as? [AXUIElement]) ?? []
    let name = NSRunningApplication(processIdentifier: pid).map(appName) ?? "?"
    if path.isEmpty {
        // The first item is the Apple menu; the second is the app menu.
        let names = items.dropFirst().map(title).filter { !$0.isEmpty }
        return "menus of \(quote(name)): " + names.map(quote).joined(separator: " ")
    }
    var trail: [String] = []
    var current: AXUIElement? = nil
    for (i, want) in path.enumerated() {
        guard let hit = match(items, want) else {
            let have = items.map(title).filter { !$0.isEmpty }.prefix(30).map(quote).joined(separator: " ")
            throw Fail("no menu item \(quote(want))" + (trail.isEmpty ? "" : " in " + trail.joined(separator: " › ")) + "; there is: " + have)
        }
        current = hit
        trail.append(title(hit))
        let sub = menuChildren(hit)
        if i == path.count - 1 {
            if !sub.isEmpty, i == 0 || str(attr(hit, "AXRole")) != "AXMenuItem" || !sub.isEmpty {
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
    showAct("click", nil)
    guard AXUIElementPerformAction(item, "AXPress" as CFString) == .success else {
        throw Fail("couldn't click " + trail.joined(separator: " › "))
    }
    return try settleThenLook(pid, "chose " + trail.joined(separator: " › "))
}
