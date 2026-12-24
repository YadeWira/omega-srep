#!/usr/bin/env python3
"""Small archives with valid CRCs that lie about their sizes, repeat work or
need a reader this one is not.  Driven by tests/hostile.sh.

usage: hostile.py OSREP LIB_PROGRAM WORK_DIR

LIB_PROGRAM is tests/fuzz_v6_lib.c.  Each archive must be refused (or
decoded) with the expected codes and message by `osrep -d` and the library,
within MAX_CPU seconds and MAX_RSS bytes.
"""
import hashlib
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fuzz_v6 import run  # noqa: E402
from fuzz_v7 import crc32c, venc  # noqa: E402

G, M = 1 << 30, 1 << 20
MAX_CPU, MAX_RSS = 10.0, 300 << 20
SEEDS = {5: 16}


def with_crc(b):
    return b + struct.pack('<I', crc32c(b))


def archive(ver, orig, blocks, table=b'', meta=b'', digest=(1, 0), seed=b''):
    """blocks: (origsize, digest + records, literals, statsize)"""
    out = with_crc(struct.pack('<4sBBBBIIQ', b'OSR%d' % ver, ver, 1 if meta else 0,
                               digest[0], digest[1], 8 * M, len(blocks), orig)) + seed + table
    chain, stat = 0, len(table)
    for size, head, lits, st in blocks:
        crc = crc32c(head + lits)
        out += struct.pack('<IIII', len(lits), size, st, crc) + head + lits
        chain = crc32c(struct.pack('<I', crc), chain)
        stat += st
    off = len(out) if meta else 0
    return out + meta + with_crc(struct.pack('<4sIQQII', b'OSRF', len(blocks), stat, off,
                                             len(meta), chain))


def rec(skip, length, dist):
    return venc(skip) + venc(length) + venc(dist)


def v6(orig, blocks, **kw):
    return archive(6, orig, [(size, r, lits, len(r)) for size, r, lits in blocks], **kw)


def v7(orig, matches, blocks):
    cols = b''.join(venc(m[i]) for i in range(3) for m in matches)
    return archive(7, orig, [(size, b'', lits, 0) for size, lits in blocks],
                   table=with_crc(struct.pack('<Q', len(matches)) + cols))


def dup(chunks, unique):
    return with_crc(b'DUPR' + struct.pack('<IQQ', 1, len(chunks), unique) + b''.join(chunks))


def with_digest(hash_id, digest):
    # the digest is not part of statsize
    return archive(6, 5, [(5, digest, b'hello', 0)], digest=(hash_id, len(digest)),
                   seed=bytes(SEEDS.get(hash_id, 0)))


def cases():
    """name, archive, exit code of -d, of --verify, of the library, message"""
    x16 = b'x' * 16
    size, cover, exact = 'original size mismatch', 'not enough literal and match', 'do not add up'
    # original_size alone, a block with it, and records that do not reach it
    yield 'v6-orig', v6(3 * G, [(16, b'', x16)]), 4, 4, 1, size
    yield 'v7-orig', v7(3 * G, [], [(16, x16)]), 4, 4, 1, size
    yield 'v6-orig-2^60', v6(1 << 60, [(16, b'', x16)]), 4, 4, 1, size
    yield 'v7-orig-2^60', v7(1 << 60, [], [(16, x16)]), 4, 4, 1, size
    yield 'v6-block', v6(3 * G, [(3 * G, b'', x16)]), 4, 0, 1, cover
    yield 'v6-block-records', v6(3 * G, [(3 * G, rec(0, 5, 1), x16)]), 4, 0, 1, cover
    yield 'v7-block', v7(3 * G, [], [(3 * G, x16)]), 4, 0, 1, exact
    yield 'v7-block-matches', v7(3 * G, [(1, 5, 1)], [(3 * G, x16)]), 4, 0, 1, exact
    yield 'v6-block-over-orig', v6(16, [(3 * G, b'', x16)]), 4, 4, 1, 'past the original data'
    yield 'v6-literals-over-block', v6(8, [(8, b'', x16)]), 4, 0, 1, 'more literals than bytes'
    yield ('v6-dup-chunk', v6(16, [(16, b'', x16)], meta=dup([b'\0' + struct.pack('<I', 3 * G)], 1)),
           4, 0, 1, 'dup unique chunks')
    # overlapping matches: a few are taken, a pile is not
    full = rec(0, 64 * M - 1, 1)
    over = 'the matches overlap too much'
    yield 'v6-overlap-4', v6(64 * M, [(64 * M, full * 4, b'x')]), 0, 0, 0, ''
    yield 'v6-overlap-2000', v6(64 * M, [(64 * M, full * 2000, b'x')]), 4, 0, 1, over
    many = b''.join(rec(0, 2 * M - 2 - i, 1 + i) for i in range(20000))
    yield 'v6-overlap-cross', v6(2 * M, [(M, many, b'x'), (M, b'', b'')]), 4, 0, 1, over
    # tiny blocks: with many matches waiting, and with a window that moves
    n = 10000
    far = b''.join(rec(0, 1, M - n + i) for i in range(n))
    yield ('v6-tiny-blocks', v6(M, [(1, far, b'x')] +
                                [(1, rec(0, 1, M - 4 * n), b'x')] * (2 * n) +
                                [(M - 2 * n - 1, b'', b'y' * (M - 5 * n - 1))]), 0, 0, 0, '')
    n, w = 4000, 32 * M
    move = rec(0, w - 1, 1) + rec(1, 1, w) * (n - 1)
    yield ('v6-moving-window', v6(w + n, [(w, move, b'x'), (1, b'', b'x')] +
                                  [(1, b'', b'')] * (n - 1)), 0, 0, 0, '')
    # digest types of the spec that are not implemented
    text = 'digest type not supported: '
    for i, name, d in ((0, 'MD5', hashlib.md5(b'hello').digest()),
                       (2, 'SHA-1', hashlib.sha1(b'hello').digest()),
                       (3, 'SHA-512', hashlib.sha512(b'hello').digest()),
                       (5, 'SipHash', bytes(8))):
        yield 'v6-' + name, with_digest(i, d), 4, 4, 7, text + name
    # later formats: whatever follows the magic
    newer = 'written by a newer OSREP (format v%d)'
    for v in (8, 9):
        yield 'v%d' % v, b'OSR%d' % v + v7(5, [], [(5, b'hello')])[4:], 4, 4, 5, newer % v
    yield 'v8-short', b'OSR8\x08', 4, 4, 5, newer % 8
    later = bytearray(v7(5, [], [(5, b'hello')]))
    later[4] = 8
    yield 'v7-version-8', bytes(later), 4, 4, 5, 'unsupported version 8'
    yield 'OSR5', b'OSR5' + bytes(96), 4, 4, 1, 'bad magic'


def main():
    osrep, lib, work = sys.argv[1:4]
    path, out = os.path.join(work, 'h.osr'), os.path.join(work, 'h.out')
    bad = n = 0
    for name, data, *codes, text in cases():
        open(path, 'wb').write(data)
        n += 1
        for what, cmd, want in (('-d', [osrep, '-d', path, out], codes[0]),
                                ('--verify', [osrep, '--verify', path], codes[1]),
                                ('library', [lib, path, out], codes[2])):
            rc, err, cpu, rss = run(cmd)
            why = []
            if rc != want:
                why.append(f'exit {rc}, expected {want}')
            # --verify does not decode: it has its own words for the sizes
            if want and text not in err and (what != '--verify' or codes[2] != 1):
                why.append('message')
            if cpu > MAX_CPU:
                why.append(f'{cpu:.1f} s of CPU')
            if rss > MAX_RSS:
                why.append(f'{rss >> 20} MiB of memory')
            if why:
                bad += 1
                print(f'{name} ({len(data)} bytes) {what}: {", ".join(why)}: {err[:160]}')
        if os.path.exists(out):
            os.remove(out)
    print(f'{n} archives, {bad} failures')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
