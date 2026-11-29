#!/usr/bin/env bash
# One-time setup for the animator skill. Free, local. Safe to re-run.
set -euo pipefail
VENV="$HOME/.animator-venv"

# vtracer wheels exist for CPython <= 3.14; 3.15 segfaults inside vtracer. Prefer 3.13.
PY=""
for v in 3.13 3.12 3.14 3.11; do
  for c in "/opt/homebrew/opt/python@$v/bin/python$v" "$(command -v python$v 2>/dev/null || true)"; do
    if [ -n "$c" ] && [ -x "$c" ]; then PY="$c"; break 2; fi
  done
done
[ -z "$PY" ] && { echo "Need Python 3.11-3.14 (brew install python@3.13)"; exit 1; }

if [ ! -x "$VENV/bin/python" ] || ! "$VENV/bin/python" -c 'import sys; assert sys.version_info < (3,15)' 2>/dev/null; then
  rm -rf "$VENV"; "$PY" -m venv "$VENV"
fi
"$VENV/bin/pip" install -q --upgrade vtracer pillow numpy scipy pronouncing torch torchaudio uroman 2>&1 | grep -v -i notice || true
"$VENV/bin/python" -c "import vtracer, PIL, numpy, scipy, torch, torchaudio, uroman; print('venv ok:', '$VENV')"

miss=0
command -v agent-desktop >/dev/null || { echo "MISSING: agent-desktop  ->  brew install agent-desktop   (https://agent-browser.dev/desktop)"; miss=1; }
command -v ffmpeg >/dev/null || { echo "MISSING: ffmpeg  ->  brew install ffmpeg"; miss=1; }
command -v npx >/dev/null || { echo "MISSING: Node.js (npx), needed for the HyperFrames CLI  ->  brew install node"; miss=1; }
if command -v agent-desktop >/dev/null; then
  agent-desktop permissions 2>/dev/null | grep -q '"accessibility":{"state":"granted"' || echo "Grant Accessibility to your terminal:  agent-desktop permissions --guide"
fi
[ "$miss" = 0 ] && echo "tools ok"
echo "Next: open https://chatgpt.com/ (signed in) in a browser window you are not using, or the ChatGPT desktop app."
