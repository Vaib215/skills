---
name: voice-clone
description: Clone the user's own voice for free and speak any text in it, with the open-source Chatterbox Multilingual model (23 languages incl. Hindi and English, MIT licence). Gets a clean 10-15 s reference clip (from a file, a video, a YouTube link of their own, or a recording), then runs on the user's own computer (unlimited, free), a free Modal account ($30/month credits, no queue) or a free Kaggle GPU (~30 h/week, can queue). Handles Hinglish scripts, emotion and pace, and whole scripts in one batch. Use for "clone my voice", "voice clone", "make audio in my voice", "voiceover in my voice", "TTS with my voice", "ElevenLabs alternative", "free voice cloning", "मेरी आवाज़ clone करो".
---

# Voice clone

You set up a free clone of the person's own voice and make audio with it. Talk in short, plain lines: most people asking for this want it to just work. Do the steps yourself; ask only what you cannot find out.

`SKILL_DIR` below is the folder this file is in. Work in a folder of the person's choosing (default `~/voice-clone`), and keep everything you make there.

## 0. One rule first

Only the person's own voice, or a voice whose owner has clearly agreed. If the clip is of someone else (a celebrity, a politician, a friend who has not agreed), say no once, kindly, and offer to use their own voice instead. Don't make audio meant to trick anyone into thinking a real person said it.

## 1. The reference clip (10-15 s)

This decides how good the clone sounds. Ask where their voice is, in one message:

- **A video or podcast of theirs** (a YouTube link, an mp4, a voice note) — the best source: they talk naturally, the mic is good.
- **A recording they make now** — fine on a phone's voice-memo app, close to the mouth, in a quiet room. Live recording through a laptop mic or a phone mic streamed to a computer (Continuity) usually sounds bad or choppy: prefer a voice memo they send over.

Then:

```bash
python3 SKILL_DIR/scripts/prepare_ref.py <file-or-url> --out ref.wav            # finds a clean 12 s of speech by itself
python3 SKILL_DIR/scripts/prepare_ref.py <file-or-url> --start 1:05 --len 12 --out ref.wav   # or a stretch they name
```

It needs `ffmpeg` (and `yt-dlp` for links; it runs the latest through `uvx` when it is not installed). It picks a stretch of continuous speech whose pauses drop to real silence, which means there is no background music, and only evens out the loudness. **Do not denoise or EQ the clip**: it makes the clone sound worse.

Ask them to listen to `ref.wav` (`afplay ref.wav` on a Mac) and say if it is clean and clearly them. You cannot hear: never call a clip good on the numbers alone. If it has music, another voice or echo, take another stretch.

## 2. Where it runs

Check the computer first (`uname -m`, `sysctl -n machdep.cpu.brand_string hw.memsize` on a Mac, `nvidia-smi` elsewhere), then recommend one, in one short message:

| | Cost | Speed | Good for |
|---|---|---|---|
| **This computer** | Free, unlimited | NVIDIA GPU: fast. Apple Silicon works but is slow on a base chip (measured: an 8 GB M1 took 2.5 min for a 4 s line, so ~35× the audio's length). CPU only: slower still | People with a GPU or a newer Mac, or who don't mind leaving it running. Say the speed honestly before they pick it |
| **Modal** | Free $30 of credits a month (Starter plan), then pay per second. A line costs well under ₹1 / $0.01 on a T4 | No queue. ~1.5-2 min to start, then ~8 s a line | Older laptops, Windows without a GPU, lots of lines at once |
| **Kaggle** | Free, about 30 GPU hours a week. Needs a phone-verified account for internet | The GPU can sit in a queue for many minutes | Free with no card, when waiting is fine |

Check the free tiers against modal.com/pricing and the Kaggle settings page when it matters: they change.

### This computer

```bash
bash SKILL_DIR/scripts/setup_local.sh            # once: a Python 3.11 env with Chatterbox in ./.venv (uses uv; ~2 GB model on first run)
.venv/bin/python SKILL_DIR/scripts/speak_local.py --text "नमस्ते दोस्तों!" --ref ref.wav --out out.wav
.venv/bin/python SKILL_DIR/scripts/speak_local.py --file script.txt --ref ref.wav --out-dir audio
```

The first run downloads the model (~2 GB). Run long scripts in the background.

### Modal

The person makes a free account at modal.com, then once: `uvx modal setup` (opens the browser to log in). Then:

```bash
uvx modal run SKILL_DIR/scripts/modal_tts.py --text "..." --ref ref.wav --out out.wav
uvx modal run SKILL_DIR/scripts/modal_tts.py --file script.txt --ref ref.wav --out-dir audio
```

The first run builds the image with the model inside (~10 min, once). `modal run` stops the GPU when it ends, so nothing is left running. Send a whole script in one run: the start-up is the expensive part.

### Kaggle

The person makes a Kaggle account, verifies their phone (Settings) so notebooks get internet, and creates an API token (Settings → API → Create New Token). Save it where the Kaggle CLI looks (`~/.kaggle/kaggle.json`, or the `access_token` file the newer CLI makes). Then:

```bash
python3 SKILL_DIR/scripts/kaggle_run.py --file script.txt --ref ref.wav --out-dir audio
```

It uploads the clip as a **private** dataset, pushes a private GPU notebook, waits (printing the status), and downloads the wavs. If it waits in the queue for a long time, say so and offer Modal or this computer.

## 3. The script

- **One sentence or short paragraph per line** in `script.txt`. Each line becomes `001.wav`, `002.wav`, ….
- **Hindi and Hinglish are written in Devanagari.** English words may stay in English letters: `दोस्तों, आज का video बहुत interesting है।` reads well. Hinglish typed fully in English letters (`doston aaj ka video…`) sounds terrible: convert it to Devanagari yourself before you send it, keeping English words in English letters, and show them the converted script.
- **Language:** `--lang hi` (Hindi/Hinglish, the default), `en`, or any of: ar da de el en es fi fr he hi it ja ko ms nl no pl pt ru sv sw tr zh.
- Punctuation shapes the delivery: `!`, `?` and `...` change it audibly.

## 4. Emotion and pace

- `--emotion` (Chatterbox `exaggeration`, default **0.7**): 0.5 is calm and flat, 0.7 natural with feeling, 0.9+ dramatic, above ~1.1 it can turn unstable.
- `--pace` (Chatterbox `cfg_weight`, default **0.4**): lower is slower and more relaxed; pair low pace with high emotion.
- One line can set its own: `0.9|0.3|और ये सबसे मज़ेदार part है!`
- When they say it sounds flat, make one line at 0.5/0.5, 0.7/0.4 and 0.9/0.3 in one run and let them pick. A livelier reference clip also helps every line.

## 5. Report

Say where the files are, how long the audio is, and that you did not listen to it. Ask them to play one (`afplay audio/001.wav` on a Mac). Offer to change emotion, pace or the reference clip. Don't oversell it.
