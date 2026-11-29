/* animator-kit.js — helpers for code-drawn, rigged cartoon characters in HyperFrames.
 * Everything is a function of timeline time: no timers, no unseeded randomness.
 * Load after GSAP:  <script src="assets/kit/animator-kit.js"></script>
 *
 *   const A = window.Animator;
 *   A.mount("#hero-host", "hero");            // inline a character registered in assets/characters/*.js
 *   A.hatchAll(document);                       // fill every [data-hatch] shape with seeded ink hatching
 *   A.boil(tl, "#boil-turb", 0, 7);             // re-seed the line-wobble filter 12x a second
 *   A.blink(tl, "#hero", [1.1, 4.6]);           // eyelids close for 3 frames at each time
 *   A.states(tl, "#hero", "mouth", [[0,"worried"],[3.4,"closed"],[5.5,"gasp"]]);
 *   A.breathe(tl, "#hero-body", 0, 7, {amount: 0.012, period: 3.2});
 *   A.take(tl, "#hero-head", 2.0, {dy: 8, squash: 0.96, rotate: -4});
 */
(function () {
  const NS = "http://www.w3.org/2000/svg";
  const FPS = 24;
  const A = (window.Animator = window.Animator || {});
  A.characters = A.characters || {};
  A.FPS = FPS;

  // ---------- randomness ----------
  A.rng = function (seed) {
    let a = seed >>> 0;
    return function () {
      a |= 0; a = (a + 0x6d2b79f5) | 0;
      let t = Math.imul(a ^ (a >>> 15), 1 | a);
      t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
      return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
  };
  const snap = (t) => Math.round(t * FPS) / FPS; // land every key on a frame

  // ---------- mounting ----------
  /** Replace the host's content with a registered character's SVG markup.
   *  A character file does: Animator.characters.<name> = { svg: `<g id="{{id}}">…</g>`, viewBox: "0 0 1080 1920" } */
  A.mount = function (hostSel, name, opts = {}) {
    const host = document.querySelector(hostSel);
    const c = A.characters[name];
    if (!host || !c) throw new Error("Animator.mount: missing host or character " + name);
    const svg = c.svg.replace(/\{\{id\}\}/g, opts.id || name);
    if (host.tagName.toLowerCase() === "svg" || host instanceof SVGElement) host.innerHTML = svg;
    else host.innerHTML = `<svg xmlns="${NS}" viewBox="${c.viewBox}" width="100%" height="100%" overflow="visible">${svg}</svg>`;
    return host;
  };

  // ---------- traced parts (from scripts/parts_to_svg.py) ----------
  /** Markup for one traced part placed so its pivot (px,py, in the part's own pixels) lands on (x,y).
   *  The outer <g> carries the id and data-pivot and is what GSAP animates; the inner <g> holds the
   *  static placement, so tweens never fight the layout transform.
   *  opts: {id, x, y, s=1, r=0, px, py, flip=false, attrs=""} */
  A.part = function (name, o) {
    const p = (A.parts || {})[name];
    if (!p) throw new Error("Animator.part: no traced part " + name + " (load its *-parts.js first)");
    const s = o.s ?? 1, r = o.r ?? 0, fx = o.flip ? -1 : 1;
    const px = o.px ?? p.w / 2, py = o.py ?? p.h / 2;
    // o.clip: polygon "x,y x,y …" in the part's own pixels — shows only that region (split limbs)
    const cid = (o.id || name.replace(/\W/g, "-")) + "-clip";
    // o.clipPath: path data with clip-rule evenodd (a region with a hole, e.g. "all but the collar opening")
    const art = o.clip
      ? `<clipPath id="${cid}"><polygon points="${o.clip}"/></clipPath><g clip-path="url(#${cid})">${p.svg}</g>`
      : o.clipPath
      ? `<clipPath id="${cid}"><path d="${o.clipPath}" clip-rule="evenodd"/></clipPath><g clip-path="url(#${cid})">${p.svg}</g>`
      : p.svg;
    return `<g ${o.id ? `id="${o.id}"` : ""} data-pivot="${o.x} ${o.y}" ${o.attrs || ""}>` +
      `<g transform="translate(${o.x} ${o.y}) rotate(${r}) scale(${s * fx} ${s}) translate(${-px} ${-py})">${art}` +
      (o.inner || "") + `</g></g>`;
  };
  /** A limb that passes BEHIND the body at the shoulder and IN FRONT from the elbow down (the far arm
   *  of a three-quarter pose). Returns {back, front}: put `back` before the torso and `front` after it.
   *  Both share one pivot; animate them together with the selector A.limbSel(id). */
  A.splitLimb = function (name, o, frontClip) {
    return {
      back: A.part(name, { ...o }),
      front: A.part(name, { ...o, id: o.id + "-front", clip: frontClip }),
    };
  };
  A.limbSel = (id) => "#" + id + ", #" + id + "-front";
  /** Repeated props (crowds, stacks, walls): define the drawing ONCE and reference it, instead of
   *  inlining thousands of paths per copy — heavy scenes otherwise build too slowly and frames get
   *  captured before their timeline exists. Put A.symbols([...]) inside <defs>, place with A.use(). */
  const symId = (name) => "sym-" + name.replace(/\W/g, "-");
  A.symbols = function (names) {
    return names.map((n) => `<g id="${symId(n)}">${A.parts[n].svg}</g>`).join("");
  };
  A.use = function (name, o) {
    const p = A.parts[name], s = o.s ?? 1, r = o.r ?? 0;
    const px = o.px ?? p.w / 2, py = o.py ?? p.h / 2;
    return `<g ${o.id ? `id="${o.id}"` : ""} data-pivot="${o.x} ${o.y}" ${o.attrs || ""}>` +
      `<use href="#${symId(name)}" transform="translate(${o.x} ${o.y}) rotate(${r}) scale(${s}) translate(${-px} ${-py})"/></g>`;
  };
  // ---------- jointed arms (shoulder / elbow / wrist) ----------
  /** A real arm: upper arm, forearm and swappable hands on three pivots. One rigid arm drawing can
   *  only teleport or tilt; gestures need the elbow and wrist.
   *  o: {id, x, y (shoulder, frame coords), s,
   *      upper: {part, px, py, len}   shoulder-cap pivot and length to the elbow, in part pixels (drawn hanging DOWN)
   *      fore:  {part, px, py, len}   elbow pivot (at the BOTTOM of the drawing) and length to the cuff (drawn pointing UP)
   *      hands: {name: {part, px, py}}  wrist pivot at the bottom of each hand drawing (fingers UP), first = shown
   *      handS}                        hand scale relative to s
   *  Angles (degrees, clockwise): shoulder 0 = upper arm hanging; elbow is the forearm's rotation
   *  relative to the upper arm, 0 = folded straight back up, 180 = arm straight; wrist 0 = in line. */
  A.jointArm = function (o) {
    const s = o.s ?? 1, ex = o.x, ey = o.y + o.upper.len * s, wx = ex, wy = ey - o.fore.len * s;
    const hands = Object.entries(o.hands).map(([n, h], i) =>
      `<g data-hand="${n}" ${i === 0 ? "" : 'opacity="0"'}>` + A.part(h.part, { x: wx, y: wy, s: s * (o.handS ?? 1), px: h.px, py: h.py }) + `</g>`).join("");
    return `<g id="${o.id}" data-pivot="${o.x} ${o.y}">` +
      A.part(o.upper.part, { x: o.x, y: o.y, s, px: o.upper.px, py: o.upper.py }) +
      `<g id="${o.id}-fore" data-pivot="${ex} ${ey}">` +
        `<g id="${o.id}-hand" data-pivot="${wx} ${wy}">${hands}</g>` +
        A.part(o.fore.part, { x: ex, y: ey, s, px: o.fore.px, py: o.fore.py }) +
      `</g></g>`;
  };
  /** Put an arm in a pose instantly (scene start). pose: {s, e, w, hand} */
  A.armSet = function (tl, id, pose, t = 0) {
    tl.set("#" + id, { rotation: pose.s }, t); tl.set("#" + id + "-fore", { rotation: pose.e }, t);
    tl.set("#" + id + "-hand", { rotation: pose.w || 0 }, t);
    if (pose.hand) A.states(tl, "#" + id, "hand", [[t, pose.hand]]);
  };
  /** Move to a pose the way an arm does: the upper arm starts, the forearm follows 2 frames later and
   *  overshoots a little, the wrist settles last, and the hand shape swaps mid-move where the eye
   *  can't catch it. Time it so t + dur lands on the stressed syllable. */
  A.armTo = function (tl, id, t, pose, dur = 0.34, o = {}) {
    const ease = o.ease || "power3.out";
    tl.to("#" + id, { rotation: pose.s, duration: dur, ease }, t);
    tl.to("#" + id + "-fore", { rotation: pose.e, duration: dur, ease: o.settle === false ? ease : "back.out(1.6)" }, t + 2 / FPS);
    tl.to("#" + id + "-hand", { rotation: pose.w || 0, duration: dur, ease: "back.out(2.2)" }, t + 3 / FPS);
    if (pose.hand) A.states(tl, "#" + id, "hand", [[t + dur * 0.45, pose.hand]]);
  };
  /** Speech beats while a gesture is held: small forearm dips on each stressed time, never frozen. */
  A.armBeats = function (tl, id, times, pose, amp = 7) {
    times.forEach((t, i) => {
      const a = amp * (i % 2 ? 0.7 : 1);
      tl.to("#" + id + "-fore", { rotation: pose.e + a, duration: 0.09, ease: "power2.out" }, t - 0.05)
        .to("#" + id + "-fore", { rotation: pose.e, duration: 0.24, ease: "sine.inOut" }, t + 0.04);
      tl.to("#" + id + "-hand", { rotation: (pose.w || 0) - a * 0.8, duration: 0.1, ease: "power2.out" }, t - 0.03)
        .to("#" + id + "-hand", { rotation: pose.w || 0, duration: 0.26, ease: "sine.inOut" }, t + 0.07);
    });
  };
  /** A hello wave: the forearm swings from the elbow, the hand lags the other way; upper arm stays. */
  A.wave = function (tl, id, t, pose, { swings = 4, amp = 16, period = 0.26 } = {}) {
    for (let i = 0; i < swings; i++) {
      const dir = i % 2 ? -1 : 1, k = i === swings - 1 ? 0 : 1, at = t + i * period / 2 * 1; 
      tl.to("#" + id + "-fore", { rotation: pose.e + dir * amp * k, duration: period / 2, ease: "sine.inOut" }, at);
      tl.to("#" + id + "-hand", { rotation: (pose.w || 0) - dir * amp * 0.6 * k, duration: period / 2, ease: "sine.inOut" }, at + 1 / FPS);
    }
  };
  /** Body answers a gesture: the shoulder side lifts and the torso leans a touch, then settles. */
  A.gestureLean = function (tl, sel, t, dir = 1, amt = 1.2) {
    tl.to(sel, { rotation: amt * dir, duration: 0.22, ease: "power2.out" }, t)
      .to(sel, { rotation: 0, duration: 0.6, ease: "sine.inOut" }, t + 0.5);
  };

  /** Give every [data-pivot] group its pivot as GSAP svgOrigin, so rotation/scale happen at the joint. */
  A.rigOrigins = function (root = document) {
    root.querySelectorAll("[data-pivot]").forEach((g) => gsap.set(g, { svgOrigin: g.getAttribute("data-pivot") }));
  };
  /** Line boil on the traced ink only (colour fills stay put, like a redrawn cel line). */
  A.inkBoil = function (root = document, filterId = "boil-ink") {
    root.querySelectorAll('[data-layer="ink"]').forEach((g) => g.setAttribute("filter", `url(#${filterId})`));
  };

  // ---------- ink look ----------
  /** Defs for the hand-inked look. Put once per scene inside an <svg> (or call A.injectDefs(svg)). */
  A.defsMarkup = function ({ boil = 2.2, grain = true } = {}) {
    return `
    <filter id="boil" x="-5%" y="-5%" width="110%" height="110%">
      <feTurbulence id="boil-turb" type="fractalNoise" baseFrequency="0.022" numOctaves="2" seed="1"/>
      <feDisplacementMap in="SourceGraphic" scale="${boil}" xChannelSelector="R" yChannelSelector="G"/>
    </filter>
    <filter id="boil-ink" x="-5%" y="-5%" width="110%" height="110%">
      <feTurbulence id="boil-ink-turb" type="fractalNoise" baseFrequency="0.012" numOctaves="2" seed="1"/>
      <feDisplacementMap in="SourceGraphic" scale="${boil * 2}" xChannelSelector="R" yChannelSelector="G"/>
    </filter>
    <filter id="soft-bg"><feGaussianBlur stdDeviation="2.2"/></filter>
    <filter id="glow" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="18"/></filter>
    ${grain ? `<filter id="grain" x="0" y="0" width="100%" height="100%">
      <feTurbulence id="grain-turb" type="fractalNoise" baseFrequency="0.9" numOctaves="1" seed="3" result="n"/>
      <feColorMatrix in="n" type="matrix" values="0 0 0 0 0.5  0 0 0 0 0.5  0 0 0 0 0.5  0 0 0 0.9 0"/>
    </filter>` : ""}`;
  };
  A.injectDefs = function (svg, opts) {
    let defs = svg.querySelector("defs");
    if (!defs) { defs = document.createElementNS(NS, "defs"); svg.prepend(defs); }
    defs.insertAdjacentHTML("beforeend", A.defsMarkup(opts));
  };

  /** Re-seed one or more feTurbulence elements on 12 fps "twos" so lines boil while a character holds. */
  A.boil = function (tl, sel, start, end, fps = 12, seed0 = 1) {
    const els = gsap.utils.toArray(sel);
    if (!els.length) return;
    let i = 0;
    for (let t = start; t < end; t += 1 / fps) {
      tl.set(els, { attr: { seed: seed0 + (i++ % 97) } }, snap(t));
    }
  };

  /** Seeded ink hatching clipped to a shape. Any SVG shape with data-hatch gets a sibling group of strokes.
   *  data-hatch="angle,spacing,length,width,opacity,color"  e.g. "-35,14,40,2.2,0.55,#0B0D10" */
  A.hatchAll = function (root = document, seed = 7) {
    const r = A.rng(seed);
    let k = 0;
    root.querySelectorAll("[data-hatch]").forEach((shape) => {
      const [ang = -35, sp = 14, len = 36, w = 2, op = 0.5, col = "#0B0D10"] =
        shape.getAttribute("data-hatch").split(",").map((v, i) => (i === 5 ? v : parseFloat(v)));
      const bb = shape.getBBox();
      if (!bb.width || !bb.height) return;
      const id = "hclip" + k++;
      const svg = shape.ownerSVGElement;
      let defs = svg.querySelector("defs");
      if (!defs) { defs = document.createElementNS(NS, "defs"); svg.prepend(defs); }
      const cp = document.createElementNS(NS, "clipPath");
      cp.setAttribute("id", id);
      const clone = shape.cloneNode(false);
      clone.removeAttribute("data-hatch"); clone.removeAttribute("id");
      cp.appendChild(clone); defs.appendChild(cp);
      const g = document.createElementNS(NS, "g");
      g.setAttribute("clip-path", `url(#${id})`);
      g.setAttribute("stroke", col); g.setAttribute("stroke-width", w);
      g.setAttribute("stroke-linecap", "round"); g.setAttribute("opacity", op);
      g.setAttribute("fill", "none");
      const rad = (ang * Math.PI) / 180, dx = Math.cos(rad), dy = Math.sin(rad);
      const cx = bb.x + bb.width / 2, cy = bb.y + bb.height / 2;
      const span = Math.hypot(bb.width, bb.height);
      let d = "";
      for (let o = -span / 2; o < span / 2; o += sp * (0.75 + r() * 0.5)) {
        // offset perpendicular to stroke direction, scatter short dashes along it
        const px = cx - dy * o, py = cy + dx * o;
        for (let s = -span / 2; s < span / 2; s += len * (1.3 + r() * 1.4)) {
          if (r() < 0.35) continue;
          const l = len * (0.5 + r() * 0.7), j = (r() - 0.5) * 4;
          const x1 = px + dx * s + j, y1 = py + dy * s;
          d += `M${x1.toFixed(1)} ${y1.toFixed(1)}l${(dx * l).toFixed(1)} ${(dy * l + (r() - 0.5) * 3).toFixed(1)}`;
        }
      }
      const p = document.createElementNS(NS, "path");
      p.setAttribute("d", d); g.appendChild(p);
      shape.after(g);
    });
  };

  // ---------- acting ----------
  /** Keyed discrete states: children marked data-<group>="<name>" are shown one at a time.
   *  keys: [[t, "name"], …]  (hard switch, like a replacement mouth/eye drawing) */
  A.states = function (tl, rootSel, group, keys) {
    const root = document.querySelector(rootSel);
    group = group.toLowerCase(); // the HTML parser lowercases attribute names on SVG elements
    const all = root.querySelectorAll("[data-" + group + "]");
    keys.forEach(([t, name]) => {
      all.forEach((el) => tl.set(el, { opacity: el.getAttribute("data-" + group) === name ? 1 : 0 }, snap(t)));
    });
  };

  /** Lip flap from word timings: [{start, end}] → alternates open shapes on twos, closes between words. */
  A.lipFlap = function (tl, rootSel, words, shapes = ["closed", "open", "wide", "open"], rest = "closed", seed = 5) {
    const r = A.rng(seed);
    const keys = [[0, rest]];
    words.forEach((w) => {
      for (let t = w.start; t < w.end - 0.04; t += 2 / FPS) keys.push([t, shapes[1 + Math.floor(r() * (shapes.length - 1))]]);
      keys.push([w.end, rest]);
    });
    A.states(tl, rootSel, "mouth", keys);
  };

  /** Play a lipsync.json (from scripts/lipsync.py) on a character's [data-mouth] drawings.
   *  Characters with fewer than the 24 shapes still work: each shape falls back to its nearest
   *  available drawing (aa_max -> aa -> wide …). `offset` = where the line starts in this scene. */
  const MOUTH_FALLBACK = {
    aa_max: "aa", aa: "wide", wide: "eh", eh: "small", small: "teeth", teeth: "ee", ee: "grit", grit: "gritted",
    mbp_release: "teeth", mbp: "closed", closed: "rest", rest: "closed", o: "oo", oo: "o",
    fv: "teeth", l: "eh", th: "teeth", ch: "teeth", r: "o",
    smile_closed: "rest", smile_talk: "eh", grin: "ee", laugh: "aa_max", smirk: "smile_closed",
    frown: "rest", surprised: "o", gritted: "grit", sad: "frown",
  };
  A.mouthTrack = function (tl, rootSel, data, offset = 0) {
    const root = document.querySelector(rootSel);
    const els = {};
    root.querySelectorAll("[data-mouth]").forEach((e) => (els[e.getAttribute("data-mouth")] = e));
    const resolve = (s) => { const seen = new Set(); while (s && !els[s] && !seen.has(s)) { seen.add(s); s = MOUTH_FALLBACK[s]; } return els[s] ? s : Object.keys(els)[0]; };
    const first = resolve("rest");
    Object.keys(els).forEach((k) => tl.set(els[k], { opacity: k === first ? 1 : 0 }, snap(offset)));
    let prev = first;
    data.cues.forEach(([t, s]) => {
      const r = resolve(s);
      if (r === prev) return;
      tl.set(els[prev], { opacity: 0 }, snap(offset + t));
      tl.set(els[r], { opacity: 1 }, snap(offset + t));
      prev = r;
    });
    return Object.keys(els).filter((k) => data.cues.some(([, s]) => resolve(s) === k));
  };

  /** Speech body language from lipsync.json: a small nod on each stressed beat (on a dedicated
   *  wrapper so it never fights acting tweens on the head), and a brow lift on every other beat.
   *  opts: {nodSel, browRoot, nod=2.2 (deg), lift="raised", rest="neutral", seed} */
  A.speechLife = function (tl, data, offset = 0, o = {}) {
    const r = A.rng(o.seed || 31);
    (data.emphasis || []).forEach((t, i) => {
      const at = snap(offset + t - 2 / FPS), dir = r() < 0.5 ? 1 : -1, amt = (o.nod ?? 2.2) * (0.6 + r() * 0.6);
      if (o.nodSel) {
        tl.to(o.nodSel, { rotation: amt * dir, y: 5, duration: 0.12, ease: "power2.out" }, at)
          .to(o.nodSel, { rotation: 0, y: 0, duration: 0.32, ease: "sine.inOut" }, at + 0.12);
      }
      if (o.browRoot && i % 2 === 0) {
        A.states(tl, o.browRoot, "brow", [[at, o.lift || "raised"], [at + 0.45, o.rest || "neutral"]]);
      }
    });
  };

  // ---------- eyes v2 + expressions ----------
  /** Markup for code eyes on a traced head with empty eye whites (coords in head-part pixels).
   *  eyes: [{cx, cy, rx, ry}, …] screen-left first. Per eye: pupil (scalable), upper lid, lower lid
   *  (both skin rects clipped to the white, slantable), and an ink "^" arc for laughing-closed eyes. */
  A.eyesMarkup = function (eyes, { skin = "#F2A08F", ink = "#0B0D10", pupilR = 0.3, line = 5, draw = false, white = "#FFF8F0", iris = "#5A3320" } = {}) {
    return eyes.map((e, i) => {
      const L = e.cx - e.rx, R = e.cx + e.rx;
      if (!draw) {
        const pr = Math.round(Math.min(e.rx, e.ry) * pupilR);
        return `
      <clipPath id="{{id}}-eye${i}"><ellipse cx="${e.cx}" cy="${e.cy}" rx="${e.rx}" ry="${e.ry}"/></clipPath>
      <g class="eye" data-eye="${i}" data-pivot="${e.cx} ${e.cy}">
        <g clip-path="url(#{{id}}-eye${i})">
          <g class="pupil" data-pivot="${e.cx} ${e.cy}"><circle cx="${e.cx}" cy="${e.cy}" r="${pr}" fill="${ink}"/>
            <circle cx="${e.cx - pr * 0.35}" cy="${e.cy - pr * 0.4}" r="${Math.max(2, pr * 0.3)}" fill="#fff"/></g>
          <g class="lidwrap" data-pivot="${e.cx} ${e.cy}">
            <rect data-lid x="${L - 6}" y="${e.cy - e.ry - 6}" width="${2 * e.rx + 12}" height="${2 * e.ry + 12}" fill="${skin}" stroke="${ink}" stroke-width="${line}" vector-effect="non-scaling-stroke"/></g>
          <rect data-lowlid x="${L - 6}" y="${e.cy - e.ry - 6}" width="${2 * e.rx + 12}" height="${2 * e.ry + 12}" fill="${skin}" stroke="${ink}" stroke-width="${line * 0.7}" vector-effect="non-scaling-stroke"/>
        </g>
        <path data-eyearc d="M${e.cx - e.rx * 0.9},${e.cy + e.ry * 0.15} Q${e.cx},${e.cy - e.ry * 0.9} ${e.cx + e.rx * 0.9},${e.cy + e.ry * 0.15}" fill="none" stroke="${ink}" stroke-width="${line + 2}" stroke-linecap="round" opacity="0"/>
      </g>`;
      }
      // Drawn eye: an ALMOND (pointed corners), not an oval. The white never pokes past the lid
      // lines, the upper lid is one thicker ink line (that is the "lash"), the lower lid a thin one,
      // and the iris is big enough to be cut by both lids, as in a real relaxed eye.
      const top = `M${L},${e.cy} Q${e.cx},${e.cy - e.ry * 2.05} ${R},${e.cy}`;
      const bot = `M${L},${e.cy} Q${e.cx},${e.cy + e.ry * 1.75} ${R},${e.cy}`;
      const almond = `${top} Q${e.cx},${e.cy + e.ry * 1.75} ${L},${e.cy} Z`;
      const ir = e.ry * 1.02;
      return `
      <clipPath id="{{id}}-eye${i}"><path d="${almond}"/></clipPath>
      <g class="eye" data-eye="${i}" data-pivot="${e.cx} ${e.cy}">
        <path d="${almond}" fill="${white}"/>
        <g clip-path="url(#{{id}}-eye${i})">
          <g class="pupil" data-pivot="${e.cx} ${e.cy}">
            <circle cx="${e.cx}" cy="${e.cy}" r="${ir}" fill="${iris}" stroke="${ink}" stroke-width="${line * 0.55}"/>
            <circle cx="${e.cx}" cy="${e.cy}" r="${ir * 0.48}" fill="${ink}"/>
            <circle cx="${e.cx - ir * 0.38}" cy="${e.cy - ir * 0.42}" r="${Math.max(2, ir * 0.2)}" fill="#fff"/></g>
          <g class="lidwrap" data-pivot="${e.cx} ${e.cy}">
            <rect data-lid x="${L - 6}" y="${e.cy - e.ry - 8}" width="${2 * e.rx + 12}" height="${2 * e.ry + 14}" fill="${skin}" stroke="${ink}" stroke-width="${line * 1.5}" vector-effect="non-scaling-stroke"/></g>
          <rect data-lowlid x="${L - 6}" y="${e.cy - e.ry - 6}" width="${2 * e.rx + 12}" height="${2 * e.ry + 12}" fill="${skin}" stroke="${ink}" stroke-width="${line * 0.7}" vector-effect="non-scaling-stroke"/>
        </g>
        <path d="${bot}" fill="none" stroke="${ink}" stroke-width="${line * 0.6}" stroke-linecap="round"/>
        <path class="upperlid" d="${top}" fill="none" stroke="${ink}" stroke-width="${line * 1.5}" stroke-linecap="round"/>
        <path data-eyearc d="M${e.cx - e.rx * 0.9},${e.cy + e.ry * 0.15} Q${e.cx},${e.cy - e.ry * 0.9} ${e.cx + e.rx * 0.9},${e.cy + e.ry * 0.15}" fill="none" stroke="${ink}" stroke-width="${line + 2}" stroke-linecap="round" opacity="0"/>
      </g>`;
    }).join("");
  };

  const eyeKeys = new WeakMap(); // root -> [[t, upper]] so blinks return to the current lid height
  function initEyes(root) {
    root.querySelectorAll("[data-lid]").forEach((l) => gsap.set(l, { scaleY: 0, transformOrigin: "50% 0%" }));
    root.querySelectorAll("[data-lowlid]").forEach((l) => gsap.set(l, { scaleY: 0, transformOrigin: "50% 100%" }));
  }
  /** Set eye state at time t (eased over dur). s: {upper 0..1, lower 0..1, slant -1..1 (+ = angry, inner
   *  corners down; - = sad), pupil scale, wide scale, look [x,y] px, arc bool (laughing-closed)} */
  A.eyeState = function (tl, rootSel, t, s, dur = 0.12) {
    const root = document.querySelector(rootSel);
    if (!eyeKeys.has(root)) { initEyes(root); eyeKeys.set(root, [[0, 0]]); }
    const at = snap(t), up = s.arc ? 1 : (s.upper ?? 0.1);
    eyeKeys.get(root).push([at, up]);
    root.querySelectorAll(".eye").forEach((eye) => {
      const i = +eye.getAttribute("data-eye"), side = i === 0 ? 1 : -1; // inner corner is toward the nose
      tl.to(eye.querySelector("[data-lid]"), { scaleY: up, duration: dur, ease: "power2.out" }, at);
      const ul = eye.querySelector(".upperlid");
      if (ul) tl.to(ul, { opacity: s.arc ? 0 : up > 0.25 ? 0.35 : 1, duration: dur }, at);
      tl.to(eye.querySelector("[data-lowlid]"), { scaleY: s.lower ?? 0, duration: dur, ease: "power2.out" }, at);
      tl.to(eye.querySelector(".lidwrap"), { rotation: (s.slant ?? 0) * 14 * side, duration: dur, ease: "power2.out" }, at);
      tl.to(eye.querySelector(".pupil"), { scale: s.pupil ?? 1, x: (s.look || [0, 0])[0], y: (s.look || [0, 0])[1], duration: dur * 0.6, ease: "power2.out" }, at);
      tl.to(eye, { scale: s.wide ?? 1, duration: dur, ease: s.wide > 1.05 ? "back.out(3)" : "power2.out" }, at);
      tl.set(eye.querySelector("[data-eyearc]"), { opacity: s.arc ? 1 : 0 }, at + (s.arc ? dur * 0.8 : 0));
    });
  };
  /** Gaze only (pupils), keeping the current expression. */
  A.look = function (tl, rootSel, t, x, y, dur = 2 / FPS) {
    tl.to(rootSel + " .pupil", { x, y, duration: dur, ease: "power2.out" }, snap(t));
  };

  /** Expression presets: brows + eyes + (optional) mouth + FX + a body take. Characters provide the
   *  drawings (data-brow, data-mouth, data-fx); missing ones are skipped. Call in time order, and
   *  before A.blink so blinks know the lid height of the current expression.
   *  opts: {mouth:false to leave the mouth to lip sync, headSel, bodySel, dur, take:false} */
  A.EXPRESSIONS = {
    neutral:     { brow: "neutral",   eyes: { upper: 0.1 },                                   mouth: "rest" },
    happy:       { brow: "happy",     eyes: { upper: 0.12, lower: 0.25 },                     mouth: "smile_closed" },
    laugh:       { brow: "happy",     eyes: { arc: true },                                    mouth: "laugh", take: { rotation: -4, y: -10 } },
    excited:     { brow: "raised",    eyes: { upper: 0, wide: 1.06, pupil: 1.1 },             mouth: "smile_talk", take: { y: -14 } },
    shock:       { brow: "raised",    eyes: { upper: 0, wide: 1.14, pupil: 0.5 },             mouth: "aa_max", fx: ["shocklines", "sweat"], take: { y: -26, scale: 1.04 }, browLift: 14 },
    surprised:   { brow: "raised",    eyes: { upper: 0, wide: 1.07, pupil: 0.8 },             mouth: "surprised", take: { y: -12 }, browLift: 8 },
    scared:      { brow: "worried",   eyes: { upper: 0, lower: 0.12, wide: 1.1, pupil: 0.55 }, mouth: "gritted", fx: ["sweats"], shiver: true },
    angry:       { brow: "angry",     eyes: { upper: 0.38, slant: 1, pupil: 0.9 },            mouth: "frown", fx: ["vein"], take: { y: 6 } },
    furious:     { brow: "angry",     eyes: { upper: 0.32, slant: 1, pupil: 0.7, wide: 1.04 }, mouth: "aa_max", fx: ["vein", "steam"], shiver: true },
    sad:         { brow: "worried",   eyes: { upper: 0.45, slant: -1, look: [0, 6] },         mouth: "sad", take: { y: 10, rotation: 2 } },
    crying:      { brow: "worried",   eyes: { upper: 0.55, slant: -1, lower: 0.15 },          mouth: "sad", fx: ["tears"] },
    confused:    { brow: "skeptical", eyes: { upper: 0.15, look: [8, -6] },                   mouth: "frown", fx: ["question"], take: { rotation: 6 } },
    skeptical:   { brow: "skeptical", eyes: { upper: 0.32, lower: 0.12 },                     mouth: "smirk" },
    smug:        { brow: "happy",     eyes: { upper: 0.42, lower: 0.1 },                      mouth: "smirk", take: { rotation: -3 } },
    embarrassed: { brow: "worried",   eyes: { upper: 0.2, look: [10, 8] },                    mouth: "smile_closed", fx: ["blush", "sweat"] },
    disgusted:   { brow: "angry",     eyes: { upper: 0.35, lower: 0.3, slant: 0.4 },          mouth: "gritted", take: { rotation: 4, y: 6 } },
    thinking:    { brow: "skeptical", eyes: { upper: 0.2, look: [10, -10] },                  mouth: "rest" },
    determined:  { brow: "angry",     eyes: { upper: 0.25, slant: 0.5 },                      mouth: "rest", take: { y: -4 } },
    nervous:     { brow: "worried",   eyes: { upper: 0.05, look: [-9, 0] },                   mouth: "grin", fx: ["sweat"] },
    gloomy:      { brow: "worried",   eyes: { upper: 0.55, slant: -0.6, look: [0, 8] },       mouth: "frown", fx: ["gloom"] },
  };
  A.expression = function (tl, rootSel, t, name, o = {}) {
    const ex = A.EXPRESSIONS[name];
    if (!ex) throw new Error("Animator.expression: unknown " + name);
    const root = document.querySelector(rootSel), at = snap(t), dur = o.dur ?? 0.14;
    // brows: swap drawing, plus an extra lift for shock/surprise
    if (root.querySelector("[data-brow]")) {
      const brows = root.querySelectorAll("[data-brow]");
      const want = root.querySelector('[data-brow="' + ex.brow + '"]') ? ex.brow : "neutral";
      brows.forEach((b) => tl.set(b, { opacity: b.getAttribute("data-brow") === want ? 1 : 0 }, at));
      const lift = root.querySelector(".brows");
      if (lift) tl.to(lift, { y: -(ex.browLift || 0), duration: dur, ease: ex.browLift ? "back.out(3)" : "power2.out" }, at);
    }
    A.eyeState(tl, rootSel, at, ex.eyes, dur);
    if (o.mouth !== false && ex.mouth) {
      const m = root.querySelector('[data-mouth="' + ex.mouth + '"]') ? ex.mouth : MOUTH_FALLBACK[ex.mouth];
      if (m) A.states(tl, rootSel, "mouth", [[at, m]]);
    }
    // FX: hide the previous expression's, pop in this one's
    root.querySelectorAll("[data-fx]").forEach((fx) => {
      const on = (ex.fx || []).includes(fx.getAttribute("data-fx"));
      if (on) tl.fromTo(fx, { opacity: 0, scale: 0.5 }, { opacity: 1, scale: 1, duration: 0.18, ease: "back.out(3)" }, at + 0.04);
      else tl.to(fx, { opacity: 0, duration: 0.08 }, at);
    });
    if (o.take !== false && ex.take && o.headSel) A.take(tl, o.headSel, at, ex.take, { dip: 6, squash: 0.96, ant: 0.1 });
    if (ex.shiver && o.bodySel) A.shake(tl, o.bodySel, at + 0.1, { dur: 0.5, amp: 3, seed: Math.round(t * 100) });
  };

  /** Blink: every [data-lid] scales from 0 to 1 and back over 3–4 frames. Offsets the second lid by a frame. */
  A.blink = function (tl, rootSel, times) {
    const root = document.querySelector(rootSel);
    const lids = root.querySelectorAll("[data-lid]");
    if (!eyeKeys.has(root)) { initEyes(root); eyeKeys.set(root, [[0, 0]]); }
    const keys = eyeKeys.get(root);
    const restAt = (t) => { let v = 0; keys.forEach(([kt, up]) => { if (kt <= t) v = up; }); return v; };
    times.forEach((t) => {
      const rest = restAt(t);
      if (rest >= 0.95) return; // eyes already closed (laughing arc)
      // both eyes together, always: an offset between the lids reads as one-eyed blinking
      const t0 = snap(t);
      tl.to(lids, { scaleY: 1, duration: 2 / FPS, ease: "power2.in" }, t0)
        .to(lids, { scaleY: rest, duration: 3 / FPS, ease: "power2.out" }, t0 + 3 / FPS);
    });
  };

  /** Idle breathing: a finite sine yoyo (no repeat:-1). */
  A.breathe = function (tl, sel, start, end, { amount = 0.012, period = 3.2, origin = "50% 100%" } = {}) {
    const n = Math.max(1, Math.floor((end - start) / (period / 2)));
    tl.fromTo(sel, { scaleY: 1, scaleX: 1, transformOrigin: origin },
      { scaleY: 1 + amount, scaleX: 1 - amount * 0.4, duration: period / 2, ease: "sine.inOut", yoyo: true, repeat: n - 1, transformOrigin: origin }, start);
  };

  /** A take: anticipation (dip + squash) → snap to new pose with overshoot → settle.
   *  to: GSAP vars for the new pose (x, y, rotation …). */
  A.take = function (tl, sel, t, to = {}, { dip = 8, squash = 0.95, ant = 0.16, hit = 0.14, settle = 0.35 } = {}) {
    tl.to(sel, { y: `+=${dip}`, scaleY: squash, scaleX: 2 - squash, duration: ant, ease: "power2.in" }, t)
      .to(sel, { ...to, scaleY: 1.03, scaleX: 0.98, duration: hit, ease: "power3.out" }, t + ant)
      .to(sel, { scaleY: 1, scaleX: 1, duration: settle, ease: "elastic.out(1, 0.5)" }, t + ant + hit);
  };

  /** Follow-through: a dependent part (moustache, hair, ear-rings) repeats the parent's rotation late and damped. */
  A.follow = function (tl, sel, t, rotation, { lag = 0.06, dur = 0.5 } = {}) {
    tl.to(sel, { rotation: rotation * 1.25, duration: dur * 0.35, ease: "power2.out" }, t + lag)
      .to(sel, { rotation, duration: dur * 0.65, ease: "elastic.out(1, 0.4)" }, t + lag + dur * 0.35);
  };

  /** Re-time a finished scene to new word timings without re-authoring it. Build the scene timeline
   *  in the times it was written against, then wrap it: anchors = [[authoredTime, realTime], …]
   *  (scene-local, increasing). Returns the timeline to register. Things that must stay on the real
   *  clock (lip sync from lipsync.json, speech nods) are added to the RETURNED timeline, not `tl`. */
  A.warp = function (tl, anchors) {
    const m = gsap.timeline({ paused: true });
    tl.pause();
    for (let i = 0; i < anchors.length - 1; i++) {
      const [a0, r0] = anchors[i], [a1, r1] = anchors[i + 1];
      if (r1 - r0 <= 0.0005) continue;
      m.fromTo(tl, { time: a0 }, { time: a1, duration: r1 - r0, ease: "none", immediateRender: false }, r0);
    }
    return m;
  };

  /** Seeded camera shake on a wrapper (gunshot, impact). */
  A.shake = function (tl, sel, t, { dur = 0.3, amp = 14, seed = 9 } = {}) {
    const r = A.rng(seed), steps = Math.round(dur * FPS);
    for (let i = 0; i < steps; i++) {
      const k = 1 - i / steps;
      tl.set(sel, { x: (r() - 0.5) * 2 * amp * k, y: (r() - 0.5) * 2 * amp * k }, snap(t + i / FPS));
    }
    tl.set(sel, { x: 0, y: 0 }, snap(t + dur));
  };

  /** Dust motes / embers drifting through light: returns markup; animate with A.drift. */
  A.particles = function (count, box, seed = 11, { r: [r0, r1] = [1.5, 4], fill = "#FFE6B8" } = {}) {
    const r = A.rng(seed);
    let s = "";
    for (let i = 0; i < count; i++) {
      const x = box.x + r() * box.w, y = box.y + r() * box.h, rad = r0 + r() * (r1 - r0);
      s += `<circle class="mote" cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" r="${rad.toFixed(1)}" fill="${fill}" opacity="${(0.25 + r() * 0.6).toFixed(2)}"/>`;
    }
    return s;
  };
  A.drift = function (tl, sel, start, end, seed = 12, { dx = 40, dy = -90 } = {}) {
    const r = A.rng(seed);
    gsap.utils.toArray(sel).forEach((el) => {
      tl.fromTo(el, { x: 0, y: 0 }, { x: (r() - 0.3) * dx, y: dy * (0.5 + r()), duration: end - start, ease: "none" }, start);
    });
  };

  /** Captions in the house style: one chunk per [t0, t1, text], hard-ish 2-frame fade in, cut out. */
  A.captions = function (tl, sel) {
    gsap.utils.toArray(sel).forEach((el) => {
      const t0 = parseFloat(el.dataset.in), t1 = parseFloat(el.dataset.out);
      tl.fromTo(el, { opacity: 0 }, { opacity: 1, duration: 2 / FPS, ease: "none" }, snap(t0));
      tl.set(el, { opacity: 0 }, snap(t1));
    });
  };
})();
