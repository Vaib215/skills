# skills

Agent skills I use and share. Each folder is one skill: a `SKILL.md` the agent follows, plus any scripts it needs.

| Skill | What it does |
|---|---|
| [voice-clone](voice-clone/) | Clone your own voice for free with the open-source Chatterbox model (Hindi, Hinglish, English and 20 more languages), on your own computer, Modal or Kaggle. |

## Install

**Claude Code**

```bash
git clone https://github.com/Vaib215/skills
mkdir -p ~/.claude/skills && cp -r skills/voice-clone ~/.claude/skills/
```

Then open Claude Code and say what the skill does, for example **"clone my voice"**.

**Other AI agents** (Codex, Cursor, Gemini CLI, …): put the skill's folder in your project and tell the agent: *"Read voice-clone/SKILL.md and follow it."*

## Licence

MIT. See [LICENSE](LICENSE).
