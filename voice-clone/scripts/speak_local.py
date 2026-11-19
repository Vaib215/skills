#!/usr/bin/env python3
"""Speak text in a cloned voice on this computer (Apple Silicon, NVIDIA or CPU). Free and unlimited.

    python speak_local.py --text "नमस्ते" --ref ref.wav --out out.wav
    python speak_local.py --file script.txt --ref ref.wav --out-dir audio
    options: --lang hi · --emotion 0.7 · --pace 0.4 · a line may start with `0.9|0.3|`
"""
import argparse
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lines import read_lines  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--text", default="")
    ap.add_argument("--file", default="")
    ap.add_argument("--ref", default="ref.wav")
    ap.add_argument("--out", default="out.wav")
    ap.add_argument("--out-dir", default="audio")
    ap.add_argument("--lang", default="hi")
    ap.add_argument("--emotion", type=float, default=0.7)
    ap.add_argument("--pace", type=float, default=0.4)
    a = ap.parse_args()
    lines = read_lines(a.text, a.file, a.emotion, a.pace)
    if not os.path.exists(a.ref):
        sys.exit(f"!! no reference clip at {a.ref}")

    import torch
    import torchaudio as ta

    device = "cuda" if torch.cuda.is_available() else "mps" if torch.backends.mps.is_available() else "cpu"
    # The checkpoints were saved on CUDA: open them on the CPU first, then move them.
    _load = torch.load
    torch.load = lambda *x, **k: _load(*x, **{**k, "map_location": torch.device("cpu")})
    from chatterbox.mtl_tts import ChatterboxMultilingualTTS

    t0 = time.time()
    model = ChatterboxMultilingualTTS.from_pretrained(device=device)
    print(f"model ready on {device} in {time.time() - t0:.0f}s", flush=True)

    if a.file:
        os.makedirs(a.out_dir, exist_ok=True)
    for i, (text, ex, cfg) in enumerate(lines, 1):
        t0 = time.time()
        wav = model.generate(text, language_id=a.lang, audio_prompt_path=a.ref, exaggeration=ex, cfg_weight=cfg)
        path = os.path.join(a.out_dir, f"{i:03d}.wav") if a.file else a.out
        ta.save(path, wav.cpu(), model.sr)
        print(f"line {i}/{len(lines)}: {path}, {wav.shape[-1] / model.sr:.1f}s of audio in {time.time() - t0:.1f}s", flush=True)


if __name__ == "__main__":
    main()
