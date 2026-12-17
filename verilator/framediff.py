#!/usr/bin/env python3
"""Compare a sim frame dump against a reference screenshot (e.g. from bsnes).

Both images are reduced to SNES 5-bit color per channel before comparing, so
the 5->8 bit expansion an emulator uses does not matter. Writes a side-by-side
PNG: reference | sim | difference (differing pixels in magenta, rest dimmed).

  framediff.py ref.bmp sim.bmp out.png [--dx N] [--dy N] [--tol N]

--dx/--dy shift the sim image before comparing; --search finds the best
shift within +-8 pixels (useful when a screenshot is cropped differently).
"""
import argparse
from PIL import Image


def load5(path):
    im = Image.open(path).convert('RGB')
    if im.size != (256, 224):
        im = im.resize((256, 224), Image.NEAREST)
    return [tuple(v >> 3 for v in p) for p in im.getdata()]


def diff(ref, sim, dx, dy, tol):
    bad = []
    for y in range(224):
        for x in range(256):
            sx, sy = x - dx, y - dy
            if not (0 <= sx < 256 and 0 <= sy < 224):
                continue
            a = ref[y * 256 + x]
            b = sim[sy * 256 + sx]
            if max(abs(a[i] - b[i]) for i in range(3)) > tol:
                bad.append((x, y, a, b))
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('ref')
    ap.add_argument('sim')
    ap.add_argument('out')
    ap.add_argument('--dx', type=int, default=0)
    ap.add_argument('--dy', type=int, default=0)
    ap.add_argument('--tol', type=int, default=0, help='allowed 5-bit difference per channel')
    ap.add_argument('--search', action='store_true')
    a = ap.parse_args()

    ref, sim = load5(a.ref), load5(a.sim)
    dx, dy = a.dx, a.dy
    if a.search:
        best = None
        for sy in range(-8, 9):
            for sx in range(-8, 9):
                n = len(diff(ref, sim, sx, sy, a.tol))
                if best is None or n < best[0]:
                    best = (n, sx, sy)
        _, dx, dy = best
        print(f'best shift dx={dx} dy={dy}')
    bad = diff(ref, sim, dx, dy, a.tol)
    print(f'{len(bad)} differing pixels of {256 * 224}')
    from collections import Counter
    pairs = Counter((r, s) for _, _, r, s in bad)
    for (r, s), n in pairs.most_common(12):
        print(f'  ref {r} -> sim {s}: {n} px')

    out = Image.new('RGB', (256 * 3, 224))
    to8 = lambda c: tuple((v << 3) | (v >> 2) for v in c)
    rimg = Image.new('RGB', (256, 224)); rimg.putdata([to8(c) for c in ref])
    simg = Image.new('RGB', (256, 224)); simg.putdata([to8(c) for c in sim])
    dimg = Image.new('RGB', (256, 224)); dimg.putdata([tuple(v // 3 for v in to8(c)) for c in ref])
    for x, y, _, _ in bad:
        dimg.putpixel((x, y), (255, 0, 255))
    out.paste(rimg, (0, 0)); out.paste(simg, (256, 0)); out.paste(dimg, (512, 0))
    out.resize((256 * 3 * 2, 224 * 2), Image.NEAREST).save(a.out)


if __name__ == '__main__':
    main()
