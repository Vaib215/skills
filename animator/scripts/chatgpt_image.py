#!/usr/bin/env python3
"""Generate / download images from ChatGPT running in a browser tab or the ChatGPT desktop app,
driven through the agent-desktop CLI. Free: uses the person's own signed-in ChatGPT.

Commands
  gen   "<prompt>" -o out.png [--new-chat] [--timeout 300]
        Types the prompt, sends it, waits for a new generated image, downloads it to out.png.
        Prompt can be "@path/to/prompt.txt" to read it from a file.
  fetch -o out.png [--index N]
        Downloads generated image N of the open chat (default: the latest one).
  new-chat
        Opens a fresh chat (use one chat per character sheet / project so references stay in context).
  count
        Prints how many generated images the open chat holds.
  shot  out.png
        Screenshots the browser window (to check what ChatGPT said when no image came back).
  ask   "<prompt>" [--wait file1.png file2.png …]
        Send a prompt and wait for files to appear. Use with the ChatGPT desktop app in Codex mode
        (ANIMATOR_BROWSER=ChatGPT), which saves images itself to the paths named in the prompt —
        no download dialogs.

Environment
  ANIMATOR_BROWSER   pin the app agent-desktop should use ("ChatGPT", "Google Chrome", "Zen", …).
                     Unset: the first running app with a ChatGPT prompt box is used.
  ANIMATOR_DOWNLOADS where the browser saves files (default ~/Downloads)

The browser must already have ChatGPT open and signed in, and save PNGs without asking
(Zen/Firefox: tick "Do this automatically for files like this" once in the download dialog).
"""
import argparse, glob, json, os, shutil, subprocess, sys, time

APP = os.environ.get("ANIMATOR_BROWSER")      # set to pin one app; otherwise the first with a ChatGPT composer wins
CANDIDATES = [APP] if APP else ["ChatGPT", "Google Chrome", "Zen", "Arc", "Brave Browser", "Microsoft Edge", "Firefox", "Safari"]
DL = os.path.expanduser(os.environ.get("ANIMATOR_DOWNLOADS", "~/Downloads"))


def ad(*args, check=False):
    """Run agent-desktop and return its JSON envelope."""
    p = subprocess.run(["agent-desktop", *args], capture_output=True, text=True)
    try:
        env = json.loads(p.stdout)
    except Exception:
        env = {"ok": False, "error": {"message": p.stdout + p.stderr}}
    if check and not env.get("ok"):
        sys.exit(f"agent-desktop {' '.join(args[:2])} failed: {env.get('error')}")
    return env


_WIN = None


def chat_window():
    """The browser window whose page holds a ChatGPT prompt box. Other windows/tabs are the
    person's own and are never touched. Override with ANIMATOR_WINDOW_ID."""
    global _WIN
    if _WIN:
        return _WIN
    if os.environ.get("ANIMATOR_WINDOW_ID"):
        _WIN = os.environ["ANIMATOR_WINDOW_ID"]; return _WIN
    global APP
    for attempt in range(3):  # accessibility reads of big chats fail transiently: retry
        for app in CANDIDATES:
            env = ad("list-windows", "--app", app)
            for w in env.get("data", []) if env.get("ok") else []:
                if w["title"].startswith("Opening "):
                    continue
                # role search misses the desktop app's composer; text search finds it in both surfaces
                for q in (["--role", "textfield"], ["--text", "Work with"], ["--text", "Ask ChatGPT"], ["--text", "Ask anything"]):
                    f = ad("find", "--app", app, "--window-id", w["id"], *q)
                    for m in f.get("data", {}).get("matches", []) if f.get("ok") else []:
                        if m.get("role") == "textfield" and any(k in (m.get("name") or "") for k in ("ChatGPT", "Codex", "Ask anything")):
                            APP = app; _WIN = w["id"]; return _WIN
        time.sleep(2)
    APP = APP or CANDIDATES[0]
    hidden = []
    for app in CANDIDATES:
      for w in (ad("list-windows", "--app", app).get("data") or []):
        if "ChatGPT" not in app and "chatgpt" not in w["title"].lower():
            continue
        probe = ad("find", "--app", app, "--window-id", w["id"], "--text", "x")
        if (probe.get("error") or {}).get("details", {}).get("kind") == "window_without_accessibility_element":
            hidden.append(w["title"])
    if hidden:
        sys.exit("ChatGPT window(s) exist but are off-screen (minimized or on another Space): "
                 + ", ".join(hidden) + ". Ask the person to bring one on screen — don't steal focus unasked.")
    sys.exit("No window shows a ChatGPT prompt box. Open https://chatgpt.com/ in a browser window the person "
             "is not using (or the ChatGPT desktop app), on the current desktop, then retry.")


def find(role=None, name=None, text=None, exact=False):
    a = ["find", "--app", APP, "--window-id", chat_window()]
    if role: a += ["--role", role]
    if name: a += ["--name", name]
    if text: a += ["--text", text]
    if exact: a += ["--exact"]
    env = ad(*a)
    return env.get("data", {}).get("matches", []) if env.get("ok") else []


def ref_of(**kw):
    ms = [m for m in find(**kw) if m.get("ref_id")]
    return ms[0]["ref_id"] if ms else None


def image_count():
    return len(find(role="button", text="Edit generated image"))


def _y(ref):
    env = ad("get", ref, "--property", "bounds")
    try:
        return env["data"]["value"]["y"]
    except Exception:
        return None


def image_after_prompt(prompt):
    """Ref of the first generated image placed below the sent prompt, else None.
    ChatGPT virtualises old messages and `find` gives no order, so order by on-screen y."""
    key = " ".join(prompt.split())[:50]
    ps = [m["ref_id"] for m in find(role="statictext", text=key) if m.get("ref_id")]
    if not ps:
        return None
    py = _y(ps[-1])
    if py is None:
        return None
    best = None
    for m in find(role="button", text="Generated image"):
        if not (m.get("name") or "").startswith("Generated image") or not m.get("ref_id"):
            continue
        y = _y(m["ref_id"])
        if y is not None and y > py and (best is None or y < best[0]):
            best = (y, m["ref_id"])
    return best[1] if best else None


def busy():
    return bool(ref_of(role="button", name="Stop streaming") or ref_of(role="button", name="Stop"))


def close_viewer():
    r = ref_of(role="button", name="Close viewer")
    if r:
        ad("click", r)
        time.sleep(0.8)


def dismiss_download_dialog():
    """Firefox-family browsers may ask what to do with the file the first time."""
    env = ad("list-windows", "--app", APP)
    for w in env.get("data", []) if env.get("ok") else []:
        if w["title"].startswith("Opening "):
            snap = ad("snapshot", "--app", APP, "--window-id", w["id"], "-i", "--compact")
            refs = {}
            def walk(n):
                if n.get("ref_id") and n.get("name"):
                    refs[n["name"]] = n["ref_id"]
                for c in n.get("children", []):
                    walk(c)
            walk(snap.get("data", {}).get("tree", {}))
            for k, v in refs.items():
                if k.startswith("Do this automatically"):
                    ad("check", v)
            if "Save File" in refs:
                ad("click", refs["Save File"])
            if "OK" in refs:
                ad("click", refs["OK"])
            return True
    return False


def download(index, out, timeout=60, ref=None):
    """Open generated image `index` (1-based, among those present) or `ref` in ChatGPT's viewer,
    click Download, move the file to out."""
    close_viewer()
    # ChatGPT numbers images per message ("Generated image 1" in every reply), so pick by
    # position in the chat, which is document order.
    imgs = [m["ref_id"] for m in find(role="button", text="Generated image")
            if m.get("ref_id") and (m.get("name") or "").startswith("Generated image")]
    if ref:
        r = ref
    elif not imgs or index < 1 or index > len(imgs):
        sys.exit(f"chat shows {len(imgs)} generated images; index {index} is out of range")
    else:
        r = imgs[index - 1]
    t0 = time.time() - 1
    ad("click", r, check=True)
    time.sleep(1.5)
    d = ref_of(role="button", name="Download", exact=True)
    if not d:
        sys.exit("image viewer opened but no Download button was found")
    ad("click", d, check=True)
    deadline = time.time() + timeout
    while time.time() < deadline:
        time.sleep(1.5)
        dismiss_download_dialog()
        fresh = [f for f in glob.glob(os.path.join(DL, "*"))
                 if os.path.getmtime(f) >= t0 and f.lower().endswith((".png", ".webp", ".jpg", ".jpeg"))]
        if fresh:
            src = max(fresh, key=os.path.getmtime)
            time.sleep(0.5)
            os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
            shutil.move(src, out)
            close_viewer()
            print(json.dumps({"ok": True, "out": os.path.abspath(out), "index": index}))
            return
    close_viewer()
    sys.exit("download did not land in " + DL)


def type_prompt(prompt):
    ms = [m for m in find(role="textfield") if "ChatGPT" in (m.get("name") or "") and m.get("ref_id")]
    r = ms[0]["ref_id"] if ms else None
    if not r:
        sys.exit("ChatGPT prompt box not found - is ChatGPT open in " + APP + "?")
    # `type` often reports ACTION_FAILED on ProseMirror fields although the text landed; verify instead.
    ad("type", r, prompt)
    time.sleep(0.6)
    s = ref_of(role="button", name="Send", exact=True) or ref_of(role="button", name="Send prompt")
    if not s:
        sys.exit("Send button not found (text may not have been typed) - screenshot with `shot` and check")
    ad("click", s, check=True)


def wait_for_new_image(prompt, timeout):
    deadline = time.time() + timeout
    while time.time() < deadline:
        time.sleep(6)
        if busy():
            continue
        ref = image_after_prompt(prompt)
        if ref:
            time.sleep(3)  # let the final pass finish rendering
            return image_after_prompt(prompt) or ref
    return None


def composer_refs():
    """(textfield_ref, send_ref) of the ChatGPT composer, found inside the composer's own container
    so the right Send button is used (the desktop app's buttons are not all reachable by find)."""
    for _ in range(3):
        f = find(text="ChatGPT") + find(text="Codex")
        tfs = [m for m in f if m.get("role") == "textfield" and m.get("ref_id")]
        groups = [m["ref_id"] for m in find(text="Work with") + find(text="Ask ChatGPT") if m.get("role") == "group" and m.get("ref_id")]
        best = None
        for g in groups:
            env = ad("snapshot", "--app", APP, "--root", g, "--compact")
            hits = {}
            def walk(n):
                if n.get("ref_id") and n.get("name") in ("Send", "Send prompt") and n.get("role") == "button":
                    hits["send"] = n["ref_id"]
                if n.get("ref_id") and n.get("role") == "textfield":
                    hits["tf"] = n["ref_id"]
                for c in n.get("children", []):
                    walk(c)
            walk(env.get("data", {}).get("tree", {}))
            if "tf" in hits and "send" in hits:
                return hits["tf"], hits["send"]
            if "tf" in hits and not best:
                best = (hits["tf"], None)
        if best:
            return best
        if tfs:
            return tfs[0]["ref_id"], None
        time.sleep(1.5)
    return None, None


def ask(prompt, wait_files=(), timeout=600):
    """Send a prompt (any ChatGPT surface, incl. the desktop app's Codex mode that saves files itself)
    and optionally wait until every path in wait_files exists and stops growing."""
    tf, _ = composer_refs()
    if not tf:
        sys.exit("ChatGPT composer not found")
    ad("set-value", tf, prompt)
    v = ad("get", tf, "--property", "value").get("data", {}).get("value") or ""
    if prompt[:40] not in v:
        ad("type", tf, prompt)  # some surfaces only accept typed input
    time.sleep(0.8)
    _, send = composer_refs()
    if not send:
        sys.exit("Send button not found - text may not have been accepted; run `shot` and look")
    t0 = time.time()
    ad("click", send, check=True)
    if not wait_files:
        print(json.dumps({"ok": True, "sent": True})); return
    deadline = t0 + timeout
    sizes = {}
    while time.time() < deadline:
        time.sleep(6)
        done = True
        for f in wait_files:
            if not os.path.exists(f) or os.path.getmtime(f) < t0:
                done = False; break
            sz = os.path.getsize(f)
            if sizes.get(f) != sz:
                sizes[f] = sz; done = False
        if done:
            print(json.dumps({"ok": True, "files": list(wait_files)})); return
    sys.exit("timed out waiting for: " + ", ".join(f for f in wait_files if not os.path.exists(f)))


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    g = sub.add_parser("gen"); g.add_argument("prompt"); g.add_argument("-o", "--out", required=True)
    g.add_argument("--new-chat", action="store_true"); g.add_argument("--timeout", type=int, default=300)
    f = sub.add_parser("fetch"); f.add_argument("-o", "--out", required=True); f.add_argument("--index", type=int)
    sub.add_parser("new-chat"); sub.add_parser("count")
    s = sub.add_parser("shot"); s.add_argument("out")
    k = sub.add_parser("ask"); k.add_argument("prompt"); k.add_argument("--wait", nargs="*", default=[])
    k.add_argument("--timeout", type=int, default=600)
    a = ap.parse_args()

    if a.cmd == "ask":
        pr = a.prompt
        if pr.startswith("@"):
            pr = open(pr[1:], encoding="utf-8").read().strip()
        ask(pr, a.wait, a.timeout); return
    if a.cmd == "count":
        print(image_count()); return
    if a.cmd == "shot":
        wid = chat_window()
        ad("screenshot", "--app", APP, "--window-id", wid, os.path.abspath(a.out), check=True)
        print(os.path.abspath(a.out)); return
    if a.cmd == "new-chat":
        close_viewer()
        r = ref_of(role="button", name="New chat", exact=True)
        if not r: sys.exit("New chat button not found")
        ad("click", r, check=True); time.sleep(2); print("ok"); return
    if a.cmd == "fetch":
        if a.index:
            download(a.index, a.out); return
        imgs = [m for m in find(role="button", text="Generated image") if (m.get("name") or "").startswith("Generated image")]
        download(len(imgs), a.out); return

    prompt = a.prompt
    if prompt.startswith("@"):
        prompt = open(prompt[1:], encoding="utf-8").read().strip()
    if a.new_chat:
        close_viewer()
        r = ref_of(role="button", name="New chat", exact=True)
        if r: ad("click", r); time.sleep(2)
    close_viewer()
    type_prompt(prompt)
    ref = wait_for_new_image(prompt, a.timeout)
    if not ref:
        sys.exit("no new image within timeout - ChatGPT may have refused, asked a question, or hit its "
                 "free image limit. Run `shot` and read the screen.")
    download(0, a.out, ref=ref)


if __name__ == "__main__":
    main()
