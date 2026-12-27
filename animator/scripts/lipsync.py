#!/usr/bin/env python3
"""Free, native lip-sync for code-rigged characters: audio + word timings -> per-frame mouth shapes.

    ~/.animator-venv/bin/python lipsync.py VOICE.wav --words transcript.json -o lipsync.json
        [--script @narration.txt] [--emotions emotions.json] [--fps 24] [--lead 1]

Best input: words.json from align.py (forced alignment of the known script) — then --script is not
needed. --script exists for ASR transcripts, whose spelling is unreliable and whose timings drift on
TTS voices; prefer align.py.

transcript.json: word timings, ideally from align.py (list of
{text|word, start, end}, or {"words": [...]}). Hindi words in Devanagari, English words in Latin —
mixed lines are fine.
emotions.json (optional): [{"start": 0, "end": 2.5, "emotion": "happy"}, …]
    emotions: neutral | happy | angry | sad | surprised | smug

Output (lipsync.json):
  {"fps", "shapes": [...], "frames": [shape per frame], "cues": [[t, shape], …] (changes only),
   "emphasis": [t, …] (stressed, loud syllables: nod / brow-raise points), "speaking": [[s, e], …]}

How it gets precise without a phoneme recogniser:
  1. Pronunciation: English via the CMU dictionary (`pronouncing`), letter rules as fallback;
     Devanagari read akshara by akshara (matras, halant, anusvara, nukta, final-schwa deletion).
  2. Timing: phonemes share the word's span by weight (vowels long, stops short), then vowel centres
     are warped onto the loudness peaks inside that word — syllables land where they are heard.
  3. Size: open vowels go bigger or smaller with loudness (aa_max on shouted peaks, eh when soft).
  4. Animator rules: mouth leads sound by `lead` frames; M/B/P and F/V closures always get a frame;
     closed->wide jumps get an in-between (mbp_release / teeth); 1-frame flickers are merged.
  5. Emotion: shapes are remapped per segment (happy talks through a smile, angry through teeth…).
"""
import argparse, json, re, subprocess, sys
from functools import lru_cache

import numpy as np

SHAPES = ["rest", "mbp", "mbp_release", "ee", "teeth", "eh", "aa", "aa_max", "o", "oo", "fv", "l",
          "th", "ch", "r", "smile_closed", "smile_talk", "grin", "laugh", "smirk", "frown",
          "surprised", "gritted", "sad"]
CRITICAL = {"mbp", "fv"}          # closures the eye must see, even when shorter than a frame
OPEN = {"aa", "aa_max", "o", "laugh", "eh", "smile_talk"}
CLOSED = {"rest", "mbp", "smile_closed", "frown", "smirk"}

# ---------- English (ARPAbet) ----------
ARPA = {
    "AA": ["aa"], "AE": ["eh"], "AH": ["eh"], "AO": ["o"], "AW": ["aa", "oo"], "AY": ["aa", "ee"],
    "EH": ["eh"], "ER": ["r"], "EY": ["eh", "ee"], "IH": ["teeth"], "IY": ["ee"], "OW": ["o", "oo"],
    "OY": ["o", "ee"], "UH": ["oo"], "UW": ["oo"],
    "B": ["mbp"], "M": ["mbp"], "P": ["mbp"], "F": ["fv"], "V": ["fv"], "TH": ["th"], "DH": ["th"],
    "S": ["teeth"], "Z": ["teeth"], "T": ["teeth"], "D": ["teeth"], "N": ["teeth"], "K": ["teeth"],
    "G": ["teeth"], "NG": ["teeth"], "Y": ["ee"], "HH": ["eh"], "L": ["l"], "R": ["r"], "W": ["oo"],
    "CH": ["ch"], "JH": ["ch"], "SH": ["ch"], "ZH": ["ch"],
}
VOWELS = {"AA", "AE", "AH", "AO", "AW", "AY", "EH", "ER", "EY", "IH", "IY", "OW", "OY", "UH", "UW"}
LETTER_RULES = [("tion", ["ch", "eh", "teeth"]), ("th", ["th"]), ("sh", ["ch"]), ("ch", ["ch"]),
                ("ph", ["fv"]), ("oo", ["oo"]), ("ee", ["ee"]), ("ea", ["ee"]), ("ai", ["eh", "ee"]),
                ("ou", ["aa", "oo"]), ("ow", ["o", "oo"]), ("qu", ["teeth", "oo"]),
                ("a", ["eh"]), ("e", ["eh"]), ("i", ["ee"]), ("o", ["o"]), ("u", ["oo"]), ("y", ["ee"]),
                ("b", ["mbp"]), ("m", ["mbp"]), ("p", ["mbp"]), ("f", ["fv"]), ("v", ["fv"]), ("w", ["oo"]),
                ("l", ["l"]), ("r", ["r"]), ("j", ["ch"])]


def english(word):
    try:
        import pronouncing
        ph = pronouncing.phones_for_word(word.lower())
    except Exception:
        ph = []
    if ph:
        out = []
        for p in ph[0].split():
            base, stress = re.sub(r"\d", "", p), (p[-1] if p[-1].isdigit() else None)
            vis = ARPA.get(base, ["teeth"])
            unstressed_schwa = base == "AH" and stress == "0"
            for i, v in enumerate(vis):
                if unstressed_schwa:
                    v = "teeth"
                out.append({"v": v, "vowel": base in VOWELS and i == 0, "stress": stress == "1"})
        return out
    out, w, i = [], word.lower(), 0
    while i < len(w):
        for k, vis in LETTER_RULES:
            if w.startswith(k, i):
                for v in vis:
                    out.append({"v": v, "vowel": k[0] in "aeiouy", "stress": False})
                i += len(k); break
        else:
            if w[i].isalpha():
                out.append({"v": "teeth", "vowel": False, "stress": False})
            i += 1
    return out


# ---------- Hindi (Devanagari) ----------
H_VOWEL = {"अ": "eh", "आ": "aa", "इ": "ee", "ई": "ee", "उ": "oo", "ऊ": "oo", "ए": "eh", "ऐ": "eh",
           "ओ": "o", "औ": "o", "ऋ": "r", "ऑ": "o"}
H_MATRA = {"ा": "aa", "ि": "ee", "ी": "ee", "ु": "oo", "ू": "oo", "े": "eh", "ै": "eh", "ो": "o",
           "ौ": "o", "ृ": "r", "ॉ": "o"}
H_CONS = {}
for chars, v in [("कखगघङ", "teeth"), ("चछजझञ", "ch"), ("टठडढणड़ढ़", "l"), ("तथदधन", "teeth"),
                 ("पबभम", "mbp"), ("फ", "mbp"), ("य", "ee"), ("र", "r"), ("ल", "l"), ("व", "fv"),
                 ("शष", "ch"), ("स", "teeth"), ("ह", "eh"), ("क़ख़ग़ज़", "teeth"), ("फ़", "fv")]:
    for c in chars:
        H_CONS[c] = v
HALANT, NUKTA, ANUSVARA, CHANDRA, VISARGA = "्", "़", "ं", "ँ", "ः"


def hindi(word):
    w = re.sub(r"[^ऀ-ॿ]", "", word)
    out = []
    chars = list(w)
    i = 0
    while i < len(chars):
        c = chars[i]
        nxt = chars[i + 1] if i + 1 < len(chars) else ""
        if nxt == NUKTA:
            c = c + NUKTA; i += 1
            nxt = chars[i + 1] if i + 1 < len(chars) else ""
        if c in H_VOWEL:
            out.append({"v": H_VOWEL[c], "vowel": True, "stress": False})
        elif c in H_CONS or c[0] in H_CONS:
            out.append({"v": H_CONS.get(c, H_CONS.get(c[0])), "vowel": False, "stress": False})
            if nxt in H_MATRA:
                out.append({"v": H_MATRA[nxt], "vowel": True, "stress": nxt in "ाीूोौ"}); i += 1
            elif nxt == HALANT:
                i += 1
            else:
                out.append({"v": "eh", "vowel": True, "stress": False, "schwa": True})
        elif c in (ANUSVARA, CHANDRA):
            nxt_cons = chars[i + 1] if i + 1 < len(chars) else ""
            out.append({"v": "mbp" if H_CONS.get(nxt_cons) == "mbp" else "teeth", "vowel": False, "stress": False})
        elif c in H_MATRA:  # stray matra
            out.append({"v": H_MATRA[c], "vowel": True, "stress": False})
        i += 1
    # schwa deletion: the inherent vowel of the last consonant is not spoken (कमल -> kamal)
    if len(out) > 2 and out[-1].get("schwa"):
        out.pop()
    return out


def phones(word):
    if re.search(r"[ऀ-ॿ]", word):
        return hindi(word)
    w = re.sub(r"[^A-Za-z']", "", word)
    return english(w) if w else []


# ---------- audio ----------
def load_audio(path, sr=16000):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(sr), "-f", "f32le", "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.float32), sr


def envelope(x, sr, hop=0.01, win=0.025):
    h, w = int(sr * hop), int(sr * win)
    n = max(1, (len(x) - w) // h + 1)
    idx = np.arange(w)[None, :] + h * np.arange(n)[:, None]
    fr = x[np.clip(idx, 0, len(x) - 1)]
    rms = np.sqrt((fr ** 2).mean(axis=1) + 1e-12)
    k = np.array([1, 2, 3, 2, 1], float); k /= k.sum()
    return np.convolve(rms, k, mode="same"), hop


def peaks_in(env, hop, s, e, n, min_sep=0.06):
    a, b = int(s / hop), max(int(s / hop) + 1, int(e / hop))
    seg = env[a:b]
    if len(seg) < 3 or n <= 0:
        return []
    cand = [i for i in range(1, len(seg) - 1) if seg[i] >= seg[i - 1] and seg[i] >= seg[i + 1]]
    cand.sort(key=lambda i: -seg[i])
    chosen = []
    for i in cand:
        if all(abs(i - j) * hop >= min_sep for j in chosen):
            chosen.append(i)
        if len(chosen) == n:
            break
    return sorted((a + i) * hop for i in chosen) if len(chosen) == n else []


WEIGHT = {"aa": 1.8, "aa_max": 1.8, "o": 1.7, "eh": 1.5, "ee": 1.4, "oo": 1.5, "r": 1.1,
          "mbp": 0.8, "teeth": 0.9, "fv": 1.0, "th": 1.0, "ch": 1.1, "l": 0.9}


def align_word(ph, s, e, env, hop):
    """Return [(start, end, phone)] covering [s, e], vowels warped onto loudness peaks."""
    if not ph:
        return []
    w = np.array([WEIGHT.get(p["v"], 1.0) * (1.25 if p["vowel"] else 1.0) for p in ph])
    edges = s + (e - s) * np.concatenate([[0], np.cumsum(w) / w.sum()])
    vidx = [i for i, p in enumerate(ph) if p["vowel"]]
    pk = peaks_in(env, hop, s, e, len(vidx))
    if pk:
        src = [s] + [(edges[i] + edges[i + 1]) / 2 for i in vidx] + [e]
        dst = [s] + pk + [e]
        if all(np.diff(dst) > 0):
            edges = np.interp(edges, src, dst)
    return [(edges[i], edges[i + 1], ph[i]) for i in range(len(ph))]


def locate(segs, times):
    """Which phoneme owns each frame time, in one pass. Phonemes may overlap and be in any order.
    Returns, per time, the index of the first phoneme sounding and of the last one listed that is over
    (-1 = none), and per phoneme whether any time lands inside it."""
    begin, end = (np.searchsorted(times, [sg[k] for sg in segs]) for k in (0, 1))
    now, past = np.full(len(times), -1), np.full(len(times) + 1, -1)
    for i in reversed(range(len(segs))):  # backwards, so the first of overlapping phonemes stays on top
        now[begin[i]:end[i]] = i
    np.maximum.at(past, end, np.arange(len(segs)))
    return now, np.maximum.accumulate(past), begin < end


# ---------- forced alignment of a known script onto ASR word timings ----------
def _clean(t):
    return re.sub(r"[^\u0900-\u097Fa-z0-9]", "", t.lower())


def _sim(a, b):
    import difflib
    if not a or not b:
        return 0.3  # garbled ASR token: neutral
    return difflib.SequenceMatcher(None, a, b).ratio()


def align_script(script_words, asr):
    """DP over (script i, asr j) with 1:1, 2:1 and 1:2 steps. Returns script words with times.
    ASR text may be garbled (whisper splits Devanagari bytes); only its timings are trusted.

    Only cells within `pad` diagonals of the straight path are tried, and the result is still exactly
    the full table's: every step to a neighbouring diagonal costs at least 0.15, so a path that leaves
    the band and comes back costs at least `outside`. If the band's best is below that, no outside path
    can beat or even tie it; if not, the second pass is wide enough that it must be."""
    n, m = len(script_words), len(asr)
    INF = 1e9
    # (script words, asr words, extra cost); a step without words on both sides skips a word
    steps = [(1, 1, 0), (2, 1, 0.15), (1, 2, 0.15), (1, 0, 1.2), (0, 1, 1.2)]
    ws, wa = [_clean(w) for w in script_words], [_clean(w["text"]) for w in asr]
    ws, wa = ((None, w, [x + y for x, y in zip(w, w[1:])]) for w in (ws, wa))  # [1] words, [2] joined pairs
    sim = lru_cache(maxsize=1 << 17)(_sim)
    pad, total = 32, INF
    while True:
        lo, hi = min(0, m - n) - pad, max(0, m - n) + pad
        cost = [[INF] * (m + 1) for _ in range(3)]; cost[0][0] = 0  # this row and the two it can reach
        back = [bytearray(m + 1) for _ in range(n + 1)]
        for i in range(n + 1):
            for j in range(max(0, i + lo), min(m, i + hi) + 1):
                c = cost[0][j]
                if c + 0.15 * abs((m - j) - (n - i)) > total + 1e-6:
                    continue  # already dearer than the first pass's whole path: not on the best one
                for s, (di, dj, k) in enumerate(steps):
                    ni, nj = i + di, j + dj
                    if ni > n or nj > m or c + k >= cost[di][nj]:
                        continue
                    if di and dj:
                        a, b = ws[di][i], wa[dj][j]
                        # the lengths alone cap the similarity: often enough to rule the step out
                        if a and b and c + (1 - 2 * min(len(a), len(b)) / (len(a) + len(b)) + k) >= cost[di][nj]:
                            continue
                        k = 1 - sim(a, b) + k
                    if c + k < cost[di][nj]:
                        cost[di][nj] = c + k; back[ni][nj] = s
            done = cost[0][m]
            cost = cost[1:] + [[INF] * (m + 1)]
        total = done
        outside = 0.15 * (2 * (pad + 1) + abs(m - n)) - 1e-6
        if total < outside or pad >= max(n, m):
            break
        pad = int(total / 0.3) + 1
    out, ij = [], (n, m)
    while ij != (0, 0):
        di, dj, _ = steps[back[ij[0]][ij[1]]]
        i, j = ij[0] - di, ij[1] - dj
        if di and dj:
            s0, s1 = asr[j]["start"], asr[j + dj - 1]["end"]
            ws = script_words[i:i + di]
            L = sum(max(1, len(_clean(w))) for w in ws)
            t = s0
            for w in ws:
                d = (s1 - s0) * max(1, len(_clean(w))) / L
                out.append({"text": w, "start": t, "end": t + d}); t += d
        elif di:  # script word with no ASR match: give it a sliver after the previous word
            prev_end = asr[j - 1]["end"] if j > 0 else 0
            out.append({"text": script_words[i], "start": prev_end, "end": prev_end + 0.08})
        ij = (i, j)
    return sorted(out, key=lambda w: w["start"])


# ---------- emotion remap ----------
EMO = {
    "happy": {"rest": "smile_closed", "eh": "smile_talk", "aa": "smile_talk", "ee": "grin",
              "teeth": "grin", "aa_max": "laugh"},
    "angry": {"rest": "frown", "teeth": "gritted", "ee": "gritted", "eh": "gritted"},
    "sad": {"rest": "sad", "aa": "sad", "eh": "sad"},
    "surprised": {"rest": "surprised", "o": "surprised", "oo": "surprised"},
    "smug": {"rest": "smirk", "smile_closed": "smirk"},
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("audio"); ap.add_argument("--words", required=True); ap.add_argument("-o", "--out", required=True)
    ap.add_argument("--emotions"); ap.add_argument("--fps", type=int, default=24)
    ap.add_argument("--js", help="also write <out>.js that sets window.LINES[NAME] (scenes can't fetch JSON)")
    ap.add_argument("--script", help="the exact narration text (or @file): its words are aligned onto the ASR timings")
    ap.add_argument("--lead", type=int, default=1, help="frames the mouth leads the sound")
    a = ap.parse_args()

    x, sr = load_audio(a.audio)
    env, hop = envelope(x, sr)
    dur = len(x) / sr
    d = json.load(open(a.words))
    words = d if isinstance(d, list) else d.get("words", d.get("segments", []))
    words = [{"text": (w.get("text") or w.get("word") or "").strip(), "start": float(w["start"]), "end": float(w["end"])}
             for w in words if "start" in w]
    if a.script:
        txt = open(a.script[1:], encoding="utf-8").read() if a.script.startswith("@") else a.script
        sw = [t for t in re.split(r"[\s\u0964\u0965,.!?;:\"'()\-—]+", txt) if t]
        words = align_script(sw, words)

    segs = []  # (start, end, phone)
    for w in words:
        segs += align_word(phones(w["text"]), w["start"], w["end"], env, hop)

    speech_env = np.concatenate([env[int(w["start"] / hop):int(w["end"] / hop) + 1] for w in words]) if words else env
    p30, p85, p95 = (np.percentile(speech_env, q) for q in (30, 85, 95)) if len(speech_env) else (0, 1, 1)

    fps, n = a.fps, int(np.ceil(dur * a.fps))
    lead = a.lead / fps
    seg_t = np.array([(s0 + s1) / 2 for s0, s1, _ in segs]) if segs else np.array([])
    times = [f / fps + lead for f in range(n)]
    now, past, seen = locate(segs, times)
    frames = []
    for f, t in enumerate(times):
        shape = "rest"
        if now[f] >= 0:
            shape = segs[now[f]][2]["v"]
        elif past[f] >= 0:  # short gap between words: hold the last mouth instead of snapping shut
            _, s1, p = segs[past[f]]
            if t - s1 < 0.14:
                shape = p["v"] if p["v"] not in OPEN else "teeth"
        if shape in ("aa", "eh", "o"):
            lv = env[min(len(env) - 1, int(t / hop))]
            if shape == "aa" and lv >= p95:
                shape = "aa_max"
            elif shape == "aa" and lv < p30:
                shape = "eh"
            elif shape == "o" and lv < p30:
                shape = "oo"
        frames.append(shape)

    # critical closures shorter than a frame still get one
    for (s0, s1, p), ok in zip(segs, seen):
        if p["v"] in CRITICAL and not ok:
            f = int(round(((s0 + s1) / 2 - lead) * fps))
            if 0 <= f < n:
                frames[f] = p["v"]

    # merge 1-frame flickers (keep critical closures)
    for f in range(1, n - 1):
        if frames[f] not in CRITICAL and frames[f] != frames[f - 1] and frames[f] != frames[f + 1]:
            frames[f] = frames[f - 1]

    # in-betweens: closed -> wide gets one transitional frame
    for f in range(1, n - 2):
        if frames[f - 1] in CLOSED and frames[f] in OPEN and frames[f + 1] in OPEN:
            frames[f] = "mbp_release" if frames[f - 1] == "mbp" else "teeth"

    # emotion layer
    if a.emotions:
        for seg in json.load(open(a.emotions)):
            m = EMO.get(seg.get("emotion"), {})
            for f in range(int(seg["start"] * fps), min(n, int(np.ceil(seg["end"] * fps)))):
                frames[f] = m.get(frames[f], frames[f])

    cues, last = [], None
    for f, s in enumerate(frames):
        if s != last:
            cues.append([round(f / fps, 4), s]); last = s

    emph = []
    for s0, s1, p in segs:
        if p["vowel"]:
            t = (s0 + s1) / 2
            lv = env[min(len(env) - 1, int(t / hop))]
            if (p.get("stress") and lv >= p85 * 0.9) or lv >= p95:
                if not emph or t - emph[-1] > 0.35:
                    emph.append(round(t, 3))

    speaking, cur = [], None
    for w in words:
        if cur and w["start"] - cur[1] < 0.35:
            cur[1] = w["end"]
        else:
            if cur: speaking.append(cur)
            cur = [w["start"], w["end"]]
    if cur: speaking.append(cur)

    out = {"fps": fps, "duration": round(dur, 3), "shapes": SHAPES, "frames": frames, "cues": cues,
           "emphasis": emph, "speaking": [[round(s, 3), round(e, 3)] for s, e in speaking]}
    json.dump(out, open(a.out, "w"))
    if a.js:
        js = re.sub(r"\.json$", "", a.out) + ".js"
        open(js, "w").write("window.LINES = window.LINES || {};\nwindow.LINES[%s] = %s;\n" % (json.dumps(a.js), json.dumps(out)))
    used = sorted(set(frames), key=SHAPES.index)
    print(json.dumps({"out": a.out, "frames": n, "changes": len(cues), "shapes_used": used, "emphasis": len(emph)}))


if __name__ == "__main__":
    main()
