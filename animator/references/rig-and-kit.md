# Rig contract and kit API

`assets/kit/animator-kit.js` exposes `window.Animator` (alias `A`). Load order in `index.html`:
GSAP → `assets/kit/animator-kit.js` → every `assets/characters/*-parts.js` → every character file →
every `assets/plates/*.js`. Scenes (sub-compositions) then use `A` synchronously and register their
timeline at the end of their script.

## Rig contract (every character follows it, whoever it is)

| id / hook | what | pivot (`data-pivot`) |
|---|---|---|
| `{{id}}` | root group | — (move/scale the whole character) |
| `{{id}}-body` | torso part | hips / collar (breathing scales from the bottom) |
| `{{id}}-head` | head part + code eyes + mouths | chin/neck |
| `{{id}}-armL`, `{{id}}-armR` | arm parts | shoulder tops |
| `{{id}}-armX-front` | front copy of a split (far) limb, clipped to forearm+hand; animate with `A.limbSel` | same as its arm |
| `{{id}}-<prop>` | held prop | its centre |
| `.pupil` (inside head) | code pupils, one per eye | translate only, ≤ ±14 px |
| `[data-lid]` | code eyelids (skin rect clipped to the eye white) | top edge |
| `[data-mouth="closed\|small\|wide\|o\|grit"]` | traced mouth patches; one visible at a time | — |
| `[data-brow=…]` (optional) | traced brow pairs, only when the head was drawn without brows | — |
| `{{id}}-sweat`, tears, marks | FX drawn in code | — |

`{{id}}` is replaced on mount (`A.mount(host, name, {id})`), so two copies of one character can
share a scene. Ids are what the timeline animates; keep them stable.

### Arms that gesture are jointed (shoulder, elbow, wrist)

A one-piece arm drawing can only teleport (swap) or tilt from the shoulder; viewers call the result odd and
unnatural, and a frame-by-frame audit agrees. Any character that gestures gets
`A.jointArm`: upper arm + forearm + a set of hands swapped at the wrist (prompt in
`chatgpt-prompts.md` §8). Poses are joint angles `{s, e, w, hand}`; the screen-right arm uses the
screen-left numbers with the sign flipped (its own drawings, never mirrored art).

- `A.armSet` at scene start, `A.armTo` to move (upper arm leads, forearm follows 2 frames late and
  overshoots, hand shape swaps mid-move), timed so the pose **lands on the stressed syllable**.
- A held gesture is never frozen: `A.armBeats` on the lip-sync `emphasis` times.
- A hello is `A.wave` — hand up beside the shoulder/head, forearm swinging from the elbow. A palm
  held still at the chest reads as "stop".
- One hand leads at a time; each arm gestures on its own side of the body; return to rest with a
  slow `power2.inOut`, not a snap. Add `A.gestureLean` so the body answers.
- Frame for it: a waist-up host needs the character at ~0.8 scale so a raised hand stays in frame.
- Cover the torso's armholes (traced as white) with jacket-coloured ellipses via `inner`.
- A neck must tuck behind the garment's front neckline: draw the torso behind the head, then a
  clipped front copy (below the neckline) over the neck.

### Never mirror a limb

Flipping an arm part to make "the other arm" produces an anatomically impossible hand (palm and
knuckles on the wrong sides — the person caught it at once). Every pose must be **drawn for the side
it is used on**: ask for each gesture for both the screen-left and the screen-right arm ("do NOT just
mirror the other arm"), name them `armL-<pose>` / `armR-<pose>`, and if a side lacks a pose, gesture
with the other arm. The same holds for any asymmetric part (hands, a parting in the hair, a watch).

### Near side, far side (posture)

Decide which way the body turns before placing anything: in a three-quarter pose the side the
character faces is the **far** side. The far arm is not simply "behind" or "in front" — its upper
arm and shoulder go **behind** the torso, and from the elbow down it comes **in front** (holding,
pointing, reaching). Build it as a split limb:

```js
const farArm = A.splitLimb("<name>/armR", { id: "{{id}}-armR", x, y, s, r, px, py },
  "0,182 150,178 200,166 279,158 279,350 0,350");   // polygon = forearm + hand, in arm-part pixels
// layer order (back → front):
`${farArm.back}  torso  prop  nearArm  ${farArm.front}  head`
// animate both copies together:
tl.to(A.limbSel("<id>-armR"), { rotation: -4 }, t);
```

Draw the clip polygon along the elbow fold (read it off `parts_to_svg.py grid` of the arm part).
Then tuck the far shoulder **inside** the torso silhouette (pivot x a few dozen px in from the
torso's edge, with a small rest rotation to bring the hand back to its prop) — if the shoulder hangs
outside the torso, nothing hides it and the arm still looks pasted on. Check a crop: the torso's
edge line (waistcoat, jacket) must run unbroken over the upper arm.

The near arm is a plain part in front of the torso. Mirror everything when the character faces
the other way.

## Placing traced parts

```js
A.part("hero/head", { id: "{{id}}-head", x: 560, y: 905, s: 1.08, r: 0, px: 262, py: 545, inner: "…" })
```

- `px,py`: the joint in the part's own pixels (open `reference/characters/<name>_parts/part_NN.png`
  and read it off: shoulder top, chin bottom, collar centre).
- `x,y`: where that joint sits in the 1080×1920 frame. `s` scale, `r` rest rotation, `flip` mirror.
- `inner`: markup drawn in the part's own pixel space (eyes, lids, mouths, sweat) — it moves with it.
- The outer group gets `data-pivot="x y"`; call `A.rigOrigins(root)` once and every rotation/scale
  tween on that id turns at the joint.

### Drawn eyes are almonds with one heavier upper lid line

Bare ovals read as unfinished, and a separate lash shape with flicks and ticks was rejected
(white corners poking past a spiky black wedge). `A.eyesMarkup(eyes, {draw: true})`
draws an almond (pointed corners) clipped to itself: iris big enough to be cut by both lids, pupil,
highlight, a thick upper lid stroke (that is the lash), a thin lower lid. No flicks, no ticks, no
separate crease. Check a 2x zoom of open, half-closed and blinking eyes before showing.

### Garments wrap the neck

The neck shows only inside the collar/hood **opening**. Draw the torso behind the head, then a front
copy clipped to "everything except the opening" (`A.part(..., {clipPath: "M0,0 H… Z M<opening> Z"})`,
even-odd), with the opening extended straight up past the top so the jaw is never covered.
**Trace the opening from the garment drawing, never estimate it**: put the torso part on a green
background, zoom in, and read the real edge (a hoodie's is a narrow V ending at the drawstring
eyelets, not a wide U). An opening drawn too wide leaves the neck on top of the rims — the usual cause of "the neck is still over the collar". Keep slumped/tilted head poses small enough that the jaw stays
inside the opening.

### Code eyes on a traced head

Measure the empty eye whites, then draw pupil + lid clipped to each:

```bash
~/.animator-venv/bin/python -I -c "
import numpy as np; from PIL import Image; from scipy import ndimage
a=np.array(Image.open('reference/characters/<name>_parts/part_NN.png').convert('RGBA')).astype(int)
w=(a[...,:3].min(axis=2)>235)&(a[...,3]>0); lab,n=ndimage.label(w)
for i,sl in enumerate(ndimage.find_objects(lab),1):
  m=lab[sl]==i
  if m.sum()>2000: ys,xs=np.nonzero(m); print('cx',round(xs.mean()+sl[1].start),'cy',round(ys.mean()+sl[0].start),'rx',np.ptp(xs)//2,'ry',np.ptp(ys)//2)"
```

### Mouth anchor

The mouth goes where a mouth is: centred in the skin just under the nose (with a moustache, in the
arch between its two wings), not on the chin crease and not at the part's centre. Render the lower
face with a grid and read the arch centre off it:

```bash
~/.animator-venv/bin/python -I <skill-dir>/scripts/parts_to_svg.py grid \
  reference/characters/<name>_parts/part_NN.png --box <x,y,w,h of the lower face> -o /tmp/grid.png
```

Patches are scaled so the widest mouth spans about the nose's width, and masked with a soft oval
(template) so their own outline never shows. After placing, snapshot every mouth state and look at a
close crop of each — a wrong anchor is obvious at full size and invisible in a contact sheet.

Sample the skin colour near the eye for the lid fill (median of a 12 px patch). The character
template has the eye/lid/mouth markup ready to fill in.

## Talking characters (lip sync, free and native)

A talking character needs the full mouth set, separate brows and code eyes:

- **24 mouth shapes** (two 4×3 sheets, prompts in `chatgpt-prompts.md` §6): rest, mbp,
  mbp_release, ee, teeth, eh, aa, aa_max, o, oo, fv, l · th, ch, r, smile_closed, smile_talk, grin,
  laugh, smirk, frown, surprised, gritted, sad. Name traced parts `<name>/mouth-<shape>`.
- **6 brow pairs** (`data-brow`): neutral, raised, angry, worried, skeptical, happy.
- **Head drawn without eyes, brows or mouth** — all three are animated layers.

Pipeline for a line of dialogue or narration:

```bash
V=~/.animator-venv/bin/python; S=<skill-dir>/scripts
$V -I $S/align.py assets/voice/line.wav --script @assets/voice/line.txt -o assets/voice/line.words.json
$V -I $S/lipsync.py assets/voice/line.wav --words assets/voice/line.words.json [--emotions emo.json] \
   -o assets/voice/line.lipsync.json --js line1
```

**Word timings come from `align.py` (forced alignment), never from speech recognition.** ASR word
times on a cloned/TTS voice with pauses were up to 1.4 s wrong (a word placed inside silence, the
sentence ending 2 s early) — a viewer sees at once that the mouth does not match. `align.py` finds
where each sound of the known text is. It also exposes stray sound after the last word (TTS tails):
trim every clip to last word end + 0.2 s. Time **picture beats, gestures and SFX from the same
`words.json`**; if a scene was authored against other timings, wrap it with `A.warp(tl, anchors)`
and put lip sync and speech nods on the returned (real-clock) timeline.

In the scene (the `--js` output assigns `window.LINES[name]`, no fetch):

```js
A.mouthTrack(tl, "#hero", LINES.line1, 0.4);                 // offset = when the line starts
A.speechLife(tl, LINES.line1, 0.4, { nodSel: "#hero-nod" });
```

`lipsync.py` needs no other tool: CMU dictionary + Devanagari rules for phonemes, word timings
from `align.py`, vowels snapped to loudness peaks, 1-frame lead, guaranteed M/B/P and F/V
closures, in-betweens, flicker merge, emotion remap. Check it by eye: snapshot a few frames on
"म/ब/प" and "फ़/v" sounds — lips must be closed / teeth on lip there.

## Kit functions

All take the scene's GSAP timeline `tl` and land keys on whole frames (24 fps).

| function | does |
|---|---|
| `A.mount(hostSel, name, {id})` | inline a registered character into an SVG `<g>` host |
| `A.part(name, opts)` | markup for one traced part on its pivot (above) |
| `A.rigOrigins(root)` | set every `[data-pivot]` as the GSAP svgOrigin |
| `A.jointArm(opts)` / `A.armSet` / `A.armTo` / `A.armBeats` / `A.wave` / `A.gestureLean` | jointed arms and natural gestures (see above) |
| `A.symbols(names)` + `A.use(name, opts)` | repeated props (crowds, stacks, walls) share one drawing; inlining copies makes scenes too heavy |
| `A.splitLimb(name, opts, clipPolygon)` | `{back, front}` markup for a far arm/leg passing behind then in front of the body |
| `A.limbSel(id)` | selector for both copies of a split limb |
| `A.injectDefs(svg, {boil})` | adds filters: `boil-ink`, `boil`, `soft-bg`, `glow`, `grain` |
| `A.inkBoil(root)` | puts the boil filter on traced ink layers only |
| `A.boil(tl, "#boil-ink-turb", t0, t1, fps=12)` | re-seeds the wobble on twos — lines live while still |
| `A.boil(tl, "#grain-turb", t0, t1, 24, 40)` | grain re-seeded every frame |
| `A.blink(tl, rootSel, [t…])` | both lids close and open together (2 frames shut, 1 held, 3 open) |
| `A.states(tl, rootSel, "mouth", [[t,"o"],…])` | hard-switch replacement drawings (mouths, brows, poses) |
| `A.mouthTrack(tl, rootSel, lipsync, offset)` | play `lipsync.py` output; missing shapes fall back to the nearest drawing |
| `A.speechLife(tl, lipsync, offset, {nodSel, browRoot})` | nods on stressed beats (own wrapper), brow lifts on every other one |
| `A.lipFlap(tl, rootSel, words)` | crude fallback: open/close on word timings only |
| `A.breathe(tl, sel, t0, t1, {amount, period})` | finite sine yoyo, scale from the bottom |
| `A.take(tl, sel, t, toVars, {dip, squash})` | anticipation dip/squash → overshoot into the new pose → settle |
| `A.follow(tl, sel, t, rotation, {lag})` | late, damped echo of a parent move (moustache, hair, tie) |
| `A.shake(tl, sel, t, {dur, amp})` | seeded camera shake (gunshot, slam) |
| `A.particles(n, box, seed)` + `A.drift(tl, ".mote", …)` | dust/embers/snow in light |
| `A.captions(tl, ".cap")` | `.cap` divs with `data-in`/`data-out`: 2-frame fade in, hard cut out |
| `A.hatchAll(root)` | seeded hatching into `[data-hatch]` shapes (for code-drawn props/FX) |
| `A.rng(seed)` | mulberry32 — the only randomness allowed |

## Rules that keep it seek-safe

- No timers, `Date.now`, unseeded random, `repeat: -1`. Discrete changes are `tl.set` at frame times.
- One writer per property per element at a time. Idle bob on `y` + a gulp on `y` collide; give the
  second one a different property (`scaleY`) or a wrapper.
- Never put a CSS `transform` on something GSAP moves; `A.part` keeps layout in an inner group for
  that reason.
- Selectors are plain strings (`rootSel + " [data-lid]"`), never template literals — the HyperFrames
  bundler fails on them.
