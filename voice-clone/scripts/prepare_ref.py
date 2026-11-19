#!/usr/bin/env python3
"""Make a clean 10-15 s reference clip of someone's voice for cloning.

    python3 prepare_ref.py <file-or-url> [--out ref.wav] [--start 1:05] [--len 12]

Without --start it looks through the first few minutes for a stretch of continuous speech whose
pauses fall to real silence (so there is no background music), and takes the best one.
It only evens out the loudness: denoising makes clones sound worse.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile


def die(msg):
    sys.exit(f"!! {msg}")


def seconds(t):
    parts = [float(p) for p in str(t).split(":")]
    s = 0.0
    for p in parts:
        s = s * 60 + p
    return s


def fetch(url, folder):
    cmd = ["yt-dlp"] if shutil.which("yt-dlp") else (["uvx", "--from", "yt-dlp[default]@latest", "yt-dlp"] if shutil.which("uvx") else None)
    if not cmd:
        die("To use a link, install yt-dlp (brew install yt-dlp / pip install yt-dlp) or uv.")
    out = os.path.join(folder, "source.%(ext)s")
    r = subprocess.run(cmd + ["--no-playlist", "-f", "bestaudio", "-x", "--audio-format", "wav", "-o", out, url],
                       capture_output=True, text=True)
    if r.returncode != 0:
        die("Could not download the audio. If it says 403, the downloader is out of date: "
            "update yt-dlp (or use uvx, which takes the latest).\n" + r.stderr[-600:])
    return os.path.join(folder, "source.wav")


def speech_spans(src, scan):
    """Spans of speech between silences, from ffmpeg's silencedetect, over the first `scan` seconds."""
    r = subprocess.run(["ffmpeg", "-hide_banner", "-t", str(scan), "-i", src, "-af", "silencedetect=n=-40dB:d=0.3", "-f", "null", "-"],
                       capture_output=True, text=True)
    starts = [float(x) for x in re.findall(r"silence_start: ([\d.]+)", r.stderr)]
    ends = [float(x) for x in re.findall(r"silence_end: ([\d.]+)", r.stderr)]
    dur = re.search(r"Duration: (\d+):(\d+):([\d.]+)", r.stderr)
    total = min(scan, int(dur[1]) * 3600 + int(dur[2]) * 60 + float(dur[3])) if dur else scan
    # Speech runs from each silence end to the next silence start.
    edges = sorted([(e, "end") for e in ends] + [(s, "start") for s in starts])
    spans, cur = [], 0.0 if not edges or edges[0][1] != "end" else None
    for t, kind in edges:
        if kind == "end":
            cur = t
        elif cur is not None:
            spans.append((cur, t))
            cur = None
    if cur is not None:
        spans.append((cur, total))
    return spans, len(starts)


def pick(spans, want):
    """The window of about `want` seconds with the most speech and no pause over 1.2 s."""
    best = None
    for i in range(len(spans)):
        start, talk = spans[i][0], 0.0
        for j in range(i, len(spans)):
            if j > i and spans[j][0] - spans[j - 1][1] > 1.2:
                break
            end = spans[j][1]
            talk += spans[j][1] - spans[j][0]
            if end - start >= want * 0.8:
                if end - start > want * 1.4:
                    break
                score = talk / (end - start)
                if start >= 3 and (best is None or score > best[2]):
                    best = (start, end, score)
                break
    return best


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("source", help="an audio/video file, or a link to your own video")
    ap.add_argument("--out", default="ref.wav")
    ap.add_argument("--start", help="where to start, e.g. 65 or 1:05")
    ap.add_argument("--len", type=float, default=12.0, help="seconds, 10-15 is best")
    ap.add_argument("--scan", type=float, default=300.0, help="seconds of the source to search")
    a = ap.parse_args()

    if not shutil.which("ffmpeg"):
        die("ffmpeg is missing. macOS: brew install ffmpeg · Windows: winget install ffmpeg · Linux: sudo apt install ffmpeg")

    with tempfile.TemporaryDirectory() as tmp:
        src = fetch(a.source, tmp) if re.match(r"https?://", a.source) else a.source
        if not os.path.exists(src):
            die(f"No such file: {src}")

        if a.start is not None:
            start, length = seconds(a.start), a.len
        else:
            spans, silences = speech_spans(src, a.scan)
            if silences < 3:
                print("note: the pauses never fall to silence: there may be music or noise under the voice. Listen carefully.")
            got = pick(spans, a.len)
            if not got:
                die("Couldn't find a clean stretch on its own. Name one with --start (e.g. --start 1:05).")
            start, end, score = got
            start = max(0.0, start - 0.15)
            length = min(end + 0.2, start + a.len * 1.4) - start
            print(f"picked {start:.2f}s to {start + length:.2f}s ({score:.0%} speech)")

        r = subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-ss", f"{start:.3f}", "-t", f"{length:.3f}", "-i", src,
                            "-af", f"loudnorm=I=-18:TP=-1.5:LRA=11,afade=t=in:d=0.03,afade=t=out:st={max(0, length - 0.2):.3f}:d=0.2",
                            "-ac", "1", "-ar", "24000", a.out], capture_output=True, text=True)
        if r.returncode != 0:
            die(r.stderr[-600:])
    print(f"wrote {a.out} ({length:.1f} s). Listen to it before cloning: it should be only you, clear, no music.")


if __name__ == "__main__":
    main()
