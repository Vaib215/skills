# voice-clone

Clone your own voice for free and make audio in it, in Hindi, Hinglish, English and 20 more languages. The open-source [Chatterbox Multilingual](https://github.com/resemble-ai/chatterbox) model (MIT) does the speaking; this skill does everything around it: it finds a clean clip of your voice, picks where to run it, writes your script the way the model reads best, and hands you the wav files.

## Install

**Claude Code**

```bash
git clone https://github.com/Vaib215/skills
mkdir -p ~/.claude/skills && cp -r skills/voice-clone ~/.claude/skills/
```

Then open Claude Code anywhere and say: **"clone my voice"** (or "मेरी आवाज़ clone करो").

**Other AI agents** (Codex, Cursor, Gemini CLI, …): put the `voice-clone` folder in your project and tell the agent: *"Read voice-clone/SKILL.md and follow it to clone my voice."*

## What it asks you for

1. **A clip of your voice:** a link to one of your own videos, or a voice memo. It finds a clean 10–15 s stretch by itself.
2. **Where to run it** (it suggests one after checking your computer):

| | Cost | Notes |
|---|---|---|
| **Your computer** | Free, unlimited | Best on an Apple Silicon Mac or an NVIDIA GPU. A one-time ~2 GB download |
| **Modal** | Free $30 credits a month | No queue, about ₹1 or less per line. Needs a free modal.com account |
| **Kaggle** | Free, about 30 GPU hours a week | Needs a phone-verified account. The GPU queue can make you wait |

Free tiers change: check modal.com/pricing and your Kaggle settings.

## Tips it follows for you

- **Hindi and Hinglish in Devanagari script.** English words can stay in English letters. Hinglish typed fully in English letters sounds bad, so it converts it first.
- **Emotion 0.7, pace 0.4** by default. Ask for "more emotion" or "calmer" and it tunes them.
- **One script, one run:** every line of a script is made in one go, so the model loads once.

## Only your own voice

Clone only your own voice, or one whose owner has clearly agreed. The skill will refuse anything else.

## Files

- `voice-clone/SKILL.md`: the instructions the agent follows.
- `voice-clone/scripts/prepare_ref.py`: finds and cleans the reference clip, from a file or a link.
- `voice-clone/scripts/setup_local.sh` and `speak_local.py`: run on your own computer.
- `voice-clone/scripts/modal_tts.py`: run on Modal.
- `voice-clone/scripts/kaggle_run.py`: run on a Kaggle GPU.
- `voice-clone/scripts/lines.py`: reads a script, including per-line emotion such as `0.9|0.3|text`.
