"""Speak text in a cloned voice on a Modal GPU (free $30/month credits on the Starter plan).

    uvx modal run modal_tts.py --text "नमस्ते" --ref ref.wav --out out.wav
    uvx modal run modal_tts.py --file script.txt --ref ref.wav --out-dir audio
    options: --lang hi · --emotion 0.7 · --pace 0.4 · a line may start with `0.9|0.3|`

The cheapest GPU (T4); the model is baked into the image once, so later runs skip the install and the
download; every line of a script goes in one call, so the model loads once; `modal run` stops the GPU
when the run ends. The reference clip is sent with each call and is not stored on Modal.
"""
import modal

app = modal.App("voice-clone")


def _download_model():
    import torch

    _load = torch.load
    torch.load = lambda *a, **k: _load(*a, **{**k, "map_location": torch.device("cpu")})
    from chatterbox.mtl_tts import ChatterboxMultilingualTTS

    ChatterboxMultilingualTTS.from_pretrained(device="cpu")


image = (
    modal.Image.debian_slim(python_version="3.11")
    .apt_install("ffmpeg")
    .pip_install("chatterbox-tts")
    .run_function(_download_model)
)


@app.cls(image=image, gpu="T4", scaledown_window=30, timeout=1800)
class TTS:
    @modal.enter()
    def load(self):
        from chatterbox.mtl_tts import ChatterboxMultilingualTTS

        self.model = ChatterboxMultilingualTTS.from_pretrained(device="cuda")

    @modal.method()
    def speak(self, lines: list, lang: str, ref: bytes) -> list:
        import io
        import tempfile
        import time

        import torchaudio as ta

        outs = []
        with tempfile.NamedTemporaryFile(suffix=".wav") as f:
            f.write(ref)
            f.flush()
            for i, (text, ex, cfg) in enumerate(lines, 1):
                t0 = time.time()
                wav = self.model.generate(text, language_id=lang, audio_prompt_path=f.name, exaggeration=ex, cfg_weight=cfg)
                print(f"line {i}/{len(lines)}: {wav.shape[-1] / self.model.sr:.1f}s of audio in {time.time() - t0:.1f}s")
                buf = io.BytesIO()
                ta.save(buf, wav.cpu(), self.model.sr, format="wav")
                outs.append(buf.getvalue())
        return outs


@app.local_entrypoint()
def main(text: str = "", file: str = "", ref: str = "ref.wav", out: str = "out.wav", out_dir: str = "audio",
         lang: str = "hi", emotion: float = 0.7, pace: float = 0.4):
    import os
    import sys
    from pathlib import Path

    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from lines import read_lines

    lines = read_lines(text, file, emotion, pace)
    audio = TTS().speak.remote(lines, lang, Path(ref).read_bytes())
    if file:
        Path(out_dir).mkdir(parents=True, exist_ok=True)
        for i, a in enumerate(audio, 1):
            (Path(out_dir) / f"{i:03d}.wav").write_bytes(a)
        print(f"wrote {len(audio)} files to {out_dir}/")
    else:
        Path(out).write_bytes(audio[0])
        print(f"wrote {out}")
