# animator — a skill for animated story videos and talking cartoon hosts

Give your AI coding agent (Claude Code, Codex, Cursor, …) this skill and ask for an animated video.
It writes the story with you, has **your own ChatGPT** draw the characters as puppet parts, traces
them into vector art, rigs them in code and animates them: jointed arms that gesture, eyes that
blink and look, expressions, and lip sync to a real voice in English, Hindi or a mix.

Everything is free: no paid APIs, no credits. Images come from your signed-in ChatGPT; tracing,
alignment, lip sync and rendering run on your machine.

## Install

```bash
npx skills add Vaib215/skills --skill animator
```

Then, in your agent: *"Use the animator skill to make a 60-second animated short about …"*. On first
use the agent runs the skill's setup script, which creates a Python environment and tells you if
anything is missing.

## What you need

- macOS on Apple Silicon (what it was built and tested on)
- A ChatGPT account, signed in, in a browser window or the ChatGPT desktop app
- [agent-desktop](https://agent-browser.dev/desktop) and ffmpeg: `brew install agent-desktop ffmpeg`
  (grant your terminal Accessibility permission when asked)
- Node.js, for the [HyperFrames](https://hyperframes.heygen.com) CLI (`npx hyperframes`), which previews and renders the video
- Python 3.11–3.14 (the setup script builds its own environment in `~/.animator-venv`;
  the first lip-sync run downloads a ~1.2 GB alignment model)
- A voice: your own recording or your own text-to-speech

## What it does

1. **Story** — script and beat sheet; you approve the script before any voice is made.
2. **Drawing** — the agent drives ChatGPT to draw a model sheet, then sheets of separate parts:
   head (empty eyes, no mouth), torso, jointed arm pieces, hands, 24 mouth shapes, eyebrows,
   emotion symbols, props and empty backgrounds.
3. **Tracing** — every part becomes SVG (flat colour + crisp ink line).
4. **Rigging** — parts are placed on joints; eyes are drawn in code; mouths and brows swap.
5. **Voice** — the known script is force-aligned to the audio, so lips, gestures and sound effects
   land on the real words.
6. **Animation** — scenes in HyperFrames: expressions, gaze, gestures that rise and land on stressed
   words, camera moves, line boil.
7. **Review** — a checklist of zoomed checks, a preview with timestamps, and a render when you say so.

## Honest limits

- It is cut-out (puppet) animation. Heads turn a few degrees and arms move at their joints; a walk
  cycle or a new body pose needs a new parts sheet.
- It will not match AI-video generators for full-body motion. It does give you consistent
  characters, accurate lip sync and files you can edit by hand.
- ChatGPT free accounts have a daily image limit; a character needs about six sheets.

## What's inside

```
animator/
  SKILL.md                    the workflow the agent follows
  scripts/                    setup, ChatGPT driver, tracer, forced aligner, lip sync
  assets/kit/animator-kit.js  the rig and acting library
  assets/templates/           character, scene and timing templates
  references/                 style bible, sheet prompts, rig contract, directing, review checklist
```

## Licence

MIT (see the repo's [LICENSE](../LICENSE)). Make original characters and stories; a style is yours to use, other people's characters are not.
