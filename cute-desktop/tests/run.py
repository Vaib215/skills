#!/usr/bin/env python3
"""End-to-end checks against the fixture app, which logs what really reached it.
usage: tests/run.py <cute-desktop binary> <dir with "Cute Fixture.app"> [--front]
Each part runs at the same time as the others, against its own copy of the fixture. All in the background, except
with --front, which afterwards takes over the mouse and focus for a few seconds."""
import json, os, plistlib, re, shutil, subprocess, sys, tempfile, time

BIN, DIR = map(os.path.abspath, sys.argv[1:3])
PARTS = ["clicks", "element", "typing", "values", "chains", "windows"]
if "--part" not in sys.argv:
    def start(part): return subprocess.Popen([sys.executable, __file__, BIN, DIR, "--part", part], stdout=subprocess.PIPE, text=True)
    bad = 0; t = time.time()
    for group in [PARTS] + ([["front"]] if "--front" in sys.argv else []):
        for part, p in [(x, start(x)) for x in group]:
            print(f"== {part}\n{p.communicate()[0].strip()}", flush=True); bad += p.returncode != 0
    print(f"\n{'ALL PASSED' if not bad else str(bad) + ' PARTS FAILED'} in {time.time() - t:.0f} s")
    sys.exit(bad != 0)

PART = sys.argv[sys.argv.index("--part") + 1]
APP = "Fixture " + PART
TMP = tempfile.mkdtemp(prefix="cute-test-")
LOG, STATE = os.path.join(TMP, "log"), os.path.join(TMP, "state.json")
PATH = os.path.join(TMP, APP + ".app")
shutil.copytree(os.path.join(DIR, "Cute Fixture.app"), PATH)
with open(PATH + "/Contents/Info.plist", "rb") as f: info = plistlib.load(f)
info.update(CFBundleName=APP, CFBundleIdentifier="com.vaib215.cutefixture." + PART)
with open(PATH + "/Contents/Info.plist", "wb") as f: plistlib.dump(info, f)
subprocess.run(["codesign", "--force", "--sign", "-", PATH], capture_output=True, check=True)
ENV = dict(os.environ, CUTE_DESKTOP_WORKER="test-" + PART, CUTE_DESKTOP_STATE=STATE, CUTE_DESKTOP_SHOW="0")
ENV.pop("CUTE_DESKTOP_FRONT", None)
fails = []; count = 0; times = []

def cute(*a):
    t = time.time()
    p = subprocess.run([BIN, *a], capture_output=True, text=True, env=ENV, timeout=60)
    times.append((time.time() - t, " ".join(a)[:50]))
    return p.returncode, p.stdout.strip()

def log(): return open(LOG).read().splitlines()
def since(n): time.sleep(0.05); return log()[n:]
def ids():
    out = cute("look", "--app", APP)[1]
    return out, {m[3] + (f"/{m[4]}" if m[4] else ""): m[1] for m in re.finditer(r'^\s*(\d+) (\w+) "([^"]*)"(?: \((\w+)\))?', out, re.M)}

def check(name, ok, detail=""):
    global count
    count += 1
    if not ok: fails.append(name)
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f"\n     {str(detail)[:700]}"), flush=True)

def stop(): subprocess.run(["pkill", "-f", PATH + "/Contents/MacOS/"])
def restart():
    stop(); time.sleep(0.4)
    subprocess.run(["open", "-g", "--env", "CUTE_FIXTURE_LOG=" + LOG, PATH])
    for _ in range(40):   # until it's up and complete
        time.sleep(0.25); out, i = ids()
        if "Script" in i: return out, i
    sys.exit("the fixture didn't start: " + out)

def front(): return re.findall(r"^(.*) \(front\)$", cute("apps")[1], re.M)
front0 = front()
CB = "clipboard before the test"
saved = subprocess.run(["pbpaste"], capture_output=True).stdout
try:
    out, i = restart()
    if PART == "clicks":
        n = len(log()); c, o = cute("click", i["Silent"])
        time.sleep(1); check("silent button: one press, unsure, exit 2", since(n) == ["silent"] and c == 2 and o.startswith("unsure:"), (c, o[:200], since(n)))
        n = len(log()); c, o = cute("click", i["Count"])
        check("visible button: one press, done, exit 0", since(n) == ["count"] and c == 0 and o.startswith("done:") and '"Count: 1"' in o, (c, o, since(n)))
        n = len(log()); c, o = cute("click", i["Slow"]); time.sleep(3)
        check("app too busy to answer: one press, never 'not sent'", since(n) == ["slow"] and c in (0, 2), (c, o[:200], since(n)))
        out, i = ids(); n = len(log()); r = [cute("click", "Count", "--direct") for _ in range(5)]
        check("clicks inside a background window: each arrives once", since(n) == ["mouse count", "count"] * 5 and all(c == 0 for c, _ in r), (r[0], since(n)))
        n = len(log()); c, o = cute("click", i["Off"])
        check("disabled button: not sent, exit 1", since(n) == [] and c == 1 and o.startswith("not sent:"), (c, o))

    if PART == "element":
        n = len(log()); cute("click", i["Relabel"]); _, j = i, i
        c, o = cute("click", i["Buy basic"]) if "Buy basic" in i else (None, "")
        # (the click above printed new numbers; go back to stale ones on purpose)
        out, i = ids()
        check("renamed button is listed", "Buy premium" in i or "Buy basic" in i, out)
        out, i = restart()
        stale = json.load(open(STATE))
        def act_stale(change, target):
            cute(*change); st = STATE
            now = json.load(open(st)); json.dump(dict(stale, at=now.get("at"), front=now.get("front")), open(st, "w"))
            n = len(log()); c, o = cute("click", target); return c, o, since(n)
        c, o, l = act_stale(("click", i["Relabel"]), i["Buy basic"])
        check("label changed in place: refused, new screen given", c == 1 and l == [] and "Buy premium" in o and "app \"" in o, (c, o[:300], l))
        out, i = restart(); stale = json.load(open(STATE))
        c, o, l = act_stale(("click", i["Swap"]), i["Left"])
        check("element moved: follows it by name", l == ["left"], (c, o[:300], l))
        out, i = restart(); stale = json.load(open(STATE))
        c, o, l = act_stale(("click", i["Delete/Alice"]), i["Delete/Alice"])
        check("row gone: its Delete doesn't hit the next row", l == [] and c == 1, (c, o[:300], l))
        stale2 = i["Delete/Carol"]
        st = STATE; now = json.load(open(st)); json.dump(dict(stale, at=now["at"], front=now["front"]), open(st, "w"))
        n = len(log()); c, o = cute("click", stale2)
        check("row moved up: its Delete still means that row", since(n) == ["delete Carol"], (c, o[:300], since(n)))

    if PART == "typing":
        subprocess.run(["pbcopy"], input=CB.encode())
        c, o = cute("type", i["Name"] if "Name" in i else "0", "hello world")
        check("short text replaces the field", c == 0 and 'field "Name" = "hello world"' in o, (c, o[:900]))
        big = "".join(f"Line {k}: the quick brown fox — “jumps” 🦊.\n" for k in range(60))
        out, i = ids(); t = time.time(); c, o = cute("type", i["Script"], big); dt = time.time() - t
        r = cute("read", re.search(r'(\d+) textarea', o)[1])[1] if re.search(r'(\d+) textarea', o) else ""
        check(f"long text goes in exactly once ({len(big)} chars, {dt:.1f} s)", c == 0 and r.count("Line 7:") == 1 and "old script" not in r and r.count("🦊") == 60, (c, o[:300], len(r)))
        check("clipboard is as it was", subprocess.run(["pbpaste"], capture_output=True, text=True).stdout == CB)
        out, i = ids(); c, o = cute("type", i["Lossy"], "abcdefgh", "press", "return")
        check("field that drops letters: unsure, not retyped, return not pressed", c == 2 and "Didn't press" in o, (c, o[:300]))
        out, i = ids(); c, o = cute("type", i["Slow field"], "patience")
        check("slow field: typed once", c == 0 and "patiencepatience" not in o, (c, o[:300]))
        out, i = ids(); c, o = cute("type", i["Secret"], "hunter2")
        state = open(STATE).read()
        check("password: typed, never printed or saved", c == 0 and "hunter2" not in o + state, (c, o[:300]))
        out, i = ids(); c, o = cute("type", i["Name"], "then", "then", "key", "tab")
        check("the word 'then' can be typed", '= "then"' in o, (c, o[:900]))
        out, i = ids(); c, o = cute("type", i["Name"], "--", "--bg")
        check("text that looks like an option can be typed", '= "--bg"' in o, (c, o[:900]))
        out, i = ids(); c, o = cute("type", i["Name"], "")
        check("empty text clears the field", c == 0 and re.search(r'field "Name"$', o, re.M), (c, o[:900]))
        out, i = ids(); n = len(log()); c, o = cute("type", i["Name"], "--all"); c2, o2 = cute("type", i["Name"], "then", "press", "return")
        check("option or 'then' where the text should be: refused", c == c2 == 1 and since(n) == [], (o, o2, since(n)))
        out, i = ids(); n = len(log()); c, o = cute("type", i["Name"], "a", "b", "c")
        check("unquoted text: refused before typing", c == 1 and since(n) == [], (c, o))
        n = len(log()); c, o = cute("type", i["Silent"], "x"); check("typing into a button: refused", c == 1 and since(n) == [], (c, o))

    if PART == "values":
        out, i = ids(); c, o = cute("set", i["Subscribe"], "on"); check("switch on", c == 0 and '"Subscribe" [on]' in o, (c, o[:200]))
        out, i = ids(); n = len(log()); c, o = cute("set", i["Subscribe"], "on"); check("already on: not pressed", c == 0 and since(n) == [] and "already" in o, (c, o[:200]))
        n = len(log()); c, o = cute("set", i["Subscribe"], "banana"); check("unknown word: refused", c == 1 and since(n) == [], (c, o[:200]))
        n = len(log()); c, o = cute("set", i["Stuck"], "on"); check("checkbox that refuses: unsure, one press", c == 2 and since(n) == ["stuck"], (c, o[:200], since(n)))
        out, i = ids(); vol = re.search(r'(\d+) slider', out)[1]
        c, o = cute("set", vol, "80%"); check("slider", c == 0 and "= 80 " in o, (c, o[:200]))
        vol = re.search(r'(\d+) slider', o)[1]; c, o = cute("set", vol, "500"); check("slider out of range: refused", c == 1, (c, o[:200]))

    if PART == "chains":
        c, o = cute("find", "subscribe"); check("find", c == 0 and "Subscribe" in o and len(o.splitlines()) == 1, o)
        n = len(log()); c, o = cute("click", "Delete"); check("ambiguous name: refused with a list", c == 1 and since(n) == [] and o.count("Delete") >= 3, (c, o))
        n = len(log()); t = time.time(); c, o = cute("click", "Generate", "then", "wait", "Regenerate", "10")
        dt = time.time() - t
        check(f"click by name then wait ({dt:.1f} s)", c == 0 and since(n) == ["generate"] and 2.5 < dt < 5 and '"Regenerate"' in o, (c, o[:300], since(n)))
        n = len(log()); c, o = cute("click", "Sil"); check("part of a name: suggested, not pressed", c == 1 and since(n) == [] and "Silent" in o, (c, o))
        c, o = cute("wait", "Never there", "1"); check("wait times out with exit 1", c == 1 and "not there" in o, (c, o[:200]))
        c, o = cute("wait", "Off", "1"); check("wait: greyed out isn't there", c == 1 and "disabled" in o, (c, o[:200]))
        out, i = ids(); n = len(log()); c, o = cute("click", i["Silent"], "then", "click", i["Left"])
        check("chain stops after an unproven step", c == 2 and since(n) == ["silent"] and "didn't run" in o, (c, o[:400], since(n)))
        out, i = ids(); n = len(log()); c, o = cute("click", i["Count"], "then", "look", "then", "click", i["Left"])
        check("chain with numbers after a renumbering step: nothing runs", c == 1 and since(n) == [], (c, o[:300], since(n)))
        n = len(log()); c, o = cute("click", i["Count"], "then", "click", i["Count"], "then", "click", i["Left"])
        check("plain chain runs every step once", since(n) == ["count", "count", "left"], (c, o[:300], since(n)))
        out, i = ids(); n = len(log()); c, o = cute("click", i["Count"], "--app", "Finder")
        check("--app naming another app: numbers refused", c == 1 and since(n) == [], (c, o[:300]))

    if PART == "windows":
        ENV["CUTE_DESKTOP_STATE"] = STATE + ".new"
        r = [cute(*x) for x in (("key", "f5"), ("type", "x"), ("click", "No such thing"), ("scroll", "down"), ("menu", "File", "No such thing"))]
        check("no app chosen yet: nothing goes to the user's front app", all(c == 1 and "no app chosen" in o for c, o in r), r)
        ENV["CUTE_DESKTOP_STATE"] = STATE
        n = len(log()); c, o = cute("menu", "Test", "Close"); check("menu item: exact name wins over a longer one", since(n) == ["close"], (c, o[:200], since(n)))
        n = len(log()); c, o = cute("menu", "Test", "Clo"); check("menu item: ambiguous name refused", c == 1 and since(n) == [], (c, o[:200]))
        c, o = cute("menu", "Test", "Greyed"); check("greyed menu item: not sent", c == 1, (c, o[:200]))
        line1 = re.search(r'"(Line \d+)"', cute("look")[1])[1]
        c, o = cute("look", "--json"); d = json.loads(o)
        check("json", d["status"] == "done" and d["elements"] and d["window"]["id"] > 0 and any(e["label"] == "Silent" for e in d["elements"]), o[:300])
        c, o = cute("click", i["Silent"], "--json"); d = json.loads(o); check("json: unsure isn't safe to retry", c == 2 and d["status"] == "unsure" and d["safe_to_retry"] is False, o[:300])
        c, o = cute("windows"); check("windows", c == 0 and '"Fixture"' in o, o)
        wid = o.split()[0]; c, o = cute("look", "--window", wid); check("--window", c == 0 and "Fixture" in o, o[:200])
        out, i = ids(); c, o = cute("click", "Dialog"); check("new window is shown", c == 0 and '"OK"' in o, (c, o[:300]))
        n = len(log()); c, o = cute("click", "OK"); check("button in the new window", since(n) == ["ok"] and c == 0, (c, o[:300], since(n)))
        c, o = cute("scroll", "up", "0"); c, o = cute("scroll", "5", "dwon"); check("misspelt direction: refused", c == 1, (c, o[:200]))
        # someone else is using another window of the same app
        cute("click", "Dialog"); cute("look", "--window", wid); n = len(log()); c, o = cute("key", "a")
        check("keys never go to a window that isn't the one shown", c == 1 and since(n) == [], (c, o[:300], since(n)))
        check("nothing came to the front", APP not in front())
        # a state file that can't be replaced: the old numbers must not outlive the screen they came from
        d = os.path.join(TMP, "full"); os.mkdir(d); ENV["CUTE_DESKTOP_STATE"] = os.path.join(d, "state.json")
        silent = restart()[1]["Silent"]
        os.chmod(d, 0o500); c, o = cute("look", "--app", APP); n = len(log()); c2, o2 = cute("click", silent)
        check("numbers that couldn't be saved: said so, and old ones refused", "couldn't be saved" in o and c2 == 1 and since(n) == [] and "app \"" not in o2, (o[-300:], c2, o2[:60], since(n)))
        os.chmod(d, 0o700); ENV["CUTE_DESKTOP_STATE"] = STATE
        c, o = cute("quit", "Cute Fix"); check("quit needs the exact name", c == 1, o)
        stop(); time.sleep(0.7); c, o = cute("key", "f5"); check("target app has quit: keys go nowhere else", c == 1 and "has quit" in o, (c, o[:300]))
        c, o = cute("wait", "Off", "1", "then", "wait", "Off", "1"); c2, o2 = cute("wait", "Off", "1")
        check("target app has quit: the front app isn't read instead", c == c2 == 1 and 'app "' not in o + o2, (c, c2))   # never print it

    if PART == "front":
        out, i = ids(); n = len(log()); c, o = cute("click", i["Count"], "--force-mouse")
        check("real mouse: one click", since(n) == ["mouse count", "count"], (c, o[:300], since(n)))
        subprocess.run(["pbcopy"], input=CB.encode())
        big = "".join(f"Line {k}: the quick brown fox.\n" for k in range(60))
        out, i = ids(); n = len(log()); c, o = cute("type", i["Script"], big, "--front")
        r = cute("read", re.search(r'(\d+) textarea', o)[1])[1]
        check("long text with --front: pasted once", c == 0 and r.count("Line 7:") == 1 and "old script" not in r and since(n).count("key cmd+v") <= 1, (c, o[:300], since(n)))
        check("clipboard is as it was", subprocess.run(["pbpaste"], capture_output=True, text=True).stdout == CB)
        out, i = ids(); n = len(log()); c, o = cute("type", i["Name"], "hi there", "press", "tab", "--front")
        check("typing with --front, then a key", c == 0 and '= "hi there"' in o, (c, o[:300]))
        time.sleep(0.5); check("focus went back to where it was", front() == front0, (front0, front()))
finally:
    if PART in ("typing", "front"): subprocess.run(["pbcopy"], input=saved)
    stop(); shutil.rmtree(TMP, ignore_errors=True)   # only what this part made
slow = sorted(times, reverse=True)[:5]
print(f"{count - len(fails)}/{count} passed; commands: median {sorted(t for t, _ in times)[len(times)//2]*1000:.0f} ms; slowest " + ", ".join(f"{t:.1f}s {a}" for t, a in slow))
sys.exit(1 if fails else 0)
