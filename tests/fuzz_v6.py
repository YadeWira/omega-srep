#!/usr/bin/env python3
"""Structure-aware fuzzer for the v6 decoder (format-v6.md).

usage: fuzz_v6.py OSREP LIB_PROGRAM SEED_DIR WORK_DIR CASES [RNG_SEED]
       fuzz_v6.py --cross IN.osr OUT.osr   (v7 archive -> v6, same matches)

Every case takes one seed archive (*.osr in SEED_DIR, its original next to
it without the suffix), mutates it and runs `osrep -d`, `osrep --verify` and
LIB_PROGRAM (tests/fuzz_v6_lib.c: osrep_decompress) on it.  Most mutations
rebuild the archive with valid CRCs (header, blocks, dup meta, footer), so
the decoder's own checks are reached.  A case fails when a run crashes,
reports an RTL error (the binaries are built with -Cr -Ct -CR), exits with a
code outside the documented ones, uses more than MAX_CPU seconds or MAX_RSS
bytes, when the CLI and the library do not agree (verdict, kind of error,
bytes), when --verify rejects what -d accepts, or when an archive with
digests decodes to other bytes than the seed's original.  Failing cases are
kept in WORK_DIR/bad-*.osr.  Deterministic for a given RNG_SEED.
"""
import os
import random
import struct
import subprocess
import sys
import threading

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fuzz_v7 import (Archive as ArchiveV7, RTL_WORDS, crc32c, pick_val,  # noqa: E402
                     vdec, venc)

HDR, FTR, BLKH = 28, 36, 16
SEED_SIZE = {4: 32, 5: 16}
U32, U64 = (1 << 32) - 1, (1 << 64) - 1
# the seeds decode to at most 4 MiB
MAX_CPU, MAX_RSS, WALL = 5.0, 96 << 20, 60


class Archive:
    """A parsed v6 archive that can be written back with fresh CRCs."""

    def __init__(self, d):
        self.hdr = bytearray(d[:HDR])
        hs = self.hdr[7]
        p = HDR + (SEED_SIZE.get(self.hdr[6], 0) if hs else 0)
        self.seed = d[HDR:p]
        (self.fmagic, self.fblocks, _, mo, ms, _, _) = struct.unpack('<IIQQIII', d[-FTR:])
        self.meta = bytearray(d[mo:mo + ms])
        self.meta_off = self.meta_size = self.stat = None  # None: the real one
        end = mo if ms else len(d) - FTR
        self.blocks = []
        while p < end:
            lit, orig, st, _ = struct.unpack_from('<IIII', d, p)
            p += BLKH
            rec, q, rows = d[p + hs:p + hs + st], 0, []
            while q < st:
                row = []
                for _ in range(3):
                    v, q = vdec(rec, q)
                    row.append(v)
                rows.append(row)
            self.blocks.append({'lit': lit, 'orig': orig, 'dig': d[p:p + hs],
                                'rows': rows, 'data': bytearray(d[p + hs + st:p + hs + st + lit]),
                                'raw': None, 'stat': None})
            p += hs + st + lit

    def build(self):
        h = bytearray(self.hdr)
        struct.pack_into('<I', h, 24, crc32c(h[:24]))
        out = bytearray(h) + self.seed
        chain = total = 0
        for b in self.blocks:
            rec = b['raw'] if b['raw'] is not None else rows_bytes(b['rows'])
            st = len(rec) if b['stat'] is None else b['stat']
            pl = bytes(b['dig']) + rec + bytes(b['data'])
            c = crc32c(pl)
            out += struct.pack('<IIII', b['lit'], b['orig'], st, c) + pl
            chain = crc32c(struct.pack('<I', c), chain)
            total += st
        off = 0
        if self.meta:
            off = len(out)
            m = self.meta
            struct.pack_into('<I', m, len(m) - 4, crc32c(m[:-4]))
            out += m
        f = struct.pack('<IIQQII', self.fmagic, self.fblocks,
                        total if self.stat is None else self.stat,
                        off if self.meta_off is None else self.meta_off,
                        len(self.meta) if self.meta_size is None else self.meta_size, chain)
        return bytes(out + f + struct.pack('<I', crc32c(f)))

    def set_count(self, n):
        self.fblocks = n
        struct.pack_into('<I', self.hdr, 12, n)

    @property
    def orig(self):
        return struct.unpack_from('<Q', self.hdr, 16)[0]

    @orig.setter
    def orig(self, v):
        struct.pack_into('<Q', self.hdr, 16, v & U64)


def rows_bytes(rows):
    return b''.join(venc(v & U64) for row in rows for v in row)


def cross(src, dst):
    """Write the matches of a v7 archive as v6 records, which go to the block
    of their source: matches that cross blocks, unlike OSREP's own v6."""
    a = ArchiveV7(open(src, 'rb').read())
    rows, end = [], 0
    for gap, ln, dist in zip(a.gap, a.len, a.dist):
        rows.append((end + gap - dist, ln, dist))
        end += gap + ln
    rows.sort()
    h = bytearray(a.hdr)
    h[3], h[4] = ord('6'), 6
    hs = h[7]
    v6 = Archive(bytes(h) + a.seed + struct.pack('<IIQQIII', a.fmagic, a.fblocks, 0, 0, 0, 0, 0))
    start = i = 0
    for lit, orig, _, _, pl in a.blocks:
        recs, prev = [], start
        while i < len(rows) and rows[i][0] < start + orig:
            recs.append([rows[i][0] - prev, rows[i][1], rows[i][2]])
            prev = rows[i][0]
            i += 1
        v6.blocks.append({'lit': lit, 'orig': orig, 'dig': pl[:hs], 'rows': recs,
                          'data': pl[hs:], 'raw': None, 'stat': None})
        start += orig
    open(dst, 'wb').write(v6.build())


def mutate(r, data):
    """Return (description, mutated bytes)."""
    kind = r.randrange(16)
    if kind == 0:  # raw byte flips; CRCs stay as they were
        d = bytearray(data)
        for _ in range(r.randint(1, 8)):
            d[r.randrange(len(d))] ^= 1 << r.randrange(8)
        return 'flip', bytes(d)
    if kind == 1:
        if r.randrange(2):
            return 'truncate', data[:r.randrange(len(data))]
        return 'extend', data + bytes(r.randrange(1, 64))
    a = Archive(data)
    full = [b for b in a.blocks if b['rows']]
    if kind in (2, 3, 4) and full:  # record fields
        for _ in range(r.randint(1, 3)):
            row = r.choice(r.choice(full)['rows'])
            i = r.randrange(3)
            row[i] = pick_val(r, row[i])
        return 'rec-field', a.build()
    if kind == 5 and full:  # reorder, drop or duplicate records
        rows = r.choice(full)['rows']
        i, op = r.randrange(len(rows)), r.randrange(3)
        if op == 0:
            del rows[i]
        elif op == 1:
            rows.insert(i, list(rows[i]))
        else:
            j = r.randrange(len(rows))
            rows[i], rows[j] = rows[j], rows[i]
        return 'rec-rows', a.build()
    if kind == 6 and full:  # odd varints
        b = r.choice(full)
        raw = bytearray(rows_bytes(b['rows']))
        p = r.randrange(len(raw) + 1)
        raw[p:p] = r.choice([b'\x80\x00', b'\xff' * 11 + b'\x01', b'\0',
                             bytes(r.randrange(256) for _ in range(5))])
        b['raw'] = bytes(raw)
        return 'rec-raw', a.build()
    if kind == 7:  # header fields
        f = r.choice(['orig', 'count', 'hash', 'flags', 'max', 'ver', 'magic'])
        h = a.hdr
        if f == 'orig':
            a.orig = pick_val(r, a.orig)
        elif f == 'count':
            v = pick_val(r, a.fblocks) & U32
            struct.pack_into('<I', h, 12, v)
            if r.randrange(4):
                a.fblocks = v
        elif f == 'hash':  # every digest type of the spec, or anything
            h[6], h[7] = r.choice([(0, 16), (1, 0), (2, 20), (3, 64), (5, 8),
                                   (r.randrange(8), r.randrange(256))])
        elif f == 'flags':
            h[5] = r.choice([0, 1, 2, 128])
        elif f == 'max':
            struct.pack_into('<I', h, 8, r.randrange(1 << 32))
        elif f == 'ver':
            h[4] = r.choice([5, 7, 8, 255])
        else:
            h[3] = r.choice(b'579:')
            h[4] = h[3] - 48
        return 'header-' + f, a.build()
    if kind in (8, 9) and a.blocks:  # block header fields
        b = r.choice(a.blocks)
        f = r.choice(['lit', 'orig', 'stat'])
        b[f] = pick_val(r, b[f] or 5) & U32
        return 'block-field', a.build()
    if kind == 10 and len(a.meta) > 28:  # dup meta: counts and chunk table
        op = r.randrange(4)
        if op == 0:
            struct.pack_into('<Q', a.meta, r.choice([8, 16]), pick_val(r, 3) & U64)
        elif op == 1:
            p = r.randrange(24, len(a.meta) - 3)
            a.meta[p:p] = bytes(r.randrange(256) for _ in range(r.randint(1, 5)))
        elif op == 2:  # the length of the first (always unique) chunk
            struct.pack_into('<I', a.meta, 25, pick_val(r, 4096) & U32)
        else:
            a.meta[r.randrange(4, len(a.meta) - 4)] = r.randrange(256)
        return 'meta', a.build()
    if kind == 11 and len(a.blocks) > 1:  # drop or repeat a block
        i = r.randrange(len(a.blocks))
        if r.randrange(2):
            a.blocks.insert(i, dict(a.blocks[i]))
            a.orig += a.blocks[i]['orig']
        else:
            a.orig -= a.blocks[i]['orig']
            del a.blocks[i]
        a.set_count(len(a.blocks))
        return 'blocks', a.build()
    if kind == 12 and a.blocks:  # a block size forged together with the total
        b = r.choice(a.blocks)
        v = r.choice([1 << 28, 1 << 30, (1 << 31) - 1, 1 << 31, 3 << 30, U32])
        a.orig += v - b['orig']
        b['orig'] = v
        return 'forged-size', a.build()
    if kind == 13 and full:  # the longest match, many times over
        b = r.choice(full)
        i = max(range(len(b['rows'])), key=lambda k: b['rows'][k][1])
        b['rows'][i + 1:i + 1] = [[0] + b['rows'][i][1:]] * r.choice([2, 5, 500, 20000])
        return 'overlap', a.build()
    if kind == 14 and a.blocks:  # digest or literal bytes
        b = r.choice(a.blocks)
        part = 'dig' if b['dig'] and r.randrange(2) else 'data'
        x = bytearray(b[part])
        if x:
            x[r.randrange(len(x))] ^= 1 << r.randrange(8)
            b[part] = x
        return 'block-bytes', a.build()
    if kind != 15:  # nothing of that kind in this archive
        return mutate(r, data)
    f = r.choice(['meta_off', 'meta_size', 'stat'])
    setattr(a, f, r.choice([0, 1, 28, 100, U32] if f == 'meta_size' else [0, 1, 28, 1 << 40, U64]))
    return 'footer', a.build()


def run(cmd):
    """(exit code, stderr, CPU seconds, peak RSS in bytes)"""
    p = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    timer = threading.Timer(WALL, p.kill)
    timer.start()
    err = p.stderr.read().decode('latin-1')
    p.stderr.close()
    _, status, ru = os.wait4(p.pid, 0)
    timer.cancel()
    p.returncode = -(status & 127) if status & 127 else status >> 8
    rss = ru.ru_maxrss * (1 if sys.platform == 'darwin' else 1024)
    return p.returncode, err.strip(), ru.ru_utime + ru.ru_stime, rss


def check(osrep, lib, case, work, orig):
    """The reasons why a case fails, and whether -d accepted it.
    orig: the bytes it must decode to if accepted, or None."""
    out, out_lib = os.path.join(work, 'case.out'), os.path.join(work, 'case.lib')
    for f in (out, out_lib):
        if os.path.exists(f):
            os.remove(f)
    d = run([osrep, '-d', case, out])
    v = run([osrep, '--verify', case])
    b = run([lib, case, out_lib])
    why = []
    for name, (c, err, cpu, rss), ok in (('-d', d, (0, 4)), ('--verify', v, (0, 4)),
                                         ('library', b, (0, 1, 5, 7))):
        if c not in ok:
            why.append(f'{name}: exit {c}: {err[:200]}')
        # "... overflows 64 bits" is one of the decoder's own messages
        if any(w in err.replace('overflows', '') for w in RTL_WORDS):
            why.append(f'{name}: RTL error: {err[:200]}')
        if cpu > MAX_CPU:
            why.append(f'{name}: {cpu:.1f} s of CPU')
        if rss > MAX_RSS:
            why.append(f'{name}: {rss >> 20} MiB of memory')
    if (d[0] == 0) != (b[0] == 0):
        why.append(f'-d rc={d[0]} ({d[1][:100]}) but library rc={b[0]} ({b[1][:100]})')
    if d[0] == 0 and v[0] != 0:
        why.append(f'-d accepts what --verify rejects: {v[1][:100]}')
    if d[0] == 4:
        kind = (5 if 'newer OSREP' in d[1] else 7 if 'digest type not supported' in d[1] else 1)
        # a larger version byte is also "newer", without the word
        if b[0] != kind and not (b[0] == 5 and 'version' in d[1]):
            why.append(f'library rc={b[0]}, expected {kind}: {d[1][:100]}')
    if d[0] == 0 and b[0] == 0:
        got = open(out, 'rb').read()
        if got != open(out_lib, 'rb').read():
            why.append('the library decodes other bytes than -d')
        if orig is not None and got != orig:
            why.append('accepted with wrong output')
    return why, d[0] == 0


def main():
    if sys.argv[1] == '--cross':
        return cross(sys.argv[2], sys.argv[3])
    osrep, lib, seed_dir, work = sys.argv[1:5]
    cases = int(sys.argv[5])
    rng_seed = int(sys.argv[6]) if len(sys.argv) > 6 else 1
    r = random.Random(rng_seed)
    seeds = {}
    case = os.path.join(work, 'case.osr')
    for f in sorted(os.listdir(seed_dir)):
        if not f.endswith('.osr'):
            continue
        d = open(os.path.join(seed_dir, f), 'rb').read()
        orig = open(os.path.join(seed_dir, f[:-4]), 'rb').read()
        seeds[f] = d, orig
        if Archive(d).build() != d:
            print(f'seed {f}: the parser does not write it back')
            return 1
        open(case, 'wb').write(d)
        why, accepted = check(osrep, lib, case, work, orig)
        if why or not accepted:
            print(f'seed {f} does not decode: {why}')
            return 1
    bad, stats = 0, {}
    for k in range(cases):
        f = r.choice(list(seeds))
        d, orig = seeds[f]
        desc, data = mutate(r, d)
        open(case, 'wb').write(data)
        # the digests cover each block: without them, with other blocks or
        # with another chunk table, other bytes are not an error
        fixed = len(data) > 7 and data[7] != 0 and desc not in ('meta', 'blocks')
        why, accepted = check(osrep, lib, case, work, orig if fixed else None)
        for w in why:
            print(f'case {k} ({f}, {desc}): {w}', flush=True)
        if why:
            bad += 1
            open(os.path.join(work, f'bad-{k:06d}-{desc}.osr'), 'wb').write(data)
        s = stats.setdefault(desc, [0, 0])
        s[0] += 1
        s[1] += accepted
    print('mutations (cases, accepted): ' +
          ', '.join(f'{x} {v[0]}/{v[1]}' for x, v in sorted(stats.items())))
    print(f'{cases} cases, {bad} failures')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
