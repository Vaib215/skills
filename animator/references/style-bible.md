# Style bible — the flat-ink storytelling look

Measured from three high-performing illustrated-story Shorts (1–2.4M views each; 1080×1920,
24 fps, 90–105 s). Use it to judge every ChatGPT image and every rendered frame. A style is a set
of choices anyone may use; characters, stories and frames belong to their makers — make your own.

## Drawing

- **Line:** thick, confident black ink (#090D10 – #0B0D10) on every silhouette; thinner interior
  lines for wrinkles, folds, knuckles. Lines vary in weight (thick on the shadow side and at
  overlaps). Sparse hatching as texture on skin, hair, cloth — not cross-hatched shading.
- **Fills:** flat cel colour with one hard-edged shadow tone. No gradients on characters.
- **Faces:** caricatured and a bit grotesque: big noses, deep wrinkles, bulging round eyes with small
  pupils, stubble dots, moles, gappy teeth. Everyone has **hot-pink / salmon skin** (#F28C9A –
  #FD8274) with redder cheeks, whatever the setting.
- **Bodies:** big heads (head width ≈ 0.6 × shoulders), hands drawn large and fleshy.
- **Backgrounds:** painterly and softer than characters, simplified shapes, depth of field on far
  planes, strong directional light: low sun, long cast shadows, light shafts through doors/windows.

## Light must be motivated and shared

Characters and backgrounds are lit by the same sources. Decide the key once per location (e.g. warm
lamp/window from screen-left) and ask for it in every sheet, part and plate for that location: rim
light on the key side, cobalt shadow on the other. Never put a character on a decorative gradient or
glow with no source — it reads as wrong lighting immediately . Talking
heads get a real traced set (desk, room, studio) whose lamp/window explains the rim on the face.

## Colour and grade (measured)

| | value |
|---|---|
| Ink / crushed black | #090D10 |
| Deep cobalt (shadows, night) | #223F73 |
| Cobalt | #345DA3 |
| Periwinkle (lit blue) | #798DB6 |
| Slate | #242632 |
| Coral (sunset, warm light) | #F9948A |
| Burnt orange | #DA6C4A |
| Rose | #C77683 |
| Pink-lavender highlight | #E3BCCA |
| Sand / mustard | #E7B277 |
| Olive | #948A5F |
| Lavender | #BAAAC4 |

- Luma (8-bit): black point 0, low ~52–76, mean 107–130, high 156–175, white 255. Mid-key, punchy.
- Saturation mean 23–36 / 128: rich but not neon.
- Hue mean 190–235°: blue-dominant. The signature is a **complementary split**: cobalt/indigo
  shadows against coral/peach light. Night scenes go fully cobalt; day exteriors go coral + sky blue.
- One palette per sequence (e.g. dusk = coral + cobalt; palace = royal blue + saffron + pink).
- Grade in code over the whole frame: a warm screen-blend leak from the light side (~0.3 opacity), a
  blue-black vignette (#10183A at ~0.55 in the corners), grain at ~0.07 overlay re-seeded every frame.

## Captions

- 1–3 words per chunk, cut on speech rhythm ("Six men ride up / to the farm / and shoot / a man dead.").
- Mustard yellow #E8B10A, heavy geometric sans with single-storey "a" (Futura Heavy look; bundled
  stand-in: **Outfit 800**), ~76 px, black outline ~10–11 px (`-webkit-text-stroke` + `paint-order: stroke fill`).
- Centred, around y ≈ 1400–1530 of 1920 (lower than the platform safe zone; the style accepts
  that — keep it if you want the look, and mention the safe-zone warning).
- Each chunk fades in over ~2 frames and cuts out. No pop, no bounce, no word highlight.

## Edit rhythm

- ~160 words/min narration; 240–290 words → 90–105 s.
- About one shot per sentence; shots 1–4 s, with occasional long 8–14 s sequences where the camera
  moves through several framings (push-in, reveal, insert close-up) without a hard cut.
- Action peaks: bursts of 0.33 s cuts (5 in a row), white muzzle-flash frames, whip-pans.
- Montage of time passing: same composition, day ↔ night flicker cuts.
- Frame 0 is already action (riders charging, a man being dragged) — never a title card.
- Sound: one narrator, constant music bed, dense SFX on every visible action (hooves, gunshots,
  whooshes, crowd). Mixed loud and compressed (≈ −17 LUFS, LRA 3.5); deliver at −14 LUFS for Shorts.
