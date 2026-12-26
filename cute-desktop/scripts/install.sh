#!/bin/bash
# Build cute-desktop from src/ and link it into ~/.local/bin (needs the Xcode command line tools).
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v swiftc >/dev/null 2>&1; then
  echo "!! swiftc is missing. Install the Xcode command line tools: xcode-select --install"
  exit 1
fi
mkdir -p build
# Build to a temp file and rename: replacing in place can break a cute-desktop that's running.
tmp="build/cute-desktop.$$"
swiftc -O -swift-version 5 -o "$tmp" src/*.swift
mv -f "$tmp" build/cute-desktop
mkdir -p "$HOME/.local/bin"
ln -sf "$PWD/build/cute-desktop" "$HOME/.local/bin/cute-desktop"
# Stop a running overlay helper so the next drawing starts the new build.
pkill -9 -f '^/.*cute-desktop overlay-daemon$' 2>/dev/null || true
echo "ok: built $(du -h build/cute-desktop | cut -f1) -> ~/.local/bin/cute-desktop"
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "note: add ~/.local/bin to your PATH (or call $PWD/build/cute-desktop)";; esac
"$PWD/build/cute-desktop" apps >/dev/null 2>&1 || echo "next: give your terminal (or agent app) Accessibility permission: System Settings → Privacy & Security → Accessibility. Screen Recording is needed only for ocr and see."
