# skills

Agent skills I use and share. Each folder is one skill: a `SKILL.md` the agent follows, plus any scripts it needs.

| Skill | What it does |
|---|---|
| [voice-clone](voice-clone/) | Clone your own voice for free with the open-source Chatterbox model (Hindi, Hinglish, English and 20 more languages), on your own computer, Modal or Kaggle. |
| [animator](animator/) | Make animated story videos and talking cartoon hosts for free: your own ChatGPT draws the characters as puppet parts, the skill traces, rigs and animates them, with gestures, expressions and lip sync to a real voice (English, Hindi or mixed). |

## Install

One command, with [skills.sh](https://skills.sh). It works for Claude Code, Codex, Cursor and other agents, and asks which skills and which agent you want:

```bash
npx skills add Vaib215/skills
```

Or pick one skill directly:

```bash
npx skills add Vaib215/skills --skill animator
npx skills add Vaib215/skills --skill voice-clone
```

Then open your agent and say what you want, for example **"clone my voice"** or **"make a 60-second animated short about …"**. Each skill checks its own requirements the first time it runs and tells you what is missing.

<details>
<summary>Manual install</summary>

```bash
git clone https://github.com/Vaib215/skills
mkdir -p ~/.claude/skills && cp -r skills/animator skills/voice-clone ~/.claude/skills/
```

Other agents: put the skill's folder in your project and tell the agent *"Read animator/SKILL.md and follow it."*
</details>

## Licence

MIT. See [LICENSE](LICENSE).
