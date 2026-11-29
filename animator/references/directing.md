# Directing: story, beats, acting, camera, sound

## Story formula (what high-performing story Shorts share)

- A little-known **true** story (history, science, business, sport) with an ironic or emotional twist
  that recontextualises everything at the end ("Today millions cheer for him… almost none know why he
  picked up those guns").
- Opens mid-action with stakes in the first sentence. No intro, no "did you know".
- Present tense, short declaratives (3–8 words), concrete verbs. Quoted dialogue for key lines.
- A running counter or ticking device ("Two down, four to go." / "Day 11.") pulls through the middle.
- 240–290 words. Title = paradox + one emoji ("He Paid To Feed His Killers 🤔").
- Facts must be checked: cite sources in the project's SCRIPT.md; when unsure, say so to the person.

## Beat sheet

One row per sentence: `beat | words | seconds | shot size | who/what | action (acting verb) | camera | SFX`.
Each beat needs one read — one thing changes. Plan which character poses/parts each beat needs and
generate those parts sheets up front (see chatgpt-prompts.md §2).

## Shot grammar

- Shot sizes rotate: wide (place + who) → medium (action) → close-up (reaction) → insert (hands,
  object). Never two identical framings in a row.
- 1–4 s per shot; 8–14 s only for a "camera travels through" sequence (push from wide to a face,
  then an insert) — build it as one scene with camera keys.
- Peaks: 4–6 cuts of 8 frames each, a 1–2 frame white flash on gunshots/impacts, `A.shake`.
- Time passing: same plate and pose, alternate day/night grades on 6–10-frame cuts.
- Cut on the sentence end; captions change on the speech rhythm inside the shot.

## Acting with a cut-out rig

- Every emotional change is a take: `A.take` (anticipation → hit → settle), then **hold** the new face
  for at least 0.5 s. Faces never snap without the squash.
- Offset everything: head leads, moustache/hair follow 2–3 frames late (`A.follow`), arms 1–2 frames
  after the head, both eyes blink together (never offset the lids). Never move both arms identically.
- Eyes sell thought: pupils dart (2 frames) *before* the head turns.
- Idle life on every held shot: `A.breathe` + boil + one blink every 2–4 s (irregular).
- Lip flap only for on-screen dialogue; narration plays over closed or reacting mouths.
- Contact: hands stay on props, feet on floors; when a prop moves, the hands holding it move first.

## Camera (one `#cam` group per scene)

- Slow push (scale 1.00 → 1.06 over the shot, `sine.inOut`) as default life.
- Punch-in on the emotional word: +0.06–0.08 scale in 4 frames, `power3.out`.
- Parallax: plate moves ~30 % of the camera's travel; foreground props 130 %.
- Whip transitions: 6-frame horizontal move with a `feGaussianBlur` stdDeviation 0 → 30 → 0 on the
  stage, cut in the middle frame.

## Sound (free)

- Voice: the person's own recording, or their own TTS/voice clone, is the real thing. Free local TTS
  (macOS `say`) is a placeholder only; say so. **Get the script approved before generating voice.**
- Timings: `scripts/align.py` on every clip (never speech-recognition timestamps), then
  `scripts/lipsync.py` for any on-camera line. Trim stray sound after the last word.
- Lists and counts need air: if the voice runs "one, ten, fifty" together, splice 0.3 s of silence
  at the gaps between the words and re-align that clip.
- Music + SFX: any source the person is licensed to use (the HyperFrames CLI has
  `npx hyperframes media-use resolve --type bgm|sfx`); no non-commercial licences. A sound on every
  visible action.
- Mix: voice clear on top, music low; deliver about −14 LUFS integrated, true peak under −1 dB.
- Subtitles: build SRT files from `words.json`; keep the picture language-neutral (icons, names,
  numbers) if the video will carry more than one audio language.

## Verifying heavy scenes

`snapshot --at a,b,c` (several times in one run) can capture frames before a heavy scene has been
seeked, showing its un-animated state. Verify with one time per run (`--at t --no-end --keep -o dir`),
and after a render, pull frames from the MP4 itself (dense strips around each gesture) — that is
the only audit that shows teleports, frozen holds and overlaps.

## Review before showing

Work through `review-checklist.md`, zoomed. Then open the Studio preview and list the timestamps
where each beat or fix can be seen. Render only when the person asks.
