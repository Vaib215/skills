#!/usr/bin/env python3
"""Speak a script in a cloned voice on a free Kaggle GPU, and bring the audio back.

    python3 kaggle_run.py --file script.txt --ref ref.wav --out-dir audio
    python3 kaggle_run.py --text "नमस्ते" --ref ref.wav --out-dir audio
    options: --lang hi · --emotion 0.7 · --pace 0.4 · a line may start with `0.9|0.3|`

Needs a Kaggle account with a verified phone (for notebook internet) and an API token. Uploads the
clip as a PRIVATE dataset, pushes a PRIVATE GPU notebook, waits, downloads the wavs.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lines import read_lines  # noqa: E402

KERNEL = r'''
import json, subprocess, sys, glob, time
# Kaggle's own torch and torchvision clash with the torch Chatterbox pins: install the matching set.
subprocess.run([sys.executable, "-m", "pip", "install", "-q", "chatterbox-tts", "torch==2.6.0", "torchaudio==2.6.0", "torchvision==0.21.0"], check=True)
import torch, torchaudio as ta
from chatterbox.mtl_tts import ChatterboxMultilingualTTS
LINES = json.loads(%r)
LANG = %r
ref = glob.glob("/kaggle/input/**/ref.wav", recursive=True)[0]
model = ChatterboxMultilingualTTS.from_pretrained(device="cuda" if torch.cuda.is_available() else "cpu")
for i, (text, ex, cfg) in enumerate(LINES, 1):
    t0 = time.time()
    wav = model.generate(text, language_id=LANG, audio_prompt_path=ref, exaggeration=ex, cfg_weight=cfg)
    ta.save(f"/kaggle/working/{i:03d}.wav", wav.cpu(), model.sr)
    print(f"line {i}/{len(LINES)}: {wav.shape[-1] / model.sr:.1f}s in {time.time() - t0:.1f}s", flush=True)
'''


def kaggle_cmd():
    if shutil.which("kaggle"):
        return ["kaggle"]
    if shutil.which("uvx"):
        return ["uvx", "--from", "kaggle@latest", "--with", "six", "kaggle"]
    sys.exit("!! Install the Kaggle CLI (pip install kaggle) or uv.")


def run(cmd, check=True):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if check and r.returncode != 0:
        sys.exit(f"!! {' '.join(cmd[-4:])} failed:\n{(r.stdout + r.stderr)[-800:]}")
    return (r.stdout + r.stderr).strip()


def username(K):
    """KAGGLE_USERNAME, else kaggle.json, else the owner of their notebooks, else ask."""
    if os.environ.get("KAGGLE_USERNAME"):
        return os.environ["KAGGLE_USERNAME"]
    try:
        return json.load(open(os.path.expanduser("~/.kaggle/kaggle.json")))["username"]
    except Exception:
        pass
    out = run(K + ["kernels", "list", "--mine", "--page-size", "1", "--csv"], check=False)
    if "401" in out or "Unauthorized" in out:
        sys.exit("!! Kaggle login failed. Create a token in Kaggle → Settings → API and save it where the CLI says.")
    rows = [r for r in out.splitlines()[1:] if "/" in r]
    return rows[0].split("/")[0] if rows else input("Your Kaggle username: ").strip()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--text", default="")
    ap.add_argument("--file", default="")
    ap.add_argument("--ref", default="ref.wav")
    ap.add_argument("--out-dir", default="audio")
    ap.add_argument("--lang", default="hi")
    ap.add_argument("--emotion", type=float, default=0.7)
    ap.add_argument("--pace", type=float, default=0.4)
    ap.add_argument("--wait-min", type=int, default=60, help="give up waiting after this many minutes")
    a = ap.parse_args()
    lines = read_lines(a.text, a.file, a.emotion, a.pace)
    K = kaggle_cmd()

    user = username(K)

    with tempfile.TemporaryDirectory() as tmp:
        ds = os.path.join(tmp, "ds")
        os.makedirs(ds)
        shutil.copy(a.ref, os.path.join(ds, "ref.wav"))
        json.dump({"title": "voice-clone-ref", "id": f"{user}/voice-clone-ref", "licenses": [{"name": "CC0-1.0"}]},
                  open(os.path.join(ds, "dataset-metadata.json"), "w"))
        exists = "ready" in run(K + ["datasets", "status", f"{user}/voice-clone-ref"], check=False)
        print("uploading the clip as a private dataset…", flush=True)
        run(K + (["datasets", "version", "-p", ds, "-m", "new clip"] if exists else ["datasets", "create", "-p", ds]))
        for _ in range(30):
            if "ready" in run(K + ["datasets", "status", f"{user}/voice-clone-ref"], check=False):
                break
            time.sleep(5)

        nb = os.path.join(tmp, "nb")
        os.makedirs(nb)
        open(os.path.join(nb, "speak.py"), "w", encoding="utf8").write(KERNEL % (json.dumps(lines, ensure_ascii=False), a.lang))
        json.dump({"id": f"{user}/voice-clone-speak", "title": "voice-clone-speak", "code_file": "speak.py", "language": "python",
                   "kernel_type": "script", "is_private": True, "enable_gpu": True, "enable_internet": True,
                   "dataset_sources": [f"{user}/voice-clone-ref"], "competition_sources": [], "kernel_sources": []},
                  open(os.path.join(nb, "kernel-metadata.json"), "w"))
        print("starting a private GPU notebook…", flush=True)
        run(K + ["kernels", "push", "-p", nb])

    t0, last = time.time(), ""
    while True:
        s = run(K + ["kernels", "status", f"{user}/voice-clone-speak"], check=False)
        state = s.split('"')[-2] if '"' in s else s
        if state != last:
            print(f"[{(time.time() - t0) / 60:.0f} min] {state}", flush=True)
            last = state
        if any(x in state for x in ("COMPLETE", "ERROR", "CANCEL")):
            break
        if time.time() - t0 > a.wait_min * 60:
            sys.exit(f"!! Still {state} after {a.wait_min} min. Kaggle's GPU queue is busy: try later, or use Modal / this computer.")
        time.sleep(20)

    os.makedirs(a.out_dir, exist_ok=True)
    run(K + ["kernels", "output", f"{user}/voice-clone-speak", "-p", a.out_dir], check=False)
    wavs = sorted(f for f in os.listdir(a.out_dir) if f.endswith(".wav"))
    if "ERROR" in last or not wavs:
        sys.exit(f"!! The notebook failed. Its log is in {a.out_dir}/voice-clone-speak.log")
    print(f"wrote {len(wavs)} files to {a.out_dir}/")


if __name__ == "__main__":
    main()
