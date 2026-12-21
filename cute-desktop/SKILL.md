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
  menu [name…]             the app's menu bar: "menu" lists menus, "menu File" lists File, "menu File "Open Recent"" goes deeper,
                           and naming a final item clicks it: menu File "New Window"
  look menubar             menu bar items (Control Center, Wi-Fi, battery…); click one to open it
  read <n>                 full text of element n
  ocr                      read the window's text from a screenshot, for apps that show little in look; click its numbers
  point <n> "text"         draw an arrow + label at element n on the user's screen (to show, not click)
  highlight <n> [n…]       outline elements on screen
  spotlight <n>            dim everything except element n
  note "text"              show a message at the top of the screen
  guide <n> "text"         point at n and wait for the user to do it; prints the new screen (teach step by step)
  clear                    remove drawings (they also fade after 60 s, or --for <sec>)
  apps                     running apps
Chain steps with "then" (ids from the current look): click 5 then type 7 "hi" then key return
Options: --app <name> to target an app; --all to show every line;
  --bg never bring the app to the front (fail instead).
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

## How to work

- **One plain `cute-desktop …` command per step.** No pipes, `grep`, `head`, `&&`, `sleep` or
  redirects: the output is already short, and filtering it loses the numbers you need.
- **Start with `open <app>`** (it switches to the app if it's running). It prints the window.
- **Trust the printed screen.** After `click`, `type`, `key`, `set`, `scroll` and `menu` the new screen
  is printed; act on those numbers. Numbers change after every look, so never reuse old ones.
- **Chain what you already know.** If the next few steps only use numbers you can see now, send them in
  one call: `cute-desktop click 12 then type 30 "hello" press return`. Anything that needs the new
  screen goes in the next call.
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
- **Background work**: actions use accessibility calls where they can, and only bring an app forward
  briefly for keys and mouse clicks, then give focus back. `--bg` forbids bringing it forward.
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

- `note: nothing on screen changed after this`: the action probably didn't work. Don't report it as
  done; look again and try another way (click the field first, use the menu, use keys).
- **Before saying a task is done, find the proof on the latest screen** (the sent message, the switch
  `= on`, the typed text). If it isn't there, it didn't happen: say so instead of guessing.
- `no element n; run look` / `element n changed`: the screen moved on. Run `look` and use the new numbers.
- `app "X" has no open window`: `open X` again (it reopens a window), or use `menu File "New Window"`.
- `set n had no effect` / `can't set n`: the control ignored it. Click it, or use keys.
- Typing that doesn't land: click the field first, or `type <n> "text"` to target it directly.
