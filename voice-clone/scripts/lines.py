"""Shared: read a script into (text, emotion, pace) lines. A line may start with `0.9|0.3|`."""
from pathlib import Path


def parse(line, emotion=0.7, pace=0.4):
    parts = line.split("|", 2)
    if len(parts) == 3:
        try:
            return parts[2].strip(), float(parts[0]), float(parts[1])
        except ValueError:
            pass
    return line.strip(), emotion, pace


def read_lines(text="", file="", emotion=0.7, pace=0.4):
    if file:
        raw = [l for l in Path(file).read_text(encoding="utf8").splitlines() if l.strip()]
    elif text:
        raw = [text]
    else:
        raise SystemExit('give --text "..." or --file script.txt')
    return [parse(l, emotion, pace) for l in raw]
