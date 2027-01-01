#!/usr/bin/env python3
"""Packs the measured responses of Photoshop's Vibrance adjustment into PCRender's Tables/vibrance.xz.

    pack.py <measurements> <photocraft's tables> <out>

<measurements> holds `tif/pair-v<V>-s<S>.tif` and `tif/tone-v0-s0-temp<T>-tint<I>.tif`: Photoshop's 8-bit sRGB picture of the
33-level grid (red fastest, levels 0, 8 … 248, 255) under one Vibrance layer (see README.md); `flip[ab]-...` are the same near the
line where its blue falls. <photocraft's tables> holds
vibrance_modern.bin and temperature_tint.bin from its crates/compose/src/adjust (MIT OR Apache-2.0): the single sliders.

The packed file is the tables one after another, in the order `VibranceResponse` reads them, as RGB bytes: Vibrance +, -,
Saturation +, -; Temperature +, -, Tint +, -; the Vibrance and Saturation pairs; the Temperature and Tint pairs; the settings near the
line. Within a group a table is stored as its change from the one before of the same size (the first from nothing), and each byte of that minus the previous
triplet's along red, all wrapping; then xz."""
import lzma, os, struct, sys, zlib
POSITIVE = [1, 2, 3, 5, 7, 10, 15, 20, 25, 30, 40, 50, 60, 70, 80, 90, 100]
NEGATIVE = [1, 3, 10, 25, 50, 75, 90, 100]
TONE = [1, 5, 10, 25, 40, 50, 60, 75, 90, 100]
PAIR_V, PAIR_S, PAIR_T = [-100, -75, -50, -25, -10, 10, 25, 50, 75, 100], [10, 25, 50, 75, 100], [-100, -50, -25, 25, 50, 100]
# Temperature: Tints, near the line where blue falls. Left out on purpose, so that PhotoshopVibranceTests has pictures the tables
# don't know: -100 with 12 and -50 with 80.
NEAR_LINE = {-100: [8, 16, 20], -75: [25, 32, 40, 50], -50: [57, 65, 72], -25: [75, 88]}
LEVELS = [min(i * 8, 255) for i in range(33)]


def undo_red(d, n):
    o = bytearray(len(d))
    for line in range(0, len(d), n * 3):
        p = [0, 0, 0]
        for i in range(line, line + n * 3):
            k = (i - line) % 3
            p[k] = (p[k] + d[i]) & 255
            o[i] = p[k]
    return bytes(o)


def along_red(t, n):
    o = bytearray(t)
    for line in range(0, len(t), n * 3):
        for i in range(line + n * 3 - 1, line + 2, -1): o[i] = (t[i] - t[i - 3]) & 255
    return bytes(o)


def photocraft(folder):
    raw = zlib.decompress(open(folder + '/vibrance_modern.bin', 'rb').read()); size = 33 ** 3 * 3; at = 0; groups = []
    for values in (POSITIVE, NEGATIVE, POSITIVE, NEGATIVE):
        prev = bytes(x for b in LEVELS for g in LEVELS for r in LEVELS for x in (r, g, b)); group = []
        for _ in values:
            prev = bytes((p + q) & 255 for p, q in zip(prev, undo_red(raw[at:at + size], 33))); at += size; group.append((33, prev))
        groups.append(group)
    assert at == len(raw)
    raw = zlib.decompress(open(folder + '/temperature_tint.bin', 'rb').read()); at = 0
    for _ in range(4):
        group = []
        for a in TONE:
            n = 33 if a in (25, 50, 100) else 17; size = n ** 3 * 3; group.append((n, undo_red(raw[at:at + size], n))); at += size
        groups.append(group)
    assert at == len(raw)
    return groups


def picture(path):
    """The grid's 33^3 triplets from one of Photoshop's uncompressed 8-bit TIFFs."""
    b = open(path, 'rb').read(); e = '>' if b[:2] == b'MM' else '<'; o = struct.unpack(e + 'I', b[4:8])[0]; t = {}
    for i in range(struct.unpack(e + 'H', b[o:o + 2])[0]):
        tag, typ, n = struct.unpack(e + 'HHI', b[o + 2 + 12 * i:o + 10 + 12 * i]); w = {1: 1, 3: 2, 4: 4}.get(typ, 1); at = o + 10 + 12 * i
        if w * n > 4: at = struct.unpack(e + 'I', b[at:at + 4])[0]
        if typ in (1, 3, 4): t[tag] = struct.unpack(e + str(n) + {1: 'B', 3: 'H', 4: 'I'}[typ], b[at:at + w * n])
    assert t.get(259, (1,))[0] == 1 and t[258][0] == 8 and t.get(284, (1,))[0] == 1, path
    px = b''.join(b[p:p + n] for p, n in zip(t[273], t[279])); s = t[277][0]
    return bytes(x for i in range(0, 33 ** 3 * s, s) for x in px[i:i + 3])


def main(measured, tables, out):
    groups = photocraft(tables)
    groups.append([(33, picture(f'{measured}/tif/pair-v{v}-s{s}.tif')) for v in PAIR_V for s in PAIR_S])
    groups.append([(33, picture(f'{measured}/tif/tone-v0-s0-temp{t}-tint{i}.tif')) for t in PAIR_T for i in PAIR_T])
    near = lambda t, i: next(p for p in (f'{measured}/tif/{k}-v0-s0-temp{t}-tint{i}.tif' for k in ('flipa', 'flipb')) if os.path.exists(p))
    groups.append([(33, picture(near(t, i))) for t, tints in NEAR_LINE.items() for i in tints])
    raw = bytearray()
    for group in groups:
        last = {}
        for n, t in group:
            p = last.get(n); d = bytes((x - y) & 255 for x, y in zip(t, p)) if p else t; raw += along_red(d, n); last[n] = t
    packed = lzma.compress(bytes(raw), format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC32, preset=9 | lzma.PRESET_EXTREME)
    open(out, 'wb').write(packed); print(len(raw), 'bytes in', sum(map(len, groups)), 'tables, packed', len(packed))


if __name__ == '__main__': main(*sys.argv[1:])
