# cute-desktop

A fast, tiny computer-use tool for the Mac. Your AI agent uses it to open apps, read what's on screen,
click, type, press shortcuts, use menus, flip settings, and draw arrows on your screen to show you where
things are.

It's a native Swift command-line tool built on the macOS Accessibility API. Each element on screen is
one short line with a number, and the agent acts on numbers:

```
$ cute-desktop open "System Settings"
opened System Settings
app "System Settings"
1 window "Appearance"
  2 search "Search"
  3 row "Wi-Fi"
  …
$ cute-desktop click 3
```

## Why

Accessibility trees are huge, and most computer-use tools hand them to the model almost as they are.
cute-desktop keeps only what an agent needs: no wrappers, no duplicate labels, rows folded into one
line, and the screen printed only after it stops changing. Its output is **10–24× smaller** than
agent-desktop's for the same windows. One test task (find the Wi-Fi network name) went from 8 steps
and about 55,000 characters to 2 steps and about 2,000. Fewer tokens means faster and cheaper runs,
and small local models can follow along.

It is also careful with buttons that cost something. Every action is sent **once** and never repeated: the
first line says `done`, `not sent` (safe to retry) or `unsure` (check first), with exit codes 0, 1 and 2.
If a label changed or a row moved, it refuses instead of pressing whatever is there now.

## What it can do

- **Apps:** open apps, URLs and files; switch between them; quit them.
- **Read:** windows, tables (including lazy ones like Activity Monitor), menus, the menu bar (Wi-Fi,
  battery, Control Center), and the full text of any element.
- **Act:** click by number or by name, type (checked, and pasted when long, with your clipboard put back), key
  combos and sequences (`key backspace x4`), scroll, sliders, switches and steppers, menu items by name.
- **Find and wait:** `find "Generate"`, `wait "Regenerate" 60`, `wait "Loading" --gone`: no `grep` and `sleep` loops.
- **Scripts:** `--json`, exit codes, and window ids (`windows`, `--window <id>`).
- **Chains:** several steps in one call: `click 5 then type 7 "hi" then key return`. A chain stops at the first
  step that isn't proven.
- **OCR:** reads windows that show nothing to accessibility (games, canvas apps), with clickable lines.
- **See:** a screenshot with every element number drawn on it, for agents that can read images.
- **Show the user:** arrows, outlines, spotlight, notes, and `guide`, which waits for the user to do
  the step. The agent's cursor glides on screen, and you see what it clicks, types and presses.
- **Parallel agents:** each `CUTE_DESKTOP_WORKER` gets its own numbers and its own cursor colour.
- **Stays out of the way:** clicks, keys and scrolling go straight to the window they're meant for, even when it's covered,
  so your pointer and your front app stay yours. `--front` and `--force-mouse` are there for the rare app that needs them.
- **A screen of its own:** `--own-screen` puts the agent's windows on an invisible display, and `--profile agent` gives it
  its own Chrome with its own sign-ins.

  These rest on undocumented macOS features and could break in an update; the tool then says so instead of guessing.
  Chrome still takes focus for about 0.2 s when it opens a window or page, and is sent back.

## Install

With [skills.sh](https://skills.sh) (Claude Code, Codex, Cursor and other agents):

```bash
npx skills add Vaib215/skills --skill cute-desktop
```

Then ask your agent to do something on your Mac, for example **"turn on dark mode"** or **"show me
where the Wi-Fi settings are"**. The first time, it builds the tool (`scripts/install.sh`, needs the
Xcode command line tools) and links it at `~/.local/bin/cute-desktop`.

<details>
<summary>Manual install</summary>

```bash
git clone https://github.com/Vaib215/skills
bash skills/cute-desktop/scripts/install.sh
mkdir -p ~/.claude/skills && cp -r skills/cute-desktop ~/.claude/skills/
```
</details>

## Permissions

- **Accessibility** for your terminal (or the app running the agent): System Settings → Privacy &
  Security → Accessibility. Needed for everything.
- **Screen & System Audio Recording**: only for `ocr` and `see`.

Everything runs on your Mac. cute-desktop itself sends nothing anywhere. Your agent sees what it reads,
so it goes wherever your agent sends it.

## Requirements

macOS with Apple Silicon and the Xcode command line tools. Built and tested on an M1 MacBook Air with
macOS 27. It needs macOS 14 or newer (for screen capture).

Cute Touch's voice commands ([cute-apps](https://github.com/Vaib215/cute-apps)) use cute-desktop to
operate the Mac.

## Tests

`tests/` has a small app that logs every press, key and click that really reaches it, so the checks can prove that
each action arrives exactly once:

```bash
tests/build-fixture.sh /tmp/fixture
tests/run.py ~/.local/bin/cute-desktop /tmp/fixture          # in the background, about 15 s
tests/run.py ~/.local/bin/cute-desktop /tmp/fixture --front  # also the mouse and focus, for a few seconds
```
