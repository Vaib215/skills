#!/usr/bin/env python3
"""Forced alignment: exact word timings for a KNOWN script (Hindi/English/mixed) on an audio file.

    ~/.animator-venv/bin/python align.py VOICE.wav --script @line.txt -o words.json

Why: whisper's word timestamps drift badly on cloned/TTS voices with pauses ("…") — words land in
silence and the sentence ends seconds early, so lip sync and gesture timing follow the wrong clock.
A forced aligner does not guess the words; it finds where each sound of the given text is.

Uses torchaudio's multilingual MMS_FA model (free, local, CPU; first run downloads ~1.2 GB) with
uroman romanisation. Output: [{"text", "start", "end", "score"}] in the script's own spelling,
drop-in for lipsync.py --words (no --script needed afterwards).
"""
import argparse, json, re, subprocess, sys

import numpy as np
import torch
import torchaudio


def load(path, sr=16000):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(sr), "-f", "f32le", "-"],
                         capture_output=True, check=True).stdout
    return torch.from_numpy(np.frombuffer(raw, dtype=np.float32).copy()).unsqueeze(0)


def romanise(words):
    import uroman as ur
    u = ur.Uroman()
    out = []
    for w in words:
        r = u.romanize_string(w).lower()
        r = re.sub(r"[^a-z']", "", r)
        out.append(r or "a")
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("audio"); ap.add_argument("--script", required=True); ap.add_argument("-o", "--out", required=True)
    a = ap.parse_args()
    txt = open(a.script[1:], encoding="utf-8").read() if a.script.startswith("@") else a.script
    words = [t for t in re.split(r"[\s।॥,.!?;:\"()\-—…]+", txt) if t]
    rom = romanise(words)

    bundle = torchaudio.pipelines.MMS_FA
    model = bundle.get_model(with_star=False)
    tok, aligner = bundle.get_tokenizer(), bundle.get_aligner()
    wav = load(a.audio, bundle.sample_rate)
    with torch.inference_mode():
        em, _ = model(wav)
    spans = aligner(em[0], tok(rom))
    ratio = wav.shape[1] / em.shape[1] / bundle.sample_rate
    out = []
    for w, sp in zip(words, spans):
        out.append({"text": w, "start": round(sp[0].start * ratio, 3), "end": round(sp[-1].end * ratio, 3),
                    "score": round(float(np.mean([s.score for s in sp])), 3)})
    json.dump(out, open(a.out, "w"), ensure_ascii=False)
    low = [o["text"] for o in out if o["score"] < 0.3]
    print(json.dumps({"out": a.out, "words": len(out), "low_confidence": low}, ensure_ascii=False))


if __name__ == "__main__":
    main()
