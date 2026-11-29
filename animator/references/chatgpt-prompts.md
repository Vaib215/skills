# ChatGPT prompts that stay on-model

Paste the STYLE block into the first prompt of every chat, then refer back to it ("same style").
Fill the <angle brackets>. Keep one chat per character (or per small cast).

## STYLE block

```
STYLE: frame from a modern adult-animation short, NOT vintage newspaper ink. Crisp bold black
outlines with varied line weight, mostly flat saturated colour fills with one hard-edged shadow
tone, hatching only as sparse texture lines on wrinkles, hair and cloth folds. Caricatured faces:
big nose, deep wrinkles, bulging round eyes with small pupils, stubble dots. Skin is a hot
bubblegum pink (#F28C9A range) with red-pink cheeks for every character. Environment colours lean
cobalt blue (#223F73, #345DA3) in shadow and coral/peach (#F9948A, #E7B277) in light — strong
blue-shadow / warm-light complementary grade, crushed black ink. Cinematic lighting, low sun, long
cast shadows, soft-focus background. No text, no labels, no border.
```

## 1. Model sheet (first image in the chat)

```
Generate an image. Vertical 2:3. A character model sheet on a plain flat white background: the SAME
character three times side by side — front view, three-quarter view, side profile — full body,
neutral pose, plus one large close-up of the face with a <emotion> expression at the top right.
Character: <name>, <age, build, face, hair, facial hair, glasses/props, clothes with colours, one
signature prop>. <STYLE block>
```

Check it before going on: pink skin? cobalt shadows? crisp black line? If it came out beige/sepia
or orange-skinned, say "Good likeness, keep <name> exactly this design, but change the rendering
style for everything from now on: <STYLE block>" and generate the first key image with that.

## 2. Puppet-parts sheet (what gets traced)

```
Same <name>, same rendering style. Make a CUT-OUT PUPPET PARTS SHEET for 2D rigging, vertical 2:3,
on a flat pure WHITE background. Every part drawn separately with lots of white space between parts,
nothing touching or overlapping, each part complete (draw hidden areas too, like the full torso
behind where the arms would be):
1) HEAD in three-quarter front view facing slightly to screen-<left/right>, <hair, ears, nose,
   facial hair, glasses frames>, but the eye openings are EMPTY blank white eye whites with NO pupils,
   and NO mouth<, moustache only>.
2) TORSO without head and without arms: <clothes>, down to the <knees/waist>.
3) LEFT ARM in sleeve, bent at elbow, hand open.  4) RIGHT ARM in sleeve, bent at elbow, hand open.
5) Two HANDS <gripping / pointing / fist>.  6) <PROP> alone.
7) A row of 5 MOUTH shapes as skin patches <under that moustache>: closed frown, small open, wide open
   shouting, round O gasp, teeth-gritted.
8) A row of 3 BROW pairs: neutral, worried (inner ends up), angry.
No labels, no text, no shadows on the ground.
```

Why each instruction is there: empty eye whites → pupils and lids are drawn in code so gaze and
blinks animate; mouths as skin patches → they cover the chin cleanly when swapped; "complete, hidden
areas too" → nothing tears open when an arm swings; white space → `split` can separate parts.

Other poses of the same character are extra parts sheets: "same parts sheet, but <name> seen from
behind / sitting / running mid-stride / arm raised pointing". Name them `torso-sit`, `armR-point`…

## 3. Key image per shot (reference for layout, not traced)

```
Now SHOT <n>, vertical 9:16 full-bleed frame: <shot size> of <name> <action> in <place, time of
day>, <light direction>, <what is in the background>. Same style.
```

## 4. Background plate per location (traced)

```
Edit the last image (SHOT <n>). Produce the BACKGROUND PLATE only: the exact same place, lighting,
colours and framing, but with every person removed — extend the floor and walls naturally where they
stood. Same 9:16 size. No people, no text.
```

Reuse one plate for every shot in that location; reframe it in code (scale, crop, parallax).

## 5. Character layer from a key image (optional reference)

```
Now the CHARACTER LAYER for SHOT <n>: <name> exactly as in shot <n> (same pose, size and position in
a 9:16 frame, same lighting), isolated on a fully TRANSPARENT background (PNG with alpha). Nothing
else in the image.
```

Useful for checking rig proportions against the key pose (overlay at 50 % while placing parts).

## When ChatGPT drifts

- Different face from one image to the next → you left the chat, or the sheet scrolled far back.
  Say "use <name> exactly as in the model sheet above" or start a chat by re-attaching the sheet.
- Sepia / beige paper / orange skin → re-send the STYLE block.
- Text or labels on the sheet → "same image without any text or labels".
- It asks a clarifying question instead of drawing → answer briefly and add "generate it now".

## 6. Talking-character sheets (send together; ChatGPT desktop app in Codex mode saves them itself)

- **Head for lip sync:** "HEAD, exact FRONT view facing the camera, with hair, ears, nose, stubble and
  neck, but the eyes are EMPTY plain white eye whites with NO pupils and NO irises, there are NO
  eyebrows (plain skin where they go), and there is NO mouth (just skin where the mouth goes, no lips)."
- **Mouth sheet A (landscape 3:2, 4×3 grid):** "12 MOUTH shapes for lip-sync, all FRONT view, exactly
  the same scale, each centred exactly in its own equal cell, drawn as a patch of the face from just
  under the nose to just above the chin tip with the same skin and stubble, NO outline around the
  patch, in this order: relaxed closed rest; lips pressed (M B P); lips just parting after M B P; EE
  with teeth together; slightly open teeth visible (S T D K N); medium open (EH AE); open wide (AA);
  maximum open shout; rounded open O; small tight pucker (OO U W); upper teeth on lower lip (F V);
  open with tongue tip behind upper teeth (L, Hindi retroflex T D N)."
- **Mouth sheet B:** same rules: tongue between teeth (TH); lips flared forward with teeth (CH SH J);
  slightly rounded with teeth (R); closed gentle smile; smiling while talking; big toothy grin;
  laughing wide; one-sided smirk; closed frown; small surprised o; gritted teeth; sad slightly open.
- **Brows (landscape, one row):** neutral, raised, angry, worried, skeptical, happy arch.

Grids beat loose rows: `split` separates them reliably and every mouth lands at the same scale.

## 7. Gesture arms for a waist-up host (both sides)

Ask for each gesture **per side**, and say where the hand goes — otherwise ChatGPT draws forearms
reaching outward and, at a talking-head framing, the hand lands outside the frame:

"the arm on the SCREEN-<LEFT|RIGHT> of the front-facing character (his <RIGHT|LEFT> arm), shoulder
at the top of each part, upper arm hanging at his side, elbow bent, forearm crossing INWARD toward
the middle of his chest so the hand is in front of his chest; correct anatomy for a <RIGHT|LEFT>
hand seen from the front (palm to viewer: thumb toward the middle of the body). Do not mirror the
other arm."  Poses: open palm up (explain), index finger up (point), open palm to viewer (stop).

Check each traced arm on the rig before animating: hand inside the frame, thumb toward the midline.

## 8. Jointed arm pieces (for any character that gestures)

One landscape sheet, strict 2 rows × 6 columns, "each piece centred in its own cell, standing
VERTICALLY and STRAIGHT, one consistent scale": row 1 = the screen-left arm, row 2 = the screen-right
arm ("correct anatomy for that side, do NOT mirror row 1"). Columns: UPPER ARM only (shoulder cap at
top, rounded elbow end at bottom); FOREARM only (rounded elbow end at the BOTTOM, cuff at the TOP);
then hands with "wrist at the bottom, fingers pointing up, clean rounded wrist stub": relaxed (back
of hand), open palm to viewer (wave), loose explaining hand, pointing. Ask for a rim-light line on
one sleeve edge and a cool highlight on the other so dark sleeves read against a dark jacket.
Cells are not reliably strict: use `split` (connected parts) and name by position, not a grid cut.
