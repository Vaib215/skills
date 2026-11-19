#!/bin/bash
# One-time: a Python 3.11 environment with Chatterbox in ./.venv (in the current folder).
set -e
if ! command -v uv >/dev/null 2>&1; then
  echo "!! uv is missing. Install it: curl -LsSf https://astral.sh/uv/install.sh | sh   (Windows: winget install astral-sh.uv)"
  exit 1
fi
command -v ffmpeg >/dev/null 2>&1 || echo "!! ffmpeg is missing (needed for the reference clip). macOS: brew install ffmpeg · Windows: winget install ffmpeg · Linux: sudo apt install ffmpeg"
uv venv --python 3.11 .venv -q
uv pip install --python .venv/bin/python -q chatterbox-tts "setuptools<81"   # perth (the watermark) still imports pkg_resources
echo "ok: .venv ready. The model (~2 GB) downloads on the first run."
