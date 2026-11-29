---
name: animator
description: Make animated story videos and talking cartoon hosts in a flat-ink comic style (bold black ink, hatching, cobalt shadows, coral light) with characters that stay consistent, gesture, emote and lip-sync to a real voice in any language — using only free tools. ChatGPT in the person's own browser or desktop app (driven by agent-desktop) draws model sheets and puppet-parts sheets; a local tracer turns them into SVG; code rigs and animates them in HyperFrames (jointed arms, blinks, gaze, 24 mouth shapes, expressions, camera). Use this whenever someone wants an animated short, a cartoon story video, a "history story" Short, an animated explainer, a cartoon version of themselves that talks, consistent cartoon characters, a 2D character rig, lip sync for a cartoon, or a video "in the style of" an illustrated storytelling channel — even if they don't say "animator".
---

# Animator

Each video is its own story with its own cast. This skill is the reusable machine: a style bible,
prompts that keep ChatGPT on-model, a tracer that turns its drawings into SVG, a rig kit, a lip-sync
engine and a directing grammar. Nothing in it belongs to one character.

**Free only.** Images come from the person's own signed-in ChatGPT; tracing, alignment, lip sync and
rendering run locally. Never route work through a paid API or credits, and ask before installing
anything at system level.

**Images are raw material, never the frame.** ChatGPT's drawings are traced into SVG paths; the video
shows rigged vector art that moves. A still image panned around is not this skill's output.

**Verify with your eyes, on the actual output.** Every mistake in the videos this skill was built on
was something a zoomed crop would have shown: a mouth on the chin, a mirrored hand, a neck on top of
a collar, lip sync on the wrong clock. Read `references/review-checklist.md` before showing anything.

**Methods bend to the environment; taste does not.** The scripts and install steps here are one
working route (macOS, Homebrew, agent-desktop, ChatGPT, vtracer, HyperFrames). On another machine or
agent, change the method freely: a different package manager or OS, another way to drive the image
model or another image model, another tracer, aligner, voice or renderer, different file layout.
What you may not change is the standard the result is held to: the look in
`references/style-bible.md`, the rig and acting rules in `references/rig-and-kit.md` and
`references/directing.md`, and every item in `references/review-checklist.md`. If a substitute
cannot meet that standard, say so instead of lowering it.

## First use

```bash
bash <skill-dir>/scripts/setup.sh
```

Creates `~/.animator-venv` (vtracer, pillow, numpy, scipy, torch + torchaudio for alignment, uroman,
pronouncing) and reports anything missing: `agent-desktop` and `ffmpeg` (`brew install agent-desktop
ffmpeg`), Accessibility permission for the terminal, and the HyperFrames CLI (`npx hyperframes`).
Run it yourself the first time the skill is used; it is safe to re-run. Then load the `hyperframes`
skill if it is installed (render contract) — this skill builds HyperFrames projects.

## The pipeline

| Step | What | Tool / reference |
|---|---|---|
| 1 | Story → script → beat sheet. **Get the script approved before generating any voice.** | `references/directing.md` |
| 2 | Cast list: every character, pose, prop and location the beats need | `references/directing.md` |
| 3 | Draw with ChatGPT: model sheet → parts sheets (body, jointed arms, mouths, brows, symbols) → props → background plates | `scripts/chatgpt_image.py`, `references/chatgpt-prompts.md` |
| 4 | Split and trace every sheet to SVG | `scripts/parts_to_svg.py` |
| 5 | Character file: parts on pivots, code eyes, mouth set, jointed arms | `references/rig-and-kit.md`, `assets/templates/character-template.js` |
| 6 | Voice: the person's recording or their own TTS. Force-align the script, build lip sync | `scripts/align.py`, `scripts/lipsync.py` |
| 7 | Scenes: one sub-composition per location/shot, timed from the aligned words | `assets/templates/scene-template.html`, `assets/kit/animator-kit.js` |
| 8 | Sound, review checklist, Studio preview with timestamps, render only when asked | `references/directing.md`, `references/review-checklist.md` |

## Step 3 — drawing with ChatGPT

ChatGPT must be open and signed in, in **a window the person is not using**. The script finds the
window that holds a ChatGPT prompt box (browser tab or the desktop app) and touches nothing else. If
the window is minimised or on another desktop it cannot be driven: ask the person to bring it on
screen rather than stealing focus.

```bash
S=<skill-dir>/scripts
# Browser tab (downloads the image for you):
python3 -I $S/chatgpt_image.py gen "@prompts/sheet.txt" -o reference/characters/<name>_sheet.png --new-chat
# Desktop app in agent/Codex mode (it saves files itself — best for several sheets in one request):
ANIMATOR_BROWSER=ChatGPT python3 -I $S/chatgpt_image.py ask "@prompts/batch.txt" \
    --wait reference/characters/<name>_parts.png reference/characters/<name>_mouths.png
python3 -I $S/chatgpt_image.py shot screen.png     # nothing came back: look at the screen
```

- **One chat per character.** Later prompts say "same character as above"; a new chat loses them. A
  likeness of a real person needs their reference photo(s) in that chat.
- The first image sets the look. Check it against `references/style-bible.md` before making more.
- Batch requests (several images per prompt) and run them in the background; one image takes about a
  minute. Free accounts have a daily image cap — budget sheets per character and reuse plates.
- Every sheet is a list of **separate, complete parts on white with space between them**. Exact
  wording for each sheet is in `references/chatgpt-prompts.md`; the wording matters (it is where
  "eyes empty", "do not mirror", "forearm crossing inward" and "strict grid" come from).

## Step 4 — trace

```bash
V=~/.animator-venv/bin/python; S=<skill-dir>/scripts
$V -I $S/parts_to_svg.py split sheet.png -o parts_dir [--join 5]     # numbered index.png: LOOK, then write names.json
$V -I $S/parts_to_svg.py trace parts_dir --names parts_dir/names.json --char <name> -o assets/characters/<name>-parts.js
$V -I $S/parts_to_svg.py plate bg.png --name bg/<place> -o assets/plates/<place>-bg.js --width 1080
$V -I $S/parts_to_svg.py grid parts_dir/part_NN.png -o grid.png       # read pivots and anchors off a pixel grid
```

Tracing makes a cel: a flat-colour layer plus a crisp ink layer; line boil runs on the ink only.
Compare one traced part with its PNG before tracing the rest. Parts that are enclosed by a limb can
keep a white patch: knock near-white to transparent on limb parts.

## Step 5 — the rig

`references/rig-and-kit.md` is the contract. In short:

- `A.part(name, {x, y, s, px, py})` puts a traced part's joint (`px,py`, read off a grid) at a frame
  position. Parts sheets do not keep relative scale: set `s` per part.
- **Face:** head drawn with empty eye whites, no brows, no mouth. Eyes are code
  (`A.eyesMarkup(..., {draw: true})`: almond, iris, lid lines), brows and mouths are traced sets.
- **Arms that gesture are jointed:** `A.jointArm` (upper arm, forearm, hands at the wrist), posed by
  joint angles. A one-piece arm drawing may only rest.
- **Layering follows the body:** far arm split behind/in front (`A.splitLimb`), neck inside the
  collar opening (front copy of the torso clipped to everything but the opening, traced from the
  drawing), armholes covered.
- Repeated props use `A.symbols` + `A.use` (one drawing, many copies), or scenes get too heavy.

## Step 6 — voice and lip sync

```bash
$V -I $S/align.py assets/voice/line.wav --script @assets/voice/line.txt -o assets/voice/line.words.json
$V -I $S/lipsync.py assets/voice/line.wav --words assets/voice/line.words.json -o assets/voice/line.lipsync.json --js line1
```

`align.py` is a forced aligner (multilingual, works for Hindi, English and mixed text): it finds
where each word of the known script is. **Do not time anything from speech-recognition timestamps**
— on TTS and cloned voices they drift by more than a second. Trim each clip to its last word + 0.2 s
(TTS leaves stray sound), and time picture beats, gestures and sound effects from the same
`words.json`. Free TTS voices are placeholders; say so. Use the person's own voice when they have one.

## Step 7 — scenes

One scene = one sub-composition with its own GSAP timeline. Everything is a function of time: no
timers, no unseeded randomness. The kit gives acting as calls:

```js
A.expression(tl, "#hero", t, "shock", { mouth: false, headSel: "#hero-head" });   // 20 presets
A.mouthTrack(tl, "#hero", LINES.line1, t0);  A.speechLife(tl, LINES.line1, t0, { nodSel: "#hero-nod" });
A.armTo(tl, "hero-armL", t, pose("L", "hello"));  A.wave(tl, "hero-armL", t + 0.35, pose("L", "hello"));
A.blink(tl, "#hero", [1.2, 3.9]);  A.look(tl, "#hero", t, 8, -4);  A.take(tl, "#hero-head", t, { rotation: -4 });
```

If voice timings change after a scene is written, wrap the scene with `A.warp(tl, anchors)` instead
of re-authoring it; lip sync and speech nods go on the returned timeline (real clock).

## Step 8 — finish

Sound on every visible action, loudness about −14 LUFS for Shorts. Then `references/review-checklist.md`,
`npx hyperframes check`, and a Studio preview with **the timestamps where each thing can be seen**.
After a round of fixes, show the preview again; render only when the person says to.

## Honest limits (say so when it matters)

- This is cut-out animation: heads turn a few degrees, arms move at joints in the picture plane,
  faces swap. A turnaround, a walk cycle or a new body pose needs a new parts sheet in that pose.
- ChatGPT stays on-model inside one chat and drifts across chats.
- Full character animation like AI-video channels produce is out of reach for free local tools;
  the look, the edit rhythm, the acting beats and accurate lip sync are not.
- The scripts are written and tested on macOS (Apple Silicon). `agent-desktop` runs elsewhere, but
  the browser/file-dialog handling is untested there.

## Files

- `scripts/setup.sh` — environment + dependency check
- `scripts/chatgpt_image.py` — `gen`, `ask --wait`, `fetch`, `new-chat`, `shot` (drives ChatGPT via agent-desktop)
- `scripts/parts_to_svg.py` — `split`, `trace`, `plate`, `grid`, `cut`
- `scripts/align.py` — forced word alignment for a known script
- `scripts/lipsync.py` — words + audio → per-frame mouth shapes, emphasis beats
- `assets/kit/animator-kit.js` — the rig and acting library (copy into the project)
- `assets/templates/` — character, scene and timing-build templates
- `references/style-bible.md` — the look, measured: palette, grade, line, captions, edit rhythm
- `references/chatgpt-prompts.md` — the exact sheet prompts
- `references/rig-and-kit.md` — rig contract and every kit function
- `references/directing.md` — story, beats, acting, gestures, camera, sound
- `references/review-checklist.md` — what to check, zoomed, before showing or rendering
