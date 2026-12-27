// cute-desktop: fast, compact computer use for small models. This file is the command line:
// options, chains, and the one-line verdict every action ends with.
//   core.swift reads the screen · act.swift acts on it · menu/ocr/see/overlay/tell are what they say
import AppKit
import ApplicationServices

let HELP = """
cute-desktop: see and use Mac apps. Each element in a look has a number.
  open <app|url|path>      open an app, a url, or a file (~/Downloads/x.pdf [--with Preview]), then look
  look [n]                 show the current window; with n, expand element n (…+N = hidden items)
  see [screen]             look + a screenshot with the element numbers drawn on it (window, or the whole screen)
  find "text"              only the elements with that name, wherever they are in the window
  wait "text" [secs]       wait until it shows up and isn't greyed out (30 s), then look; --gone: until it goes away
  click <n|"name">         press a button/link/row/checkbox, then look; a name must match exactly one thing
                           (if a button is itself named "7", @7 means number 7)
  type [n] "text" [press <keys>…]  replace the text of field n (or type at the cursor), check it, then press keys
                           e.g. type 17 "dark mode" press return
  key <combo>… [xN]        keys in one step: "key return", "key cmd+w", "key backspace x4", "key down down return"
  scroll [n] up|down [k]   scroll the area holding n (or the middle of the window) k screenfuls, then look
  set <n> <value|50%|on|off>  set a slider/stepper, or switch a checkbox on/off
  menu [name…]             the app's menu bar: "menu" lists menus, "menu File" lists File, "menu File "Open Recent"" goes deeper,
                           and naming a final item clicks it: menu File "New Window"
  look menubar             menu bar items (Control Center, Wi-Fi, battery…); click one to open it
  read <n>                 full text of element n
  ocr                      read the window's text from a screenshot, for apps that show little in look
  screen on|off|take|give  our own invisible screen; take/give move the current window to it and back
  windows [all]            the app's windows with their ids, for --window
  apps / quit <app>        running apps / quit one (exact name)
Showing the user (draws on their screen):
  point <n> "text"  highlight <n> [n…]  spotlight <n>  note "text"  tell "text"  clear
  guide <n> "text"         point at n and wait for the user to do it; prints the new screen (teach step by step)
Chain steps with "then" (ids from the current look): click 5 then type 7 "hi" then key return
Every action is sent once, never repeated, and the first line says how it went:
  done: it worked (exit 0)   not sent: nothing happened, safe to retry (exit 1)
  unsure: sent, but no sign that it worked; check before repeating (exit 2)
Options: --app <name> (or "front") the app to use; --window <id> one window of it; --all every line; --json
  --front bring the app forward (needed by apps that ignore background keys); the default is to stay in the background
  --direct click the spot itself, for buttons that accept a press and do nothing; --by-text the same, but where
    the element's words are on a screenshot; neither moves the pointer. --force-mouse is the real mouse (last resort)
  open <app> --own-screen: start it on an invisible screen of our own, out of the user's sight
  open <url> --profile <name>: in a Chrome of our own, with its own windows and sign-ins (kept between runs)
  -- before a text that looks like an option or a command: type 7 -- "then"
"""

// MARK: - reading the command line

struct Step { var cmd: String; var args: [String] }

struct Options {
    var app: String? = nil, window: UInt32? = nil, with: String? = nil, seconds: Double? = nil
    var json = false, front = false, bg = false, all = false, time = false, gone = false, mouse = false, byText = false, direct = false, ownScreen = false, profile: String? = nil
}

let COMMANDS: Set<String> = ["open", "look", "see", "find", "wait", "click", "type", "key", "keys", "press", "scroll", "set", "menu", "menubar", "read", "ocr",
                             "windows", "apps", "quit", "point", "highlight", "spotlight", "note", "tell", "clear", "guide", "raw", "help", "screen", "overlay-daemon", "screen-daemon"]
/// Commands that do something to an app: when they fail before that, nothing was sent.
let ACTIONS: Set<String> = ["open", "click", "type", "key", "keys", "press", "scroll", "set", "menu", "quit", "screen"]

/// Left to right, so words inside a text ("then", "press", "--bg") are never mistaken for commands.
func parse(_ argv: [String]) throws -> ([Step], Options) {
    var o = Options(), steps: [Step] = [], i = 0
    func option() throws -> Bool {
        func value() throws -> String {
            guard i + 1 < argv.count else { throw Fail("\(argv[i]) needs a value") }
            i += 1
            return argv[i]
        }
        switch argv[i] {
        case "--app": o.app = try value()
        case "--window":
            let v = try value()
            guard let w = UInt32(v), w > 0 else { throw Fail("--window needs an id from: cute-desktop windows") }
            o.window = w
        case "--with": o.with = try value()
        case "--for", "--timeout":
            let name = argv[i], v = try value()
            guard let s = Double(v), s >= 0, s.isFinite else { throw Fail("\(name) needs a number of seconds") }
            o.seconds = s
        case "--json": o.json = true
        case "--front": o.front = true
        case "--bg": o.bg = true
        case "--all": o.all = true
        case "--time": o.time = true
        case "--gone": o.gone = true
        case "--force-mouse": o.mouse = true
        case "--by-text": o.byText = true
        case "--direct": o.direct = true
        case "--profile": o.profile = try value()
        case "--own-screen": o.ownScreen = true
        default: return false
        }
        i += 1
        return true
    }
    /// Is the "then" at `at` a new step, or a word?
    func startsStep(_ at: Int) -> Bool { at < argv.count && argv[at] == "then" && at + 1 < argv.count && (COMMANDS.contains(argv[at + 1]) || argv[at + 1].hasPrefix("--")) }
    while i < argv.count {
        if try option() { continue }
        var step = Step(cmd: argv[i], args: [])
        i += 1
        let spoken: [String: Int] = ["type": 0, "point": 1, "guide": 1, "note": 0, "tell": 0, "find": 0, "wait": 0]   // numbers before the text
        if let lead = spoken[step.cmd] {
            while i < argv.count, try option() {}
            // "type 7 --all", "type 7 then …": is 7 the text or the field? A wrong guess types something wrong.
            if step.cmd == "type", i + 1 < argv.count, Int(argv[i]) != nil, startsStep(i + 1) || (argv[i + 1].hasPrefix("--") && argv[i + 1] != "--") {
                throw Fail("not clear whether \(argv[i]) is a field or the text. For the text: type -- \(argv[i]). For field \(argv[i]): type \(argv[i]) -- \"\(clip(argv[i + 1], 30))\". Options go before the command")
            }
            if step.cmd == "type", i + 1 < argv.count, Int(argv[i]) != nil, !startsStep(i + 1), !["press", "key", "keys"].contains(argv[i + 1]) || argv.count == i + 2 {
                step.args.append(argv[i]); i += 1
            } else {
                for _ in 0..<lead where i < argv.count { step.args.append(argv[i]); i += 1 }
            }
            if i < argv.count, argv[i] == "--" { i += 1 }
            if i < argv.count, step.args.count < 2, !(step.args.count == 1 && startsStep(i) && step.cmd != "type") { step.args.append(argv[i]); i += 1 }
        }
        while i < argv.count {
            if startsStep(i) { break }
            if argv[i] == "--" { i += 1; if i < argv.count { step.args.append(argv[i]); i += 1 }; continue }
            if try option() { continue }
            step.args.append(argv[i]); i += 1
        }
        if i < argv.count { i += 1 }   // the "then"
        steps.append(step)
    }
    return (steps, o)
}

func num(_ s: String?) throws -> Int {
    guard let s, let n = Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "@#"))) else { throw Fail("expected an element number" + (s.map { ", not \(quote($0))" } ?? "")) }
    return n
}

var appArg: String? = nil
var openWith: String? = nil
var forSeconds: Double? = nil
var goneArg = false

/// A number belongs to the screen it was read from: with --app or --window naming another one, stop.
func checkNumbers() throws {
    let st = loadState()
    if let appArg, try targetPid(appArg) != st.pid { throw Fail("those numbers are from \(quote(st.app)); run look --app \(quote(appArg)) and use its numbers") }
    if let w = pinnedWid, let have = st.wid, have > 0, have != w, !st.refs.isEmpty { throw Fail("those numbers are from another window; run look --window \(w)") }
}

func runCommand(_ cmd: String, _ rest: [String]) throws -> String {
    switch cmd {
    case "see":
        let whole = rest.first == "screen"
        // The whole screen is about what's in front, not the app from the last call.
        return try see(pid: try (whole && appArg == nil ? frontPid() : nil) ?? targetPid(appArg), wholeScreen: whole)
    case "look" where rest.first == "menubar", "menubar":
        return lookMenubar()
    case "look":
        if let first = rest.first { try checkNumbers(); return try look(pid: 0, rootId: try num(first)) }
        return try look(pid: try targetPid(appArg))
    case "find":
        guard let text = rest.first else { throw Fail("find what?") }
        return try find(rest.count == 1 ? text : rest.joined(separator: " "), pid: try targetPid(appArg))
    case "wait":
        guard let text = rest.first else { throw Fail("usage: wait \"text\" [seconds]") }
        if rest.count == 1, !goneArg, let pause = Double(text), pause >= 0, pause <= 600 {   // wait 3: just that long
            usleep(UInt32(pause * 1_000_000))
            return quietSettle ? "waited \(text) s" : try look(pid: try targetPid(appArg))
        }
        let secs = try forSeconds ?? (rest.count > 1 ? { guard let s = Double(rest[1]), s >= 0, s.isFinite else { throw Fail("wait \"text\" [seconds]: put the text in quotes") }; return s }() : 30)
        return try waitFor(text, min(secs, 3600), gone: goneArg, pid: try targetPid(appArg, input: true))
    case "open":
        guard !rest.isEmpty else { throw Fail("open what?") }
        return try open(rest.joined(separator: " "))
    case "click":
        guard let first = rest.first else { throw Fail("click what? a number from look, or a name") }
        if rest.count == 1, let n = try? num(first) { explicitId = "@#".contains(first.first!); try checkNumbers(); return try click(n) }
        return try clickNamed(rest.joined(separator: " "), pid: try targetPid(appArg, input: true))
    case "type":
        // type [n] "text" [press <combo>…]   e.g. type 17 "dark mode" press return
        guard !rest.isEmpty else { throw Fail("usage: type [n] \"text\" [press <keys>]") }
        var words = rest
        var after: [String] = []
        let textAt = words.count > 1 && Int(words[0]) != nil && !(["press", "key", "keys"].contains(words[1]) && words.count > 2) ? 1 : 0
        if words.count > textAt + 1 {
            guard ["press", "key", "keys"].contains(words[textAt + 1]), words.count > textAt + 2 else {
                throw Fail("put the text in quotes: type \(textAt == 1 ? words[0] + " " : "")\"\(clip(words[textAt...].joined(separator: " "), 40))\"")
            }
            after = Array(words[(textAt + 2)...]); words = Array(words[...textAt])
        }
        if textAt == 1 { try checkNumbers(); return try type(Int(words[0]), words[1], then: after) }
        return try type(nil, words[0], then: after)
    case "key", "keys", "press":
        // key <combo> [<combo>…] [xN]   e.g. "key backspace x4", "key down down return"
        var combos = rest
        var times = 1
        if combos.count > 1, let last = combos.last, let mark = last.first, "xX×*".contains(mark),
           let n = Int(last.dropFirst()), n > 0 { times = min(n, 100); combos.removeLast() }
        guard !combos.isEmpty else { throw Fail("key what?") }
        return try pressKeys(combos, times: times, pid: try targetPid(appArg, input: true))
    case "scroll":
        var r = rest
        var id: Int? = nil
        if let f = r.first, Int(f) != nil { id = try num(f); r.removeFirst(); try checkNumbers() }
        if r.count > 1, Int(r[1]) == nil { throw Fail("scroll \(r[0]) how many screenfuls? not \(quote(r[1]))") }
        return try scroll(id, r.first ?? "down", r.count > 1 ? Int(r[1]) ?? 1 : 1)
    case "point":
        guard let first = rest.first else { throw Fail("usage: point <n> \"text\"") }
        return try annotate("point", ids: [try num(first)], text: rest.dropFirst().joined(separator: " "), seconds: forSeconds)
    case "highlight":
        guard !rest.isEmpty else { throw Fail("usage: highlight <n> [n…]") }
        return try annotate("highlight", ids: try rest.map { try num($0) }, text: nil, seconds: forSeconds)
    case "spotlight":
        guard !rest.isEmpty else { throw Fail("usage: spotlight <n>") }
        return try annotate("spotlight", ids: try rest.map { try num($0) }, text: nil, seconds: forSeconds)
    case "note":
        guard !rest.isEmpty else { throw Fail("usage: note \"text\"") }
        return try annotate("note", ids: [], text: rest.joined(separator: " "), seconds: forSeconds)
    case "guide":
        guard let first = rest.first else { throw Fail("usage: guide <n> \"text\"") }
        return try guide(try num(first), rest.dropFirst().joined(separator: " "), timeout: forSeconds ?? 90)
    case "tell":
        return try tell(rest.joined(separator: " "), seconds: forSeconds)
    case "clear":
        try sendOverlay(OverlayCmd(op: "clear"), start: false)
        return "cleared"
    case "overlay-daemon":
        runOverlayDaemon()
    case "screen-daemon": runScreenDaemon()
    case "screen":
        return try screenCommand(rest.first ?? "", pid: try targetPid(appArg, input: true))
    case "menu":
        return try menu(rest, pid: try targetPid(appArg, input: rest.count > 1))
    case "ocr":
        return try ocrLook(pid: try targetPid(appArg))
    case "set":
        guard rest.count == 2 else { throw Fail("usage: set <n> <value|on|off|50%>") }
        try checkNumbers()
        return try setValue(try num(rest[0]), rest[1])
    case "read":
        try checkNumbers()
        return try read(try num(rest.first))
    case "windows":
        return listWindows(rest.first == "all" ? regularApps().map { $0.processIdentifier } : [try targetPid(appArg)])
    case "apps":
        if let i = rest.firstIndex(of: "--since"), i + 1 < rest.count, let t = Double(rest[i + 1]) {
            // bundle ids of apps launched after a unix time (used to clean up after test tasks)
            return regularApps().filter { ($0.launchDate?.timeIntervalSince1970 ?? 0) > t }.compactMap { $0.bundleIdentifier }.joined(separator: "\n")
        }
        return apps()
    case "quit":
        guard !rest.isEmpty else { throw Fail("quit what?") }
        return try quit(rest.joined(separator: " "))
    case "raw":  // debugging: every node as read
        guard let win = windowOf(appElement(try targetPid(appArg))) else { throw Fail("no window") }
        var reader = Reader()
        var lines: [String] = []
        func dump(_ n: Node, _ d: Int) {
            lines.append(String(repeating: " ", count: d) + "\(n.path.last ?? -1) \(n.role)/\(n.sub) t=\(quote(n.title)) d=\(quote(n.desc)) v=\(quote(clip(n.value ?? "", 40)))")
            n.kids.forEach { dump($0, d + 1) }
        }
        if let t = reader.read(win) { dump(t, 0) }
        return lines.joined(separator: "\n")
    case "help", "--help", "-h":
        return HELP
    default:
        throw Fail("unknown command \(quote(cmd))\n" + HELP)
    }
}

// MARK: - printing the result

var jsonOut = false

func jsonElements() -> [[String: Any]] {
    if let s = lastSnap {
        return s.ids.map { id, it in
            let n = it.node
            var e: [String: Any] = ["id": id, "role": it.role, "label": it.label, "enabled": n.enabled]
            if let v = n.value, !v.isEmpty, it.role != "password" { e["value"] = v }
            if !it.hint.isEmpty { e["hint"] = it.hint }
            if n.selected || it.selected { e["selected"] = true }
            if ONOFF_ROLES.contains(it.role) { e["on"] = n.value == "1" }
            if it.collapsed > 0 { e["hidden"] = it.collapsed }
            if let f = n.frame, [f.minX, f.minY, f.width, f.height].allSatisfy(\.isFinite) { e["frame"] = [f.minX, f.minY, f.width, f.height].map { Int($0) } }
            return e
        }
    }
    return []
}

/// Print and leave. `text` starts with its verdict ("done: …") when the command was an action.
func finish(_ text: String, ok: Bool = true) -> Never {
    let code: Int32 = ok ? (outcome == .done ? 0 : outcome == .unsure ? 2 : 1) : (outcome == .unsure ? 2 : 1)
    if jsonOut {
        var head = text.components(separatedBy: "\n")
        var o: [String: Any] = ["status": ok || outcome != .done ? outcome.rawValue : "error", "safe_to_retry": outcome == .notSent || (!ok && outcome == .done)]
        let st = loadState()
        if let i = head.firstIndex(where: { $0.hasPrefix("app \"") }) { o["screen"] = head[i...].joined(separator: "\n"); head = Array(head[..<i]) }
        o["message"] = head.joined(separator: "\n")
        if let saveProblem { o["warning"] = saveProblem }
        if lastSnap != nil {
            o["app"] = st.app; o["pid"] = Int(st.pid)
            o["window"] = ["id": Int(st.wid ?? 0), "title": st.window]
            o["elements"] = jsonElements()
        } else if !st.refs.isEmpty, text.contains("(ocr)") || text.hasPrefix("menu bar") {
            o["elements"] = st.refs.compactMap { k, r -> [String: Any]? in
                guard let id = Int(k) else { return nil }
                var e: [String: Any] = ["id": id, "role": r.root == "ocr" ? "text" : "extra", "label": r.l]
                if let f = r.f { e["frame"] = f.map { Int($0) } }
                return e
            }.sorted { ($0["id"] as! Int) < ($1["id"] as! Int) }
        }
        if let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) { print(String(decoding: d, as: UTF8.self)) }
    } else {
        print(text)
        if let saveProblem { print("(\(saveProblem))") }
    }
    if showTime { FileHandle.standardError.write("\(Int(Date().timeIntervalSince(t0) * 1000)) ms\n".data(using: .utf8)!) }
    exit(code)
}

/// What to say when a command stopped: whether anything had gone out is the part that matters.
func verdict(_ e: Error, action: Bool) -> String {
    let msg = (e as? Fail)?.msg ?? "\(e)"
    if sent { outcome = .unsure; return "unsure: " + msg }
    if action { outcome = .notSent; return "not sent: " + msg }
    return "error: " + msg
}

/// The numbers are out of date: hand over the new ones right away instead of asking for another look.
func freshScreen(_ e: Error) -> String {
    guard (e as? Fail)?.stale == true else { return "" }
    // No app on record: the one in front is the user's own business, not a fresh copy of what was asked for.
    // `input` refuses it too when the app on record has quit.
    if strictBackground, appArg == nil, loadState().pid <= 0 { return "; run look --app <name> first" }
    guard let pid = try? targetPid(appArg, input: true), let s = try? look(pid: pid) else { return "" }
    return "\nThe screen now (use these numbers):\n" + s
}

let t0 = Date()
var showTime = false
if !["overlay-daemon", "screen-daemon"].contains(CommandLine.arguments.dropFirst().first ?? "") { installStopHandlers() }
// One busy app must not stall us: give up on any single question after 1.5 s (the default is 6).
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.5)

var steps: [Step] = []
do {
    let opts: Options
    (steps, opts) = try parse(Array(CommandLine.arguments.dropFirst()))
    jsonOut = opts.json; showTime = opts.time; appArg = opts.app; openWith = opts.with; forSeconds = opts.seconds; goneArg = opts.gone
    if opts.all { budget = 100_000 }
    let frontEnv = ProcessInfo.processInfo.environment["CUTE_DESKTOP_FRONT"] == "1"
    forceMouse = opts.mouse; byText = opts.byText; directArg = opts.direct; ownScreenArg = opts.ownScreen; profileArg = opts.profile
    explicitBackground = opts.bg
    if opts.bg, forceMouse || opts.front { throw Fail("--bg can't be combined with --front or --force-mouse") }
    strictBackground = opts.bg || !(opts.front || frontEnv)
    mouseAllowed = !opts.bg && (forceMouse || frontEnv)
    if steps.isEmpty || ["help", "--help", "-h"].contains(steps[0].cmd) { print(HELP); exit(0) }
    guard AXIsProcessTrusted() else { throw Fail("needs Accessibility permission for this terminal/app (System Settings → Privacy & Security → Accessibility)") }
    if screenLocked(), !steps.allSatisfy({ ["apps", "clear", "screen-daemon", "overlay-daemon"].contains($0.cmd) }) { throw Fail("the Mac is locked; unlock it first") }
    if let w = opts.window {
        guard let p = pidOfWindow(w) else { throw Fail("no window \(w); run: cute-desktop windows") }
        if let a = appArg, try targetPid(a) != p { throw Fail("window \(w) doesn't belong to \(quote(a))") }
        pinnedWid = w
        var st = loadState()
        if st.pid != p || st.wid != w { st.refs = [:]; st.next = 1; st.screen = "" }
        st.pid = p; st.wid = w; st.pinned = true
        st.app = NSRunningApplication(processIdentifier: p).map(appName) ?? ""
        st.front = frontPid(); st.at = Date().timeIntervalSince1970
        saveState(st)
    } else {
        // Stay on a window chosen earlier, while it exists and the app hasn't been named again.
        let st = loadState()
        if st.pinned == true, appArg == nil, let w = st.wid, w > 0, pidOfWindow(w) == st.pid { pinnedWid = w }
    }
} catch {
    finish(verdict(error, action: steps.first.map { ACTIONS.contains($0.cmd) } ?? false), ok: false)
}

if steps.count == 1 {
    let step = steps[0]
    do {
        let out = try runCommand(step.cmd, step.args)
        rememberFront()
        finish(out)
    } catch {
        let v = verdict(error, action: ACTIONS.contains(step.cmd))
        let screen = freshScreen(error)
        rememberFront()
        finish(v + screen, ok: false)
    }
}

// Several steps in one call: `click 5 then type 7 "hi" then key return`. Ids all come from the look
// before the chain; only the last step prints the new screen.
do {
    // Every number in the chain must be on the current screen, or nothing runs: numbers from an older
    // look, or after a step that renumbers everything, would hit unrelated things.
    let refs = loadState().refs
    var renumbered: String? = nil
    for (i, step) in steps.enumerated() {
        guard COMMANDS.contains(step.cmd) else { throw Fail("step \(i + 1): unknown command \(quote(step.cmd)); nothing was done") }
        let numbered = ["click", "type", "set", "scroll", "read", "look", "point", "highlight", "spotlight", "guide"].contains(step.cmd)
        if numbered, let n = step.args.first.flatMap({ Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "@#"))) }), !(step.cmd == "type" && step.args.count == 1) {
            if let renumbered { throw Fail("step \(i + 1) uses number \(n), but \(quote(renumbered)) before it makes new numbers; nothing was done. Send it in a separate call, or click by name") }
            if refs[String(n)] == nil { throw Fail("step \(i + 1) uses \(n), which isn't on the current screen; nothing was done", stale: true) }
        }
        if step.cmd == "type" || step.cmd == "key", let at = step.args.lastIndex(where: { ["press", "key"].contains($0) }), step.cmd == "type", at > 0, at + 1 < step.args.count {
            for k in step.args[(at + 1)...] { _ = try parseKey(k) }
        }
        if ["key", "keys", "press"].contains(step.cmd) { for k in step.args where !(k.count > 1 && "xX×*".contains(k.first!) && Int(k.dropFirst()) != nil) { _ = try parseKey(k) } }
        if ["open", "ocr", "see", "menubar"].contains(step.cmd) || step.cmd == "look" && Int(step.args.first ?? "") == nil { renumbered = step.cmd }
    }
} catch {
    let v = verdict(error, action: true)
    finish(v + freshScreen(error), ok: false)
}
var lines: [String] = []
var sentBefore = false
chainActive = true
for (i, step) in steps.enumerated() {
    quietSettle = i < steps.count - 1
    chainFirstStep = i == 0
    sent = false
    outcome = .done
    var stop: String? = nil
    var screen = ""
    do {
        let o = try runCommand(step.cmd, step.args)
        lines.append(quietSettle && ACTIONS.contains(step.cmd) ? String(o.split(separator: "\n").first ?? "") : o)
        // Carrying on after an unproven step is how a message goes to the wrong person.
        if outcome == .unsure, quietSettle { stop = "" }
    } catch {
        stop = verdict(error, action: ACTIONS.contains(step.cmd))
        screen = freshScreen(error)
    }
    if let stop {
        if !stop.isEmpty { lines.append("step \(i + 1) (\(step.cmd)) \(stop)") }
        if quietSettle { lines.append("(stopped here: the \(steps.count - i - 1) step\(steps.count - i == 2 ? "" : "s") after it didn't run" + (sentBefore ? "; the ones before it did, so don't resend the whole chain)" : ")")) }
        quietSettle = false
        endChainFocus()
        if screen.isEmpty, let pid = try? targetPid(appArg, input: true), let l = try? look(pid: pid) { screen = "\n" + l }
        if sentBefore || sent { outcome = .unsure }
        rememberFront()
        finish(lines.joined(separator: "\n") + screen, ok: false)
    }
    sentBefore = sentBefore || sent
}
endChainFocus()
rememberFront()
finish(lines.joined(separator: "\n"))
