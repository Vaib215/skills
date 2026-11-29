#!/usr/bin/env python3
"""Turn a ChatGPT "puppet parts sheet" (separate body parts on a flat white or transparent
background) into traced SVG parts that a code rig can assemble and animate.

Run with the animator venv (free deps: vtracer, pillow, numpy, scipy):
  ~/.animator-venv/bin/python parts_to_svg.py split  sheet.png  -o parts_dir
      -> parts_dir/part_NN.png (RGBA crops), parts_dir/parts.json, parts_dir/index.png (numbered contact sheet)
  ~/.animator-venv/bin/python parts_to_svg.py trace  parts_dir  --names names.json  --char hero  -o assets/characters/hero-parts.js
      names.json maps part numbers to rig names: {"3": "head", "7": "torso", "9": "armL", "12": "mouth-gasp", ...}
      Unnamed parts are skipped. The JS registers Animator.parts["hero/head"] = {svg, w, h}.
  ~/.animator-venv/bin/python parts_to_svg.py grid part_02.png --box 60,300,400,254 -o grid.png
      Part with a labelled pixel grid: read anchors (mouth arch, joints) off it, never guess them.
  ~/.animator-venv/bin/python parts_to_svg.py cut  image.png  --box x,y,w,h  -o part.png
      Crop one part out of any image (used when a sheet's parts touch and split can't separate them).

Why flood-fill from the border: interior whites (eye whites, teeth, shirt highlights) must stay
opaque; only white connected to the sheet's edge is background.
"""
import argparse, io, json, os, re, sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from scipy import ndimage


def background_mask(rgba, tol=26):
    """True where pixel is sheet background: transparent, or near-white AND connected to the border."""
    a = rgba[..., 3]
    rgb = rgba[..., :3].astype(int)
    whiteish = (rgb.min(axis=2) > 255 - tol) & (rgb.max(axis=2) - rgb.min(axis=2) < 18)
    cand = whiteish | (a < 20)
    lab, _ = ndimage.label(cand)
    edge = set(np.unique(np.concatenate([lab[0], lab[-1], lab[:, 0], lab[:, -1]]))) - {0}
    return np.isin(lab, list(edge))


def split(sheet, out, min_area=900, join_px=14, pad=6):
    img = Image.open(sheet).convert("RGBA")
    rgba = np.array(img)
    fg = ~background_mask(rgba)
    fg = ndimage.binary_opening(fg, iterations=1)
    # join stray strokes (hatching, hair tufts) to the part they belong to
    joined = ndimage.binary_dilation(fg, iterations=join_px)
    lab, n = ndimage.label(joined)
    os.makedirs(out, exist_ok=True)
    parts = []
    for i, sl in enumerate(ndimage.find_objects(lab), start=1):
        m = (lab[sl] == i) & fg[sl]
        if m.sum() < min_area:
            continue
        y0, x0 = sl[0].start, sl[1].start
        ys, xs = np.nonzero(m)
        y1, y2, x1, x2 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
        crop = rgba[y0 + y1:y0 + y2, x0 + x1:x0 + x2].copy()
        mm = ndimage.binary_closing(m[y1:y2, x1:x2], iterations=2)
        crop[..., 3] = np.where(mm, 255, 0)
        crop = np.pad(crop, ((pad, pad), (pad, pad), (0, 0)))
        k = len(parts) + 1
        Image.fromarray(crop).save(os.path.join(out, f"part_{k:02d}.png"))
        parts.append({"n": k, "x": int(x0 + x1 - pad), "y": int(y0 + y1 - pad),
                      "w": int(crop.shape[1]), "h": int(crop.shape[0]), "area": int(mm.sum())})
    json.dump({"sheet": os.path.abspath(sheet), "parts": parts}, open(os.path.join(out, "parts.json"), "w"), indent=1)
    # numbered contact sheet so the agent can name parts by looking once
    idx = img.copy().convert("RGB")
    d = ImageDraw.Draw(idx)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", 34)
    except Exception:
        font = ImageFont.load_default()
    for p in parts:
        d.rectangle([p["x"], p["y"], p["x"] + p["w"], p["y"] + p["h"]], outline=(255, 0, 90), width=3)
        d.rectangle([p["x"], p["y"], p["x"] + 52, p["y"] + 40], fill=(255, 0, 90))
        d.text((p["x"] + 6, p["y"] + 2), str(p["n"]), fill="white", font=font)
    idx.save(os.path.join(out, "index.png"))
    print(json.dumps({"parts": len(parts), "index": os.path.join(out, "index.png")}))


def clean_for_trace(im, colors=28, scale=1.0):
    """AI images carry grain and texture noise that makes vtracer explode into tens of thousands
    of specks (minutes per part). Median-filter, then quantise to a flat cel palette, keep alpha."""
    from PIL import ImageFilter
    im = im.convert("RGBA")
    if scale != 1.0:
        im = im.resize((round(im.width * scale), round(im.height * scale)), Image.LANCZOS)
    alpha = im.getchannel("A").point(lambda v: 255 if v > 127 else 0)
    rgb = Image.new("RGB", im.size, (255, 255, 255)); rgb.paste(im, mask=alpha)
    rgb = rgb.filter(ImageFilter.MedianFilter(3))
    q = rgb.quantize(colors=colors, method=Image.Quantize.FASTOCTREE, kmeans=2, dither=Image.Dither.NONE).convert("RGBA")
    q.putalpha(alpha)
    return q


def _vt(im, **kw):
    import vtracer
    buf = io.BytesIO(); im.save(buf, format="PNG")
    svg = vtracer.convert_raw_image_to_svg(buf.getvalue(), img_format="png", **kw)
    return re.search(r"<svg[^>]*>(.*)</svg>", svg, re.S).group(1).strip()


def ink_mask(im, dark=88, scale=2.0):
    """Black line art as its own layer: dark, low-saturation pixels -> black on white, traced at 2x."""
    im = im.convert("RGBA")
    big = im.resize((round(im.width * scale), round(im.height * scale)), Image.LANCZOS)
    a = np.array(big).astype(int)
    lum = 0.299 * a[..., 0] + 0.587 * a[..., 1] + 0.114 * a[..., 2]
    sat = a[..., :3].max(axis=2) - a[..., :3].min(axis=2)
    ink = (lum < dark) & (sat < 90) & (a[..., 3] > 127)
    ink = ndimage.binary_opening(ink, iterations=1)
    out = np.where(ink, 0, 255).astype(np.uint8)
    return Image.fromarray(out, "L").convert("RGB")


def trace_png(path, detail="high", colors=None, dark=88):
    """Two layers, like a cel: flat colour (quantised, traced at 1x) + crisp black ink (binary, 2x).
    Returns svg body '<g data-layer="color">…</g><g data-layer="ink">…</g>' and the 1x size."""
    src = Image.open(path).convert("RGBA")
    col = clean_for_trace(src, colors or (48 if detail == "high" else 24))
    color = _vt(col, colormode="color", hierarchical="stacked", mode="spline",
                filter_speckle=4 if detail == "high" else 8, color_precision=8, layer_difference=4,
                corner_threshold=60, length_threshold=4.0, max_iterations=10, splice_threshold=45, path_precision=1)
    ink = _vt(ink_mask(src, dark=dark), colormode="binary", mode="spline", filter_speckle=3 if detail == "high" else 6,
              corner_threshold=60, length_threshold=3.0, max_iterations=10, splice_threshold=45, path_precision=1)
    ink = re.sub(r'fill="#[0-9A-Fa-f]{6}"', "", ink)
    body = (f'<g data-layer="color">{color}</g>'
            f'<g data-layer="ink" fill="#0B0D10" transform="scale(0.5)">{ink}</g>')
    return body, src.width, src.height


def trace(parts_dir, names, char, out, detail):
    meta = json.load(open(os.path.join(parts_dir, "parts.json")))
    names = json.load(open(names))
    lines = [f"/* Traced parts for '{char}' — generated by parts_to_svg.py from {os.path.basename(meta['sheet'])}.",
             " * Regenerate rather than hand-edit; hand-drawn rig details belong in the character file. */",
             "(function(){", "const P = (window.Animator = window.Animator || {}).parts = window.Animator.parts || {};"]
    total = 0
    for p in meta["parts"]:
        name = names.get(str(p["n"]))
        if not name:
            continue
        body, w, h = trace_png(os.path.join(parts_dir, f"part_{p['n']:02d}.png"), detail)
        total += body.count("<path")
        lines.append(f"P[{json.dumps(char + '/' + name)}] = {{w:{w}, h:{h}, svg:{json.dumps(body)}}};")
    lines.append("})();")
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    open(out, "w").write("\n".join(lines) + "\n")
    print(json.dumps({"out": os.path.abspath(out), "paths": total, "bytes": os.path.getsize(out)}))


def plate(image, name, out, detail="normal", width=None):
    """Trace a whole background plate (no characters) into one registered part, e.g. 'bg/s01'.
    Scaled to `width` px first (the frame width) so placement is 1:1 with the composition."""
    src = Image.open(image).convert("RGBA")
    if width:
        src = src.resize((width, round(src.height * width / src.width)), Image.LANCZOS)
    tmp = out + ".tmp.png"; src.save(tmp)
    # plates have large dark shadow areas that are colour, not line art: only near-black is ink
    body, w, h = trace_png(tmp, detail, dark=46)
    os.remove(tmp)
    js = ("(function(){const P=(window.Animator=window.Animator||{}).parts=window.Animator.parts||{};"
          f"P[{json.dumps(name)}]={{w:{w},h:{h},svg:{json.dumps(body)}}};}})();\n")
    open(out, "w").write(js)
    print(json.dumps({"out": os.path.abspath(out), "paths": body.count("<path"), "bytes": len(js)}))


def grid(image, out, box=None, step=20, zoom=2):
    """Render a part with a labelled pixel grid so anchors (mouth arch, eye whites, joints) are read
    off the drawing instead of guessed. box = x,y,w,h crop in part pixels."""
    im = Image.open(image).convert("RGBA")
    bg = Image.new("RGBA", im.size, "white"); bg.alpha_composite(im); im = bg
    x0, y0 = 0, 0
    if box:
        x0, y0, w, h = [int(v) for v in box.split(",")]
        im = im.crop((x0, y0, x0 + w, y0 + h))
    im = im.resize((im.width * zoom, im.height * zoom), Image.LANCZOS)
    d = ImageDraw.Draw(im)
    try:
        f = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial.ttf", 15)
    except Exception:
        f = ImageFont.load_default()
    for x in range((x0 // step) * step, x0 + im.width // zoom + 1, step):
        X = (x - x0) * zoom
        d.line([(X, 0), (X, im.height)], fill=(255, 0, 0) if x % 100 == 0 else (0, 160, 255), width=1)
        if x % (step * 2) == 0: d.text((X + 2, 2), str(x), fill="blue", font=f)
    for y in range((y0 // step) * step, y0 + im.height // zoom + 1, step):
        Y = (y - y0) * zoom
        d.line([(0, Y), (im.width, Y)], fill=(255, 0, 0) if y % 100 == 0 else (0, 160, 255), width=1)
        d.text((2, Y + 2), str(y), fill="blue", font=f)
    im.save(out); print(out)


def cut(image, box, out):
    x, y, w, h = [int(v) for v in box.split(",")]
    rgba = np.array(Image.open(image).convert("RGBA"))[y:y + h, x:x + w].copy()
    bg = background_mask(rgba)
    rgba[..., 3] = np.where(bg, 0, rgba[..., 3])
    Image.fromarray(rgba).save(out)
    print(out)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("split"); s.add_argument("sheet"); s.add_argument("-o", "--out", required=True)
    s.add_argument("--min-area", type=int, default=900); s.add_argument("--join", type=int, default=14)
    t = sub.add_parser("trace"); t.add_argument("parts_dir"); t.add_argument("--names", required=True)
    t.add_argument("--char", required=True); t.add_argument("-o", "--out", required=True)
    t.add_argument("--detail", choices=["high", "normal"], default="high")
    pl = sub.add_parser("plate"); pl.add_argument("image"); pl.add_argument("--name", required=True)
    pl.add_argument("-o", "--out", required=True); pl.add_argument("--width", type=int, default=1080)
    pl.add_argument("--detail", choices=["high", "normal"], default="normal")
    gr = sub.add_parser("grid"); gr.add_argument("image"); gr.add_argument("-o", "--out", required=True)
    gr.add_argument("--box"); gr.add_argument("--step", type=int, default=20)
    c = sub.add_parser("cut"); c.add_argument("image"); c.add_argument("--box", required=True); c.add_argument("-o", "--out", required=True)
    a = ap.parse_args()
    if a.cmd == "split":
        split(a.sheet, a.out, a.min_area, a.join)
    elif a.cmd == "grid":
        grid(a.image, a.out, a.box, a.step)
    elif a.cmd == "plate":
        plate(a.image, a.name, a.out, a.detail, a.width)
    elif a.cmd == "trace":
        trace(a.parts_dir, a.names, a.char, a.out, a.detail)
    else:
        cut(a.image, a.box, a.out)
