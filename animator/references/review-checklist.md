# Review checklist

Every item here is a mistake a viewer caught in under a second on a real video made with this skill.
A contact sheet hides all of them: check **zoomed crops** and **frame strips from the render**.

## How to look

- One moment: `npx hyperframes snapshot --at <t> --no-end --keep -o .hyperframes/z --zoom "x,y,w,h" --zoom-scale 2`.
  Take one time per run; several times in one run can capture a heavy scene before it is seeked and
  show its un-animated state.
- Motion: after a render, pull a strip from the MP4 itself around each gesture and each line of
  dialogue (`ffmpeg -ss <t> -t 1.5 -i out.mp4 -vf "fps=12,scale=200:-1,tile=9x2" strip.jpg`).
- Lip sync: a per-frame strip of the mouth crop with the voice level under each frame and the
  aligned word times beside it. Lips must be closed on m/b/p (म ब प), teeth on lip for f/v, mouth at
  rest in pauses.

## Drawing and rig

- [ ] **Mouth** sits just under the nose (between the moustache wings, if any), not on the chin; its
      patch edge is invisible. Checked on every mouth shape, zoomed.
- [ ] **Eyes** are almonds with iris, pupil, a heavier upper lid line and a thin lower one. No bare
      ovals, no spiky lash wedges, no white corners past the lid lines. Checked open, half-closed, blinking.
- [ ] **Both eyes blink together.**
- [ ] **No limb is mirrored.** Thumbs point toward the body's midline when the palm faces the viewer.
- [ ] **Far arm** goes behind the torso at the shoulder and in front from the elbow.
- [ ] **Neck** shows only inside the collar/hood opening, and the opening was traced from the garment
      drawing, not estimated. Checked in the most tilted head pose too.
- [ ] **No white slivers**: armholes covered, no enclosed white inside limb parts.
- [ ] **Lighting is motivated**: the character's rim light has a visible source in the background
      (lamp, window, sun) on the same side. No decorative gradient behind a character.

## Motion

- [ ] **No teleporting hands.** Every gesture rises, lands on the stressed word, beats while held,
      and relaxes; arms are jointed.
- [ ] **A hello looks like a hello**: hand up beside the head/shoulder, forearm waving from the elbow.
      A palm held at the chest reads as "stop".
- [ ] One hand leads at a time; arms do not cross each other or reach across the body.
- [ ] Raised hands stay inside the frame (scale the character down for gesture room).
- [ ] Idle life everywhere: breathing, a blink every few seconds, line boil.

## Sound and timing

- [ ] Word timings come from `align.py`, not speech recognition. Picture beats, gestures and sound
      effects use the same timings as the lip sync.
- [ ] Stray sound after the last word of each voice clip is trimmed.
- [ ] Counted or listed items ("one, ten, fifty") have a real pause between them, in sound and picture.
- [ ] Loudness about −14 LUFS integrated, true peak under −1 dB, no sudden jump after a quiet part.
- [ ] Say plainly what you could not verify (you cannot hear the mix).

## Process

- [ ] The script was approved before any voice was generated.
- [ ] After fixes, the person gets a preview with the exact timestamps to look at; render only on request.
- [ ] Nothing was installed at system level, and no paid service was used, without asking.
