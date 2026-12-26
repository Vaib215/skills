// Test fixture for cute-desktop: every control logs what really reached it to ~/.cute-desktop/fixture.log.
import AppKit

// MARK: log
let logURL = ProcessInfo.processInfo.environment["CUTE_FIXTURE_LOG"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cute-desktop/fixture.log")
try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
FileManager.default.createFile(atPath: logURL.path, contents: Data())  // truncates
let logFile = try! FileHandle(forWritingTo: logURL)
func log(_ s: String) { logFile.write(Data((s + "\n").utf8)) }  // unbuffered

// MARK: controls
final class Button: NSButton {
    var run: (Button) -> Void = { _ in }
    static func make(_ title: String, checkbox: Bool = false, _ run: @escaping (Button) -> Void) -> Button {
        let b = Button()
        b.title = title
        b.setButtonType(checkbox ? .switch : .momentaryPushIn)
        if !checkbox { b.bezelStyle = .rounded }
        b.run = run
        b.target = b
        b.action = #selector(fire)
        return b
    }
    @objc func fire() { run(self) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        log("mouse \(title.lowercased())")
        super.mouseDown(with: event)
    }
}

/// Counts edits per control, so an AXValue write is logged once whether or not AppKit also notifies the delegate.
final class Tracker {
    let key: String
    var edits = 0
    var after: () -> Void = {}
    init(_ key: String) { self.key = key }
    func edited(_ s: String) { edits += 1; log("\(key)=\(s.count)"); after() }
    func axSet(_ body: () -> Void, _ value: () -> String) {
        let n = edits
        body()
        if edits == n { edited(value()) }
    }
}

final class FieldCell: NSTextFieldCell {
    var tracker: Tracker?
    var reported: String?  // when set, what AXValue claims
    override func accessibilityValue() -> Any? { reported ?? super.accessibilityValue() }
    override func setAccessibilityValue(_ v: Any?) {
        guard let t = tracker else { return super.setAccessibilityValue(v) }
        t.axSet({ super.setAccessibilityValue(v) }, { self.stringValue })
    }
}
final class SecureCell: NSSecureTextFieldCell {
    var tracker: Tracker?
    override func setAccessibilityValue(_ v: Any?) {
        guard let t = tracker else { return super.setAccessibilityValue(v) }
        t.axSet({ super.setAccessibilityValue(v) }, { self.stringValue })
    }
}
final class Field: NSTextField, NSTextFieldDelegate {
    override class var cellClass: AnyClass? { get { FieldCell.self } set {} }
    var tracker: Tracker!
    override func accessibilityValue() -> String? { (cell as? FieldCell)?.reported ?? super.accessibilityValue() }
    func controlTextDidChange(_ n: Notification) { tracker.edited(stringValue) }
}
final class SecureField: NSSecureTextField, NSTextFieldDelegate {
    override class var cellClass: AnyClass? { get { SecureCell.self } set {} }
    var tracker: Tracker!
    func controlTextDidChange(_ n: Notification) { tracker.edited(stringValue) }
}
final class ScriptView: NSTextView, NSTextViewDelegate {
    let tracker = Tracker("script")
    func textDidChange(_ n: Notification) { tracker.edited(string) }
    override func setAccessibilityValue(_ v: Any?) {
        tracker.axSet({ super.setAccessibilityValue(v) }, { self.string })
    }
}

/// Drops every other inserted character.
final class LossyFormatter: Formatter {
    var n = 0
    override func string(for obj: Any?) -> String? { obj as? String }
    override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?, for string: String,
                                 errorDescription: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        obj?.pointee = string as NSString
        return true
    }
    override func isPartialStringValid(_ partial: AutoreleasingUnsafeMutablePointer<NSString>,
                                       proposedSelectedRange sel: NSRangePointer?, originalString orig: String,
                                       originalSelectedRange r: NSRange,
                                       errorDescription: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        let new = partial.pointee
        let added = new.length - (orig as NSString).length + r.length
        guard added > 0, r.location + added <= new.length else { return true }
        let range = NSRange(location: r.location, length: added)
        var kept = "", dropped = false
        for c in new.substring(with: range) {
            if n % 2 == 0 { kept.append(c) } else { dropped = true }
            n += 1
        }
        if !dropped { return true }
        partial.pointee = new.replacingCharacters(in: range, with: kept) as NSString
        sel?.pointee = NSRange(location: r.location + (kept as NSString).length, length: 0)
        return false
    }
}

final class Flipped: NSView { override var isFlipped: Bool { true } }

func stack(_ o: NSUserInterfaceLayoutOrientation, _ views: [NSView]) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = o
    s.alignment = o == .vertical ? .leading : .centerY
    s.spacing = 8
    return s
}

// MARK: app
final class App: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []
    var count = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = menu()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in log("key " + Self.name(e)); return e }
        open("Fixture")
    }

    static func name(_ e: NSEvent) -> String {
        var s = ""
        let f = e.modifierFlags
        if f.contains(.command) { s += "cmd+" }
        if f.contains(.control) { s += "ctrl+" }
        if f.contains(.option) { s += "opt+" }
        if f.contains(.shift) { s += "shift+" }
        let special: [UInt16: String] = [36: "return", 76: "enter", 48: "tab", 49: "space", 51: "delete", 53: "escape",
                                         117: "forwarddelete", 123: "left", 124: "right", 125: "down", 126: "up",
                                         115: "home", 119: "end", 116: "pageup", 121: "pagedown"]
        if let k = special[e.keyCode] { return s + k }
        if let t = (e.window ?? NSApp.keyWindow)?.firstResponder as? NSTextView, t.delegate is NSSecureTextField,
           !f.contains(.command) { return s + "*" }
        return s + (e.charactersIgnoringModifiers ?? "?")
    }

    /// Shows a window without activating the app or covering other apps.
    func show(_ w: NSWindow, above: NSWindow? = nil) {
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        windows.append(w)
        if let a = above { w.order(.above, relativeTo: a.windowNumber) } else { w.orderBack(nil) }
        w.makeKey()
    }

    @objc func newWindow() { log("new window"); open("Fixture \(windows.count + 1)") }
    @objc func menuItem(_ i: NSMenuItem) { log(i.title.lowercased()) }

    func menu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, Selector?, String)]) -> NSMenu {
            let m = NSMenu(title: title)
            for (t, a, k) in items { m.addItem(withTitle: t, action: a, keyEquivalent: k) }
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.submenu = m
            bar.addItem(i)
            return m
        }
        _ = add("Cute Fixture", [("Quit Cute Fixture", #selector(NSApplication.terminate(_:)), "q")])
        add("File", [("New Window", #selector(newWindow), "n")]).items[0].target = self
        _ = add("Edit", [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"),
                         ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"),
                         ("Select All", #selector(NSText.selectAll(_:)), "a")])
        let act = #selector(menuItem(_:))
        let test = add("Test", [("Ping", act, ""), ("Close", act, ""), ("Close All", act, ""), ("Greyed", act, "")])
        test.autoenablesItems = false
        test.items.forEach { $0.target = self }
        test.items[3].isEnabled = false
        return bar
    }

    func open(_ title: String) {
        let w = NSWindow(contentRect: NSRect(x: 120, y: 80, width: 620, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = title

        let countLabel = NSTextField(labelWithString: "Count: \(count)")
        let countB = Button.make("Count") { [unowned self] _ in
            log("count"); count += 1; countLabel.stringValue = "Count: \(count)"
        }
        var run = 0
        let generate = Button.make("Generate") { b in
            log(b.title.lowercased())
            run += 1
            if b.title == "Cancel" { b.title = "Generate"; return }
            b.title = "Cancel"
            let mine = run
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if run == mine { b.title = "Regenerate" } }
        }
        let slow = Button.make("Slow") { _ in Thread.sleep(forTimeInterval: 2.5); log("slow") }
        let off = Button.make("Off") { _ in log("off") }
        off.isEnabled = false
        let pair = stack(.horizontal, [Button.make("Left") { _ in log("left") }, Button.make("Right") { _ in log("right") }])
        let swap = Button.make("Swap") { _ in
            log("swap")
            let first = pair.arrangedSubviews[0]
            pair.removeArrangedSubview(first)
            first.removeFromSuperview()
            pair.addArrangedSubview(first)
        }
        let buy = Button.make("Buy basic") { b in log(b.title.lowercased()) }
        let relabel = Button.make("Relabel") { _ in log("relabel"); buy.title = "Buy premium" }

        let people = ["Alice", "Bob", "Carol"].map { name -> NSView in
            let row = stack(.horizontal, [NSTextField(labelWithString: name)])
            row.addArrangedSubview(Button.make("Delete") { [unowned row] _ in
                log("delete \(name)"); row.removeFromSuperview()
            })
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.group)
            return row
        }

        let subscribe = Button.make("Subscribe", checkbox: true) { b in log("subscribe \(b.state == .on ? "on" : "off")") }
        let stuck = Button.make("Stuck", checkbox: true) { b in log("stuck"); b.state = .off }
        let volume = NSSlider(value: 50, minValue: 0, maxValue: 100, target: self, action: #selector(slid(_:)))
        volume.setAccessibilityLabel("Volume")
        volume.widthAnchor.constraint(equalToConstant: 200).isActive = true
        let dialog = Button.make("Dialog") { [unowned self, unowned w] _ in log("dialog"); openDialog(over: w) }

        let left = stack(.vertical, [
            Button.make("Silent") { _ in log("silent") },
            stack(.horizontal, [countB, countLabel]),
            stack(.horizontal, [generate, slow, off]),
            stack(.horizontal, [swap, pair]),
            stack(.horizontal, [relabel, buy]),
        ] + people + [subscribe, stuck, NSTextField(labelWithString: "Volume"), volume, dialog])

        func setup(_ f: NSTextField, _ label: String) {
            f.isEditable = true; f.isSelectable = true; f.isBezeled = true; f.drawsBackground = true
            f.cell?.isScrollable = true
            f.cell?.usesSingleLineMode = true
            f.cell?.sendsActionOnEndEditing = false
            f.setAccessibilityLabel(label)
            f.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        func field(_ label: String, _ value: String = "") -> Field {
            let f = Field(frame: .zero)
            setup(f, label)
            f.stringValue = value
            f.tracker = Tracker(label.lowercased())
            (f.cell as! FieldCell).tracker = f.tracker
            f.delegate = f
            return f
        }
        let secret = SecureField(frame: .zero)
        setup(secret, "Secret")
        secret.tracker = Tracker("secret")
        (secret.cell as! SecureCell).tracker = secret.tracker
        secret.delegate = secret
        let lossy = field("Lossy")
        lossy.formatter = LossyFormatter()
        let lag = field("Slow field")
        let lagCell = lag.cell as! FieldCell
        lagCell.reported = ""
        lag.tracker.after = { [unowned lag] in
            let s = lag.stringValue
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { lagCell.reported = s }
        }

        func scroll(_ doc: NSView, _ h: CGFloat) -> NSScrollView {
            let s = NSScrollView(frame: NSRect(x: 0, y: 0, width: 260, height: h))
            s.hasVerticalScroller = true
            s.borderType = .bezelBorder
            s.documentView = doc
            s.widthAnchor.constraint(equalToConstant: 260).isActive = true
            s.heightAnchor.constraint(equalToConstant: h).isActive = true
            return s
        }
        let script = ScriptView(frame: NSRect(x: 0, y: 0, width: 240, height: 110))
        script.isRichText = false
        script.allowsUndo = true
        script.isVerticallyResizable = true
        script.autoresizingMask = [.width]
        script.string = "old script"
        script.delegate = script
        script.setAccessibilityLabel("Script")
        let lines = Flipped(frame: NSRect(x: 0, y: 0, width: 240, height: 60 * 20))
        for i in 1...60 {
            let t = NSTextField(labelWithString: "Line \(i)")
            t.frame = NSRect(x: 6, y: (i - 1) * 20, width: 200, height: 18)
            lines.addSubview(t)
        }
        let right = stack(.vertical, [
            NSTextField(labelWithString: "Name"), field("Name", "old value"),
            NSTextField(labelWithString: "Secret"), secret,
            NSTextField(labelWithString: "Script"), scroll(script, 110),
            NSTextField(labelWithString: "Lossy"), lossy,
            NSTextField(labelWithString: "Slow field"), lag,
            scroll(lines, 260),
        ])

        let root = stack(.horizontal, [left, right])
        root.alignment = .top
        root.spacing = 24
        root.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
        ])
        w.contentView = content
        w.setContentSize(NSSize(width: 620, height: 760))
        show(w)
    }

    @objc func slid(_ s: NSSlider) { log("volume=\(Int(s.doubleValue))") }

    func openDialog(over parent: NSWindow) {
        let d = NSWindow(contentRect: NSRect(x: 300, y: 400, width: 260, height: 100),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        d.title = "Dialog"
        let ok = Button.make("OK") { [unowned d] _ in log("ok"); d.close() }
        ok.frame = NSRect(x: 90, y: 34, width: 80, height: 32)
        d.contentView!.addSubview(ok)
        show(d, above: parent)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = App()
app.delegate = delegate
app.run()
