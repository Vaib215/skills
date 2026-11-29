#!/usr/bin/env python3
"""TEMPLATE (copy to tools/build_timing.py and edit STARTS, SCENES, SFX, CUES for your film).

Rebuild everything that depends on word timings, so a re-recorded or re-cut voice clip never means
re-authoring scenes: writes assets/voice_final/warp.js (authored -> real time anchors per scene, for
Animator.warp) and the <audio> lines in index.html (voice durations, SFX moved with the warp).
"Authored" timings = assets/voice_final/words.json, the word times the scenes were written against;
real timings = NNN.words.json from the skill's align.py. Run after any change to a voice clip.
If the scenes were written against align.py timings from the start, authored == real and the warp
is the identity."""
import bisect, json, re, subprocess
STARTS = [0.3, 6.4, 11.2, 18.7, 25.7, 33.5, 40.2, 46.3, 52.0]
SCENES = [("room1", 0, 18.5), ("tower", 18.5, 14.8), ("choice", 33.3, 12.8), ("host", 46.1, 13.9)]
SFX = {'pop': ('sfx_001.mp3', 0.6), 'whoosh': ('sfx_002.mp3', 0.3), 'thud': ('sfx_003.mp3', 0.9), 'beep': ('sfx_004.mp3', 0.3),
       'chime': ('sfx_005.mp3', 1.3), 'impact': ('sfx_006.mp3', 2.0), 'swell': ('sfx_007.mp3', 2.0), 'paper': ('sfx_008.mp3', 1.0)}
CUES = [('pop',1.4,.35),('pop',1.9,.35),('pop',6.44,.35),('pop',8.43,.35),('pop',8.94,.35),('chime',12.2,.4),('whoosh',13.2,.4),('whoosh',14.8,.4),('beep',15.2,.5),
 ('pop',18.76,.35),('pop',19.35,.35),('pop',20.26,.35),('whoosh',20.8,.35),('thud',21.67,.5),('thud',22.05,.45),('thud',22.3,.45),('thud',23.3,.45),('thud',24.1,.6),
 ('swell',26.4,.5),('whoosh',27.6,.4),('paper',28.2,.4),('paper',29.0,.4),('thud',29.89,.7),('thud',30.8,.7),('thud',31.64,.8),
 ('whoosh',34.94,.4),('paper',35.96,.4),('whoosh',38.35,.6),('impact',38.45,.45),('pop',40.44,.35),('thud',41.1,.5),('chime',41.72,.4),('pop',42.75,.35),('pop',43.35,.35),('chime',44.3,.4),
 ('impact',47.45,.5),('pop',52.56,.35),('pop',54.13,.35),('whoosh',57.2,.3),('chime',57.45,.45)]   # authored times
ns = ['%03d' % i for i in range(1, 10)]
old = json.load(open('assets/voice_final/words.json'))
new = {n: json.load(open(f'assets/voice_final/{n}.words.json')) for n in ns}
A = [(0.0, 0.0)]
for n, s0 in zip(ns, STARTS):
    for o, w in zip(old[n], new[n]):
        a, r = s0 + o['start'], s0 + w['start']
        if a > A[-1][0] + 0.03 and r > A[-1][1] + 0.03:
            A.append((round(a, 3), round(r, 3)))
A.append((60.0, 60.0))
def warp(t):
    xs = [a for a, _ in A]; i = max(1, min(len(A) - 1, bisect.bisect_right(xs, t)))
    (a0, r0), (a1, r1) = A[i - 1], A[i]; return r0 + (t - a0) * (r1 - r0) / (a1 - a0)
W = {}
for name, s0, T in SCENES:
    W[name] = [[0, 0]] + [[round(a - s0, 3), round(r - s0, 3)] for a, r in A
                          if s0 + 0.05 < a < s0 + T - 0.05 and s0 + 0.05 < r < s0 + T - 0.05] + [[T, T]]
open('assets/voice_final/warp.js', 'w').write('window.WARP = ' + json.dumps(W) + ';\n')
dur = lambda f: float(subprocess.check_output(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', f]).decode())
lines = ''
for n, s in zip(ns, STARTS):
    lines += f'      <audio id="vo-{n}" src="assets/voice_final/{n}.wav" data-start="{s}" data-duration="{dur(f"assets/voice_final/{n}.wav"):.3f}" data-track-index="1" data-volume="1.25"></audio>\n'
lines += '      <audio id="bgm" src=".media/audio/bgm/bgm_001.wav" data-start="0" data-duration="60" data-track-index="2" data-volume="0.16" data-fade-in="0.6" data-fade-out="1.5"></audio>\n'
for k, (name, t, v) in enumerate(CUES):
    f, d = SFX[name]
    lines += f'      <audio id="sfx-{k:02d}" src=".media/audio/sfx/{f}" data-start="{warp(t):.3f}" data-duration="{d}" data-track-index="{3 + k % 3}" data-volume="{v}"></audio>\n'
s = open('index.html').read()
s = re.sub(r'      <audio [^\n]*</audio>\n', '', s)
i = s.index('    </div>\n    <script>')
open('index.html', 'w').write(s[:i] + lines + s[i:])
print('anchors', len(A), 'max shift %.2f s' % max(abs(a - r) for a, r in A), '| counts at', [round(warp(t), 2) for t in (21.67, 22.05, 22.3, 23.3, 24.1)])
