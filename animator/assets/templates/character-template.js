/* <NAME> — talking, gesturing character built from traced parts.
 * Copy to assets/characters/<name>.js, load after animator-kit.js and every <name>-*.js parts file.
 * Every number marked ← is read off `parts_to_svg.py grid <part>.png` (part pixels) or chosen for the
 * framing (frame pixels, 1080x1920), then checked in a zoomed snapshot. Never guess, never mirror.
 *
 * Rig contract ({{id}} = instance id given to A.mount):
 *   {{id}}-body (+ {{id}}-body-front)   torso, and its front copy that sits over the neck
 *   {{id}}-nod  > {{id}}-head           speech nods (real clock) > acting takes
 *   .eye .pupil [data-lid] [data-lowlid] [data-eyearc]     code eyes
 *   .brows > [data-brow=neutral|raised|angry|worried|skeptical|happy]
 *   [data-mouth=<shape>]                 traced mouth set (24 for a talker, 4-5 for a silent character)
 *   [data-fx=<symbol>]                   sweat, tears, blush, vein, shocklines, steam, question, …
 *   {{id}}-armL / -armR (+ -fore, -hand)  jointed arms, [data-hand=relaxed|open|explain|point]
 */
(function () {
  const A = window.Animator, P = A.parts, NAME = "<name>", INK = "#0B0D10";
  const SKIN = "<#hex sampled beside the eyes>";
  const HEAD_S = 1.4, BODY_S = 2.3, ARM_S = 1.5;            // ← parts sheets don't keep relative scale
  const COLLAR = { x: 540, y: 1040 }, COLLAR_PX = [0, 0];     // ← collar centre: frame / torso pixels
  const NECK = { x: 540, y: 1195 }, NECK_PX = [0, 0];         // ← neck bottom: frame / head pixels
  const SHOULDER_PX = { L: [0, 0], R: [0, 0] };               // ← armhole tops in torso pixels
  const at = (lx, ly) => [COLLAR.x + (lx - COLLAR_PX[0]) * BODY_S, COLLAR.y + (ly - COLLAR_PX[1]) * BODY_S];

  // ---- eyes (head pixels): centres and half-sizes of the empty eye whites ----
  const eyes = [{ cx: 0, cy: 0, rx: 30, ry: 15 }, { cx: 0, cy: 0, rx: 30, ry: 15 }];   // ← screen-left first
  const eyeMarkup = A.eyesMarkup(eyes, { skin: SKIN, ink: INK, line: 4, draw: true, iris: "#5A3320" });

  // ---- brows ----
  const BROW = { L: [0, 0], R: [0, 0], s: 0.8 };              // ← just above each eye
  const brows = ["neutral", "raised", "angry", "worried", "skeptical", "happy"].map((b, i) => {
    const pair = P[NAME + "/brow-" + b + "-pair"];            // a pair traced as one piece (brows touching)
    const inner = pair
      ? `<g transform="translate(${(BROW.L[0] + BROW.R[0]) / 2} ${BROW.L[1]}) scale(${BROW.s}) translate(${-pair.w / 2} ${-pair.h / 2})">${pair.svg}</g>`
      : ["L", "R"].map((sd) => { const p = P[NAME + "/brow-" + b + "-" + sd], [x, y] = BROW[sd];
          return `<g transform="translate(${x} ${y}) scale(${BROW.s}) translate(${-p.w / 2} ${-p.h / 2})">${p.svg}</g>`; }).join("");
    return `<g data-brow="${b}" ${i === 0 ? "" : 'opacity="0"'}>${inner}</g>`;
  }).join("");

  // ---- mouths: anchor = just under the nose, NOT the chin; lipY = lip line inside the patch ----
  const MOUTH = { x: 0, y: 0, s: 0.42, lipY: 100 };           // ←
  const fade = `<radialGradient id="{{id}}-mf" cx="0.5" cy="0.5" r="0.5"><stop offset="0.55" stop-color="#fff"/><stop offset="0.9" stop-color="#000"/></radialGradient>
      <mask id="{{id}}-mm" maskContentUnits="objectBoundingBox"><rect width="1" height="1" fill="url(#{{id}}-mf)"/></mask>`;
  const mouths = Object.keys(P).filter((k) => k.startsWith(NAME + "/mouth-")).map((k) => {
    const n = k.slice((NAME + "/mouth-").length), p = P[k];
    return `<g data-mouth="${n}" ${n === "rest" ? "" : 'opacity="0"'}><g transform="translate(${MOUTH.x} ${MOUTH.y}) scale(${MOUTH.s}) translate(${-p.w / 2} ${-MOUTH.lipY})"><g mask="url(#{{id}}-mm)">${p.svg}</g></g></g>`;
  }).join("");

  // ---- emotion symbols around the head (head pixels: x, y, scale) ----
  const FX = { sweat: [0, 0, 0.45], shocklines: [0, 0, 0.95], tears: [0, 0, 0.8], blush: [0, 0, 0.8], vein: [0, 0, 0.36], question: [0, 0, 0.5] };   // ←
  const fx = Object.entries(FX).filter(([n]) => P[NAME + "/fx-" + n]).map(([n, [x, y, s]]) => {
    const p = P[NAME + "/fx-" + n];
    return `<g data-fx="${n}" data-pivot="${x} ${y}" opacity="0"><g transform="translate(${x} ${y}) scale(${s}) translate(${-p.w / 2} ${-p.h / 2})">${p.svg}</g></g>`;
  }).join("");
  const headInner = `${fade}${mouths}${eyeMarkup}<g class="brows">${brows}</g>${fx}`;

  // ---- jointed arms: each side has its OWN drawings (j<L|R>-upper, -fore, -hand-*) ----
  const WRIST = { L: { relaxed: [0, 0], open: [0, 0], explain: [0, 0], point: [0, 0] },     // ← wrist stub, bottom of each hand
                  R: { relaxed: [0, 0], open: [0, 0], explain: [0, 0], point: [0, 0] } };
  const arm = (side) => {
    const [x, y] = at(...SHOULDER_PX[side]), j = NAME + "/j" + side + "-", hands = {};
    Object.entries(WRIST[side]).forEach(([n, [px, py]]) => (hands[n] = { part: j + "hand-" + n, px, py }));
    return A.jointArm({ id: "{{id}}-arm" + side, x, y, s: ARM_S, handS: 0.7, hands,
      upper: { part: j + "upper", px: 0, py: 0, len: 0 },     // ← shoulder-cap pivot, length to elbow
      fore: { part: j + "fore", px: 0, py: 0, len: 0 } });     // ← elbow pivot (bottom), length to cuff
  };
  // Poses for the screen-left arm; the screen-right arm flips the signs. Tune in snapshots.
  const POSES = { rest: { s: 3, e: 174, w: 0, hand: "relaxed" }, hello: { s: 25, e: -13, w: -6, hand: "open" },
                  explain: { s: 10, e: 45, w: -40, hand: "explain" }, point: { s: 8, e: 10, w: -12, hand: "point" } };
  const pose = (side, name) => { const p = POSES[name], k = side === "L" ? 1 : -1; return { s: p.s * k, e: p.e * k, w: p.w * k, hand: p.hand }; };

  // ---- body: armholes covered; front copy clipped to everything EXCEPT the collar opening, whose
  //      shape is traced from the garment drawing (view the torso on a green background) ----
  const HOLES = `<ellipse cx="0" cy="0" rx="27" ry="92" fill="<garment colour>"/><ellipse cx="0" cy="0" rx="27" ry="92" fill="<garment colour>"/>`;   // ←
  const OPENING = "M0,-30 L0,0 L0,0 L0,0 L0,-30 Z";            // ← polygon of the opening, extended up past the top
  const torso = (extra) => A.part(NAME + "/torso", Object.assign({ x: COLLAR.x, y: COLLAR.y, s: BODY_S, px: COLLAR_PX[0], py: COLLAR_PX[1], inner: HOLES }, extra));
  const T = P[NAME + "/torso"];

  const svg = `
<g id="{{id}}">
  ${torso({ id: "{{id}}-body" })}
  <g id="{{id}}-nod" data-pivot="${NECK.x} ${NECK.y}">
    ${A.part(NAME + "/head", { id: "{{id}}-head", x: NECK.x, y: NECK.y, s: HEAD_S, px: NECK_PX[0], py: NECK_PX[1], inner: headInner })}
  </g>
  ${torso({ id: "{{id}}-body-front", clipPath: `M0,0 H${T.w} V${T.h} H0 Z ${OPENING}` })}
  ${arm("L")}
  ${arm("R")}
</g>`;
  A.characters[NAME] = { svg, viewBox: "0 0 1080 1920", skin: SKIN, pose };
})();
