---
name: cute-desktop
description: Use and see the apps on a Mac from the terminal — open apps, read what's on screen, click buttons, type, press shortcuts, use menus and the menu bar, flip switches and sliders, read text from screenshots, and draw arrows and highlights on the user's screen to show them where things are. A fast native macOS computer-use CLI whose output is tiny (one short numbered line per element), built for small and fast models. Use it whenever someone asks you to do something in a Mac app (System Settings, Finder, WhatsApp, Notes, Calculator, Safari, any app), to check or change a setting, to look at their screen, to automate a desktop task, or to show them how to do something on their Mac — even if they don't say "cute-desktop".
---

# cute-desktop

Drive macOS apps through the Accessibility API with one short shell command per step. Every element on
screen gets a small number; you act on numbers. Every action waits for the screen to settle and prints
it, so you almost never need a separate `look`.

## First use

```bash
command -v cute-desktop || bash <skill-dir>/scripts/install.sh
```

The installer builds from `src/` with `swiftc` (Xcode command line tools: `xcode-select --install`) and
links `~/.local/bin/cute-desktop`. If a command prints `needs Accessibility permission`, ask the user to
turn on their terminal (or the app running you) in **System Settings → Privacy & Security →
Accessibility**. `ocr` and `see` also need **Screen & System Audio Recording**. Don't try to grant
these yourself.

## Commands

```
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
```

A look reads like this:

```
app "System Settings"
1 window "Wi-Fi"
  2 search "Search"
  3 switch "Wi-Fi" = on
  4 button "Details…" (MyNetwork)
  …+12
```

## Read the first line

| It says | Exit | It means | What to do |
|---|---|---|---|
| `done:` | 0 | It was sent, and the screen changed or the value was checked | Carry on |
| `not sent:` | 1 | Nothing reached the app | Safe to fix and retry |
| `unsure:` | 2 | It was sent **once**, but there's no sign that it worked | **Look before repeating.** It may have worked |

cute-desktop never repeats an action by itself, so repeating is your decision. After `unsure` on
anything that spends, sends, submits or deletes (Generate, Pay, Send), find out what happened first:
`look`, `find "credits"`, or `wait` for the result. If you can't tell, ask the user; don't press again.

`done` means something on the screen changed after the action, which is not always the change you wanted: check it on the printed screen.

## How to work

- **One plain `cute-desktop …` command per step.** No pipes, `grep`, `head`, `&&`, `sleep` or
  redirects: use `find` and `wait` instead, and never hide the first line.
- **Start with `open <app>`.** It opens or picks the app without bringing it forward, and prints its window.
- **Trust the printed screen.** After every action the new screen is printed; act on those numbers.
  Numbers change after every look, so never reuse old ones. If an element has changed or gone, the
  command refuses and prints the new screen.
- **Know the name? Use it:** `click "Generate"` finds the one live element with that name. If several match,
  it lists them with numbers and presses nothing.
- **Slow things:** `wait "Regenerate" 60` returns as soon as it's there and enabled;
  `wait "Loading" 30 --gone` as soon as it's gone. Chain it: `click "Generate" then wait "Regenerate" 120`.
- **Chain what you already know.** If the next few steps only use numbers you can see now, send them in
  one call: `cute-desktop click 12 then type 30 "hello" press return`. A chain stops at the first step that isn't
  proven, so later steps never act on the wrong screen. Anything that needs the new screen goes in the next call.
- **Quote the text you type.** Long or multi-line text is put in whole and checked; `press return` only happens if the
  text is there exactly once.
- **`…+N` means hidden items**: `look <n>` expands that element, `--all` shows everything.
- **Menus are often fastest**: `menu Format Font Bold` beats hunting for a toolbar button.
- **Nearly empty look** (games, canvas apps, some editors): use `ocr` to read the window's text from a
  screenshot; its numbers are clickable too.
- **To look at the screen as an image**, run `cute-desktop see` (or `see screen`). It saves a JPEG with
  every element number drawn on it as a pink tag and prints the path: open that image with your
  file/image reading tool. Use it for pictures, colours, layout, charts, or to check a result looks
  right. Text is cheaper, so don't do it every step.
- **"How do I…?" / "where is…?"**: show, don't do. `point`, `highlight`, `spotlight` and `guide` draw
  on the user's screen; `guide` waits until they've done the step and prints the new screen.
- **It works in the background.** The user can keep working in other apps, or in another window of the same one.
  Add `--front` when an app ignores background keys, or when the user wants to see it: it brings the app
  forward briefly, then gives focus back.
- **A press that did nothing?** Some apps accept it and ignore it. Once you've checked that nothing happened, use
  `click <n> --direct`: it clicks the spot itself, in the background, without touching the user's pointer.
  `--by-text` does the same where the element's words are on a screenshot, for apps that report wrong positions.
  `--force-mouse` takes over the real pointer: only when those fail.
- **Websites, without sharing the user's browser:** `open https://… --profile agent --own-screen` uses a Chrome of our
  own on an invisible screen. Its sign-ins are kept, but separate from the user's: the first time, open it without
  `--own-screen` and ask them to sign in. Never type their passwords.
- **Out of sight:** `open <app> --own-screen` starts an app on the invisible screen; `screen take` moves the current window
  there, `screen give` brings it back when the user wants to see it. `screen off` when you're finished.
- **Several windows:** `windows` lists ids; `look --window <id>` stays on that one until you `open` or name an `--app`.
- **"Do this here":** `--app front` is whatever the user has in front.
- **Scripts:** `--json` gives `status`, `safe_to_retry`, `message`, `screen` and `elements`.
- **Several agents at once**: give each its own `CUTE_DESKTOP_WORKER=name`. Each gets its own element
  numbers and its own cursor colour on screen; moments that need the keyboard take turns.

## Safety

- Send messages or email, pay, buy, delete, or change account or security settings only when the user
  clearly asked for exactly that. When in doubt, show what you're about to do and ask first.
- Writing something new (a note, a document, a draft)? Create a new one first (`key cmd+n` or the
  app's New button). `type <n>` replaces a field's whole text, so never aim it at existing content
  (a selected note, a filled field) unless the user asked you to change that.
- Don't quit apps or close windows unless asked. Leave things as the user had them.
- Passwords: never type one the user didn't give you for that purpose; never read secure fields.
- `quit <app>` asks the app to quit; if it shows an "unsaved changes" dialog, that dialog is printed:
  ask the user before choosing.

## When something fails

- `unsure: … nothing on screen changed`: don't report it as done and don't just repeat it. Look, then try
  another way if it really did nothing (`--front`, the menu, keys, `--force-mouse`).
- `typed once, but …`: the text isn't in the field as asked. Read the field before typing again.
- **Before saying a task is done, find the proof on the latest screen** (the sent message, the switch
  `= on`, the typed text). If it isn't there, it didn't happen: say so instead of guessing.
- `not sent: 5 was "Generate"; that place now has "Cancel"`: the screen moved on. Use the numbers printed below it.
- `keys would go to another window`: the user is in another window of that app. Click in yours first, or add `--front`.
- `app "X" has no open window`: `open X` again (it reopens a window), or use `menu File "New Window"`.
- `unsure: … it still says off`: the control refused or is asking something; look for a dialog.
