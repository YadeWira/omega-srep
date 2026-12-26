#!/usr/bin/env python3
"""v8 archives that the encoder never writes, against osr_decoder.py.
    v8_cases.py EXE_CHECKED EXE WORKDIR [SEED COUNT]
Without SEED: the named cases. With it: COUNT random valid archives and as
many with one field made wrong (CRCs right again)."""
import os
import random
import struct
import subprocess
import sys

import osr_decoder as dec8
from osr_decoder import crc32c


M64 = (1 << 64) - 1


def vi(v, pad=0):
    o = bytearray()
    while v > 127:
        o.append(v & 127 | 128)
        v >>= 7
    o.append(v)
    for _ in range(pad):
        o[-1] |= 128
        o.append(0)
    return bytes(o)


def patches(ps, pad=0, count=None):
    """ps: [(skip, value bytes)]"""
    n = len(ps) if count is None else count
    return vi(n, pad) + b''.join(vi(s, pad) for s, _ in ps) + \
        b''.join(v for _, v in ps)


def section(kind, flags, data, size=None):
    return struct.pack('<HHI', kind, flags,
                       len(data) if size is None else size) + data


def limits(o, p, d, flags=1, size=16, kind=1, more=b''):
    return section(kind, flags, struct.pack('<IIQ', o, p, d) + more, size)


def build(matches, blocks, ext=b'', pad=0, size=None, table=None, ext_size=None,
          ext_crc=None, flags=0, max_match=1 << 20, stat=None, tail=b'',
          count=None, meta=(0, 0), hash_id=1, hash_size=0, seed=b'', version=8,
          magic=b'OSR8', lim=None):
    """matches: [(gap, length, distance)]; blocks: [(origsize, patches,
    literals)], no digest. lim: the limits section, by default the exact one."""
    if lim is None:
        lim = limits(max([b[0] for b in blocks] + [0]),
                     max([len(b[1]) for b in blocks] + [0]),
                     min(max([m[2] for m in matches] + [0]), M64))
    ext = lim + ext
    if table is None:
        table = struct.pack('<Q', len(matches) if count is None else count)
        for c in range(3):
            table += b''.join(vi(m[c], pad) for m in matches)
    table += tail
    table += struct.pack('<I', crc32c(table))
    size = sum(b[0] for b in blocks) if size is None else size
    h = struct.pack('<4sBBBBIIQ', magic, version, flags, hash_id, hash_size,
                    max_match, len(blocks), size)
    e = struct.pack('<I', len(ext) if ext_size is None else ext_size) + ext
    e += struct.pack('<I', crc32c(e) if ext_crc is None else ext_crc)
    if version == 7:
        e = b''
    body, crcs = b'', b''
    for orig, pat, lit in blocks:
        c = struct.pack('<I', crc32c(pat + lit))
        crcs += c
        body += struct.pack('<III', len(lit), orig, len(pat)) + c + pat + lit
    f = struct.pack('<4sIQQII', b'OSRF', len(blocks),
                    len(table) if stat is None else stat, *meta, crc32c(crcs))
    return h + struct.pack('<I', crc32c(h)) + seed + e + table + body + f + \
        struct.pack('<I', crc32c(f))


def run(cmd):
    r = subprocess.run(cmd, capture_output=True, timeout=120)
    return r.returncode, r.stdout, r.stderr.decode('latin1').strip()


def ours(a):
    try:
        return 'ok', dec8.decode(a)
    except dec8.Corrupt as e:
        return 'corrupt', str(e)
    except dec8.Unsupported as e:
        return 'unsupported', str(e)


def our_verify(a):
    try:
        dec8.Archive(a)
        return 'ok', ''
    except dec8.Corrupt as e:
        return 'corrupt', str(e)
    except dec8.Unsupported as e:
        return 'unsupported', str(e)


def compare(name, a, exes, w, verbose, expect=None):
    p, q = os.path.join(w, 'a'), os.path.join(w, 'b')
    with open(p, 'wb') as f:
        f.write(a)
    mine, bad = ours(a), []
    if expect is not None and mine[1 if mine[0] == 'ok' else 0] != expect:
        bad.append('dec8 differs from the model')
    if os.path.exists(q):
        os.remove(q)
    c, _, e = run([exes[0], '-d', p, q])
    got = ('ok', open(q, 'rb').read()) if c == 0 else (c, e)
    if c != 0 and os.path.exists(q):
        bad.append('output left behind')
    c2, so, e2 = run([exes[1], '-d', p, '-'])
    got2 = ('ok', so) if c2 == 0 else (c2, e2)
    for g in (got, got2):
        if mine[0] == 'ok':
            if g != mine:
                bad.append('-d')
        elif g[0] != 4:
            bad.append('-d')
    v, _, ve = run([exes[0], '--verify', p])
    mv = our_verify(a)
    if (v == 0) != (mv[0] == 'ok') or v not in (0, 4):
        bad.append('--verify')
    i, _, ie = run([exes[0], '-i', p])
    if verbose or bad:
        s = lambda x: x if len(x) < 40 else '%d bytes' % len(x)
        print('%-4s %-34s spec %s | -d %s | verify: spec %s, osrep %s %s | -i %d %s'
              % ('BAD' if bad else 'ok', name, (mine[0], s(mine[1])),
                 (got[0], got[1] if got[0] != 'ok' else s(got[1])), mv, v,
                 ve[-60:], i, ie[-60:]), sorted(set(bad)), flush=True)
    return not bad


def named():
    A = bytes(range(65, 65 + 16))
    yield 'empty input', build([], []), b''
    yield 'empty, one empty block', build([], [(0, b'', b'')]), b''
    yield 'empty, block of patch bytes', build([], [(0, patches([(0, b'a')]), b'')]), 'corrupt'
    yield 'stored', build([], [(3, b'', b'abc')]), b'abc'
    yield 'd1 patches', build([(1, 6, 1)], [(7, patches([(0, b'\1'), (0, b'\1'), (3, b'\2')]), b'a')]), b'abcccce'
    yield 'd1, every byte patched', build([(1, 6, 1)], [(7, patches([(0, b'\1')] * 6), b'a')]), b'abcdefg'
    yield 'd2', build([(2, 7, 2)], [(9, patches([(1, b'\1\1'), (2, b'\1\0')]), b'ab')]), None
    yield 'd3', build([(3, 9, 3)], [(12, patches([(0, b'\1\1\1'), (4, b'\1\0')]), b'abc')]), None
    yield 'd3 last width by match end', build([(3, 9, 3)], [(12, patches([(8, b'\1')]), b'abc')]), None
    yield 'd3 value of 3 in 1', build([(3, 9, 3)], [(12, patches([(8, b'\1\0\0')]), b'abc')]), 'corrupt'
    yield 'carry and wrap', build([(4, 8, 4)], [(12, patches([(0, b'\1\0\0\0'), (0, b'\xff\xff\xff\xff')]), b'\xff\xff\xff\xff')]), None
    yield 'zero value', build([(4, 8, 4)], [(12, patches([(2, bytes(4))]), b'abcd')]), b'abcd' * 3
    yield 'two adjacent matches', build([(16, 5, 16), (0, 5, 8)], [(26, patches([(3, b'\1\1'), (0, b'\1\1\1\1')]), A)]), None
    yield 'patch over literal gap', build([(16, 5, 16), (3, 5, 8)], [(29, patches([(5, b'\1\1\1\1')]), A + b'xyz')]), None
    yield 'skip to exactly the end', build([(16, 8, 16)], [(24, patches([(8, b'')]), A)]), 'corrupt'
    yield 'skip to the end, 4 value bytes', build([(16, 8, 16)], [(24, patches([(8, bytes(4))]), A)]), 'corrupt'
    yield 'skip past, literals after', build([(16, 8, 16)], [(28, patches([(9, bytes(4))]), A + b'wxyz')]), 'corrupt'
    yield 'patch cut by block edge', build([(16, 8, 16)], [(19, patches([(1, b'\1\1')]), A), (5, patches([(0, b'\1\1\1\1'), (0, b'\1')]), b'')]), None
    yield 'patch 4 bytes across block edge', build([(16, 8, 16)], [(19, patches([(1, b'\1\1\1\1')]), A), (5, b'', b'')]), 'corrupt'
    yield 'match over 3 blocks, empty between', build([(16, 24, 16)], [(20, patches([(0, b'\1\1\1\1')]), A), (0, b'', b''), (10, patches([(8, b'\7\7')]), b''), (10, b'', b'')]), None
    yield 'empty block with count', build([(16, 4, 16)], [(16, b'', A), (0, vi(0), b''), (4, b'', b'')]), None
    yield 'patch_count 0', build([(16, 8, 16)], [(24, vi(0), A)]), None
    yield 'patch_count 0 in 4 bytes, no matches', build([], [(16, vi(0, 3), A)]), A
    yield 'patch_count 0 and a byte', build([(16, 8, 16)], [(24, b'\0\0', A)]), 'corrupt'
    yield 'patch_count huge', build([(16, 8, 16)], [(24, vi((1 << 64) - 1) + b'\0\0', A)]), 'corrupt'
    yield 'patch_count over 64 bits', build([(16, 8, 16)], [(24, b'\xff' * 9 + b'\2\0\0', A)]), 'corrupt'
    yield 'skip 2^64-1', build([(16, 8, 16)], [(24, patches([(0, b'\1\1\1\1'), ((1 << 64) - 1, b'\1')]), A)]), 'corrupt'
    yield 'skip 2^32', build([(16, 8, 16)], [(24, patches([(1 << 32, b'\1\1\1\1')]), A)]), 'corrupt'
    yield 'value byte missing', build([(16, 8, 16)], [(24, patches([(0, b'\1\1\1')]), A)]), 'corrupt'
    yield 'value byte left over', build([(16, 8, 16)], [(24, patches([(0, b'\1\1\1\1\1')]), A)]), 'corrupt'
    yield 'patches in all-literal block', build([], [(16, patches([(0, b'\1\1\1\1')]), A)]), 'corrupt'
    yield 'non-minimal varints', build([(16, 40, 16)], [(56, patches([(3, b'\1\1\1\1')], 1), A)], pad=1), None
    # the bound: 2 * covered + 10
    m = [(16, 8, 16)]
    for extra in (0, 1):
        pad = 2 * 8 + 10 - 1 - 4 - 1 + extra   # count, value, last byte
        a = build(m, [(24, vi(1, min(pad, 8)) + vi(0, pad - min(pad, 8)) + b'\1\1\1\1', A)])
        yield 'patch_bytes at the bound +%d (long)' % extra, a, None
    for z in (8, 9, 10, 20):
        yield 'table varint, %d bytes' % (z + 1), build([], [(16, b'', A), (400, b'', b'')], table=struct.pack('<Q', 1) + vi(16, z) + vi(400) + vi(16)), None
    for z in (8, 9, 10):
        yield 'skip varint, %d bytes' % (z + 1), build([(16, 40, 16)], [(56, vi(1) + vi(0, z) + b'\1\1\1\1', A)]), None
        yield 'count varint, %d bytes' % (z + 1), build([(16, 40, 16)], [(56, vi(1, z) + vi(0) + b'\1\1\1\1', A)]), None
    yield 'second patch of no bytes at the end', build(m, [(24, patches([(4, b'\1\1\1\1'), (0, b'')]), A)]), 'corrupt'
    yield 'critical-size skip over two matches', build([(16, 5, 16), (0, 5, 8)], [(26, patches([(5, b'\1\1\1\1')]), A)]), None
    for h, z in ((0, 16), (2, 20), (3, 64), (5, 8)):
        yield 'reserved digest %d' % h, build([], [], hash_id=h, hash_size=z, seed=bytes(16 if h == 5 else 0)), 'unsupported'
    yield 'digest 4 without its seed', build([], [], hash_id=4, hash_size=16), 'corrupt'
    yield 'extra table bytes', build(m, [(24, b'', A)], tail=b'\0'), 'corrupt'
    yield 'length 0', build([(16, 0, 16), (0, 8, 16)], [(24, b'', A)]), 'corrupt'
    yield 'distance 0', build([(16, 8, 0)], [(24, b'', A)]), 'corrupt'
    yield 'distance over dst', build([(16, 8, 17)], [(24, b'', A)]), 'corrupt'
    yield 'gap wraps', build([(16, 8, 16), ((1 << 64) - 8, 8, 1)], [(24, b'', A)]), 'corrupt'
    yield 'length wraps', build([(16, (1 << 64) - 1, 16)], [(24, b'', A)]), 'corrupt'
    yield 'count + 1', build(m, [(24, b'', A)], count=2), 'corrupt'
    yield 'literals over origsize', build([], [(2, b'', b'abc')], size=2), 'corrupt'
    yield 'one literal too many', build(m, [(24, b'', A + b'x')]), 'corrupt'
    yield 'one literal too few', build(m, [(24, b'', A[1:])]), 'corrupt'
    yield 'literals in the wrong block', build(m, [(16, b'', A[1:]), (8, b'', b'x')]), 'corrupt'
    yield 'original_size', build(m, [(24, b'', A)], size=25), 'corrupt'
    yield 'max_match 0', build(m, [(24, b'', A)], max_match=0), None
    yield 'max_match max', build(m, [(24, b'', A)], max_match=0xffffffff), None
    for f in (1, 2, 128):
        yield 'header flags %d' % f, build(m, [(24, b'', A)], flags=f), 'corrupt'
    yield 'meta_offset', build(m, [(24, b'', A)], meta=(28, 0)), 'corrupt'
    yield 'meta_size', build(m, [(24, b'', A)], meta=(0, 1)), 'corrupt'
    yield 'v8 magic, version 7', build(m, [(24, b'', A)], version=7), 'corrupt'
    yield 'v7 magic, version 8', build(m, [(24, b'', A)], magic=b'OSR7'), 'corrupt'
    yield 'v7 with statsize', build([(16, 8, 16)], [(24, patches([(0, b'\1\1\1\1')]), A)], magic=b'OSR7', version=7), 'corrupt'
    yield 'hash_size 0, hash_id 4', build(m, [(24, b'', A)], hash_id=4), None
    yield 'hash_size 0, hash_id 200', build(m, [(24, b'', A)], hash_id=200), None
    yield 'hash_id 1, hash_size 16', build(m, [(24, b'', A)], hash_size=16), 'corrupt'
    ok = [(24, b'', A)]
    X = b'hello'
    yield 'ext non-critical', build(m, ok, ext=section(7, 0, X)), None
    yield 'ext non-critical, empty data', build(m, ok, ext=section(0, 0, b'')), None
    yield 'ext two, same type', build(m, ok, ext=section(7, 0, X) * 2), None
    yield 'ext critical', build(m, ok, ext=section(7, 1, X)), 'unsupported'
    yield 'ext critical, type 0', build(m, ok, ext=section(0, 1, b'')), 'unsupported'
    yield 'ext non-critical then critical', build(m, ok, ext=section(65535, 0, X) + section(2, 1, X)), 'unsupported'
    yield 'ext critical then broken', build(m, ok, ext=section(7, 1, X) + b'\0'), 'unsupported'
    # the limits: this archive needs 24, 0 and 16
    yield 'limits exact', build(m, ok, lim=limits(24, 0, 16)), None
    yield 'limits larger', build(m, ok, lim=limits(256 << 20, 0xffffffff, M64)), None
    yield 'no section (draft of 1.1)', build(m, ok, lim=b''), 'corrupt'
    yield 'other section, no limits', build(m, ok, lim=section(7, 0, X)), 'corrupt'
    yield 'critical section, no limits', build(m, ok, lim=section(7, 1, X)), 'unsupported'
    yield 'limits second', build(m, ok, lim=section(7, 0, X) + limits(24, 0, 16)), 'corrupt'
    yield 'limits twice', build(m, ok, lim=limits(24, 0, 16) * 2), 'corrupt'
    yield 'limits again, not critical', build(m, ok, lim=limits(24, 0, 16) + limits(24, 0, 16, 0)), 'corrupt'
    yield 'limits not critical', build(m, ok, lim=limits(24, 0, 16, 0)), 'corrupt'
    yield 'limits flags 3', build(m, ok, lim=limits(24, 0, 16, 3)), 'unsupported'
    yield 'limits size 15', build(m, ok, lim=limits(24, 0, 16, size=15)), 'corrupt'
    yield 'limits of 17 bytes', build(m, ok, lim=limits(24, 0, 16, size=17, more=b'x')), 'corrupt'
    yield 'limits of 0 bytes', build(m, ok, lim=section(1, 1, b'')), 'corrupt'
    yield 'limits cut', build(m, ok, lim=limits(24, 0, 16)[:20]), 'corrupt'
    yield 'type 257', build(m, ok, lim=limits(24, 0, 16, kind=257)), 'unsupported'
    yield 'max_origsize - 1', build(m, ok, lim=limits(23, 0, 16)), 'corrupt'
    yield 'max_origsize 256 MiB + 1', build(m, ok, lim=limits((256 << 20) + 1, 0, 16)), 'corrupt'
    yield 'max_distance - 1', build(m, ok, lim=limits(24, 0, 15)), 'corrupt'
    pm = [(24, patches([(0, bytes(4))]), A)]
    yield 'max_patch_bytes exact', build(m, pm, lim=limits(24, 6, 16)), None
    yield 'max_patch_bytes - 1', build(m, pm, lim=limits(24, 5, 16)), 'corrupt'
    yield 'over a limit in the last block', build(m, [(17, b'', A), (0, vi(0), b''), (7, b'', b'')], lim=limits(17, 0, 16)), 'corrupt'
    yield 'empty input, limits 0', build([], [], lim=limits(0, 0, 0)), b''
    yield 'limits then critical', build(m, ok, ext=section(2, 1, X)), 'unsupported'
    yield 'ext broken then critical', build(m, ok, ext=section(7, 0, X, 99) + section(7, 1, X)), 'corrupt'
    yield 'ext critical, table broken', build([(16, 8, 17)], ok, ext=section(7, 1, X)), None
    yield 'ext flag 2', build(m, ok, ext=section(7, 2, X)), 'unsupported'
    yield 'ext flag 0x8000', build(m, ok, ext=section(7, 0x8000, X)), 'unsupported'
    yield 'ext size +1', build(m, ok, ext=section(7, 0, X, 6)), 'corrupt'
    yield 'ext size max', build(m, ok, ext=section(7, 0, X, 0xffffffff)), 'corrupt'
    yield 'ext size -1', build(m, ok, ext=section(7, 0, X, 4)), 'corrupt'
    yield 'ext header cut', build(m, ok, ext=b'\7\0\0\0\0\0\0'), 'corrupt'
    yield 'ext crc', build(m, ok, ext=section(7, 0, X), ext_crc=1), 'corrupt'
    yield 'ext_size 0, bad crc', build(m, ok, ext_crc=1), 'corrupt'
    yield 'ext_size too small', build(m, ok, ext=section(7, 0, X), ext_size=32), 'corrupt'
    yield 'ext_size into the table', build(m, ok, ext_size=28), 'corrupt'
    yield 'ext_size max', build(m, ok, ext_size=0xffffffff), 'corrupt'
    yield 'stat too big by 1', build(m, ok, stat=16), 'corrupt'
    yield 'stat too small by 1', build(m, ok, stat=14), 'corrupt'
    yield 'stat 0', build(m, ok, stat=0), 'corrupt'
    yield 'stat 2^64-8', build(m, ok, stat=(1 << 64) - 8), 'corrupt'
    yield 'gap between ext and table', build(m, ok, table=b'\0' + struct.pack('<Q', 1) + vi(16) + vi(8) + vi(16), stat=15), None
    big = (64 << 10) - 32
    yield 'ext of 64 KiB', build(m, ok, ext=section(7, 0, bytes(big))), None
    yield 'ext of 64 KiB + 1', build(m, ok, ext=section(7, 0, bytes(big + 1))), 'corrupt'


def random_case(R):
    """a valid model: matches, blocks and patches; the output built here"""
    out, ms, patchd = bytearray(), [], []
    n = R.choice([1, 2, 5, 40])
    small = R.random() < .5
    items = []
    size = 0
    for _ in range(n):
        g = R.choice([0, 0, 1, 2, 5, R.randint(0, 300)])
        if size + g == 0:
            g = R.randint(1, 20)
        size += g
        d = min(size, R.choice([1, 2, 3, 4, 5, 8, 16, R.randint(1, size), size]))
        l = R.choice([1, 2, 3, 4, 5, 7, R.randint(1, 60), R.randint(1, 300 if small else 30000)])
        items.append((g, l, d))
        size += l
    size += R.choice([0, 0, 1, R.randint(0, 50)])
    cuts = [0, size]
    for _ in range(R.choice([0, 0, 1, 3, 10])):
        cuts.append(R.randint(0, size))
    if R.random() < .5:            # cuts near the ends of matches
        p = 0
        for g, l, d in items:
            p += g + l
            if R.random() < .5:
                cuts.append(min(size, max(0, p + R.randint(-4, 4))))
    cuts.sort()
    cover = bytearray(size)
    dist = {}
    p = 0
    for i, (g, l, d) in enumerate(items):
        p += g
        cover[p:p + l] = b'\1' * l
        dist[i] = (p, p + l, d)
        p += l
    blocks = []
    rate = R.choice([0, .01, .1, .5, 1])
    mi = 0
    for a, b in zip(cuts, cuts[1:]):
        lit, ps, skip, pos = bytearray(), [], 0, a
        while pos < b:
            while mi < n and dist[mi][1] <= pos:
                mi += 1
            if not cover[pos]:
                c = R.choice([0, 255, R.randrange(256)])
                lit.append(c)
                out.append(c)
                pos += 1
                continue
            s, e, d = dist[mi]
            if R.random() < rate:
                w = min(4, min(e, b) - pos, d)
                src = int.from_bytes(out[pos - d:pos - d + w], 'little')
                v = R.choice([0, 1, 256 ** w - 1, R.randrange(256 ** w)])
                out += ((src + v) % 256 ** w).to_bytes(w, 'little')
                ps.append((skip, v.to_bytes(w, 'little')))
                skip = 0
                pos += w
            else:
                out.append(out[pos - d])
                skip += 1
                pos += 1
        blocks.append((b - a, ps, bytes(lit)))
    return items, blocks, bytes(out)


def main():
    exes, w = sys.argv[1:3], sys.argv[3]
    os.makedirs(w, exist_ok=True)
    good = n = 0
    if len(sys.argv) < 5:
        for name, a, expect in named():
            good += compare(name, a, exes, w, True, expect)
            n += 1
    else:
        seed, count = int(sys.argv[4]), int(sys.argv[5])
        kinds = {}
        for it in range(count):
            R = random.Random(seed * 1000003 + it)
            ms, bl, out = random_case(R)
            # non-minimal skips can pass the bound of patch_bytes
            enc = lambda b, q=0: (b[0], patches(b[1], q) if b[1] else b'', b[2])
            ext = b''.join(section(R.randrange(65536), 0, R.randbytes(R.randint(0, 20)))
                           for _ in range(R.choice([0, 0, 1, 4])))
            a = build(ms, [enc(b) for b in bl], ext, pad=R.choice([0, 0, 1, 3]))
            good += compare('valid %d/%d' % (seed, it), a, exes, w, False, out)
            # one thing wrong; what the archive then means is up to dec8
            ms2, bl2 = list(ms), [enc(b, R.choice([0, 0, 1])) for b in bl]
            k = R.randrange(7)
            lim = None
            if k == 6:          # a limit next to the exact one
                x = [max(b[0] for b in bl2), max(len(b[1]) for b in bl2),
                     max(m[2] for m in ms2)]
                x[R.randrange(3)] += R.choice([-1, 0, 1])
                lim = limits(*(max(0, v) for v in x))
            elif k == 0:
                i = R.randrange(len(ms2))
                m = list(ms2[i])
                m[R.randrange(3)] += R.choice([-1, 1, 3])
                ms2[i] = tuple(max(0, x) for x in m)
            else:
                pb = [i for i, b in enumerate(bl2) if b[1]]
                i = R.choice(pb) if pb and k < 5 else R.randrange(len(bl2))
                o, p, l = bl2[i]
                p, l = bytearray(p), bytearray(l)
                if k == 1 and p:
                    p[R.randrange(len(p))] = R.choice([0, 1, 127, 128, 255])
                elif k == 2 and p:
                    del p[R.randrange(len(p))]
                elif k == 3 and p:
                    p.insert(R.randrange(len(p) + 1), R.choice([0, 1, 128]))
                elif k == 4 and p:
                    j = R.randrange(min(len(p), 8))
                    p[j] = (p[j] + R.choice([1, 255])) & 255
                elif i + 1 < len(bl2) and l:
                    o2, p2, l2 = bl2[i + 1]
                    bl2[i + 1] = (o2, p2, bytes(l[-1:]) + l2)
                    del l[-1]
                bl2[i] = (o, bytes(p), bytes(l))
            a = build(ms2, bl2, ext, lim=lim)
            r = ours(a)
            kinds[r[0] if r[0] == 'ok' else r[1]] = kinds.get(r[0] if r[0] == 'ok' else r[1], 0) + 1
            good += compare('changed %d/%d' % (seed, it), a, exes, w, False)
            n += 2
        print(seed, kinds)
    print('%d of %d agree' % (good, n))
    sys.exit(good != n)


if __name__ == '__main__':
    main()
