#!/usr/bin/env python3
"""The rules of spec/format-v6.md that OSREP's encoder never needs: matches
with overlapping destinations, and all-literal blocks with records.

usage: v6_rules.py OSREP LIB_PROGRAM WORK_DIR [cases [seed]]

Random small archives, decoded by a reader written from the spec (below), by
`osrep -d` and by the library (tests/fuzz_v6_lib.c).  Each case is decoded
alone, where every match stays in its block, and followed by a block that its
last match fills: the two decoding paths have to give the same bytes.
"""
import os
import random
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hostile import rec, v6  # noqa: E402


def decode(size, matches, lits):
    """spec 2.7: the byte p comes from the match with the highest destination
    that covers it, the last record among equals; out[p - distance]"""
    out, lit = bytearray(), iter(lits)
    for p in range(size):
        best = None
        for s, n, d in matches:
            if d <= p < d + n and (best is None or d >= best[1]):
                best = (s, d)
        out.append(out[p - (best[1] - best[0])] if best else next(lit))
    assert next(lit, None) is None
    return bytes(out)


def records(matches, start=0):
    out, at = b'', start
    for s, n, d in matches:
        out += rec(s - at, n, d - s)
        at = s
    return out


def case(r):
    while True:
        size = r.randrange(8, 60)
        ms = []
        for _ in range(r.randrange(2, 6)):
            s = r.randrange(size - 2)
            d = r.randrange(s + 1, size - 1)
            if ms and r.random() < 0.3 and s < ms[0][2]:
                d = ms[0][2]
            ms.append((s, r.randrange(1, min(size - d, 20) + 1), d))
        ms.sort(key=lambda m: m[0])
        if sum(m[1] for m in ms) < 4 * size:
            break
    covered = set(p for s, n, d in ms for p in range(d, d + n))
    lits = bytes(r.randrange(256) for _ in range(size - len(covered)))
    return size, ms, lits, sum(m[1] for m in ms) > len(covered)


def main():
    osrep, lib, work = sys.argv[1:4]
    count = int(sys.argv[4]) if len(sys.argv) > 4 else 400
    r = random.Random(int(sys.argv[5]) if len(sys.argv) > 5 else 1)
    path = os.path.join(work, 'rules%d.osr' % os.getpid())
    out = path + '.out'
    bad = overlaps = 0

    def check(name, archive, want):
        nonlocal bad
        open(path, 'wb').write(archive)
        for what, cmd in (('-d', [osrep, '-d', path, out]), ('library', [lib, path, out])):
            if os.path.exists(out):
                os.remove(out)
            rc = subprocess.run(cmd, capture_output=True).returncode
            got = open(out, 'rb').read() if rc == 0 else None
            if got != want:
                bad += 1
                if bad <= 5:
                    print(f'{name} {what}: exit {rc}, {got} instead of {want}')

    for i in range(count):
        size, ms, lits, over = case(r)
        overlaps += over
        check(f'{i} one block {ms}', v6(size, [(size, records(ms), lits)]),
              decode(size, ms, lits))
        more = ms + [(size - 1, 1, size)]
        check(f'{i} two blocks {ms}',
              v6(size + 1, [(size, records(more), lits), (1, b'', b'')]),
              decode(size + 1, more, lits))
        # all literal, with records that fill the next block
        text = bytes(r.randrange(256) for _ in range(size))
        n = r.randrange(1, size + 1)
        feed = [(size - n, n, size)]
        check(f'{i} literal block with records', v6(size + n, [(size, records(feed), text), (n, b'', b'')]),
              text + text[size - n:])
    for p in (path, out):
        if os.path.exists(p):
            os.remove(p)
    print(f'{count} cases ({overlaps} with overlaps), {bad} failures')
    return 1 if bad or not overlaps else 0


if __name__ == '__main__':
    sys.exit(main())
