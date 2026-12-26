"""--max-distance on random inputs with repeats, near ones too: the distances
in the archive, the round trip, and the same bytes from every OSREP given.
  max_distance.py DIR OSREP...     (osr_decoder.py reads the archives)"""
import os
import random
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import osr_decoder

MODES = ('-m6 -l32 --align=1', '-m6 -l64 -c7', '-m6 --for=xz --window=64kb',
         '-m6 --for=zpaq', '-m6', '-m7', '-m7 -l32 -t3 -b70000b')

R = random.Random(1)
f, exes = sys.argv[1] + '/distance', sys.argv[2:]
limited = 0
for case in range(12):
    d = bytearray(R.randbytes(R.choice([3000, 40000, 200000])))
    for _ in range(R.randint(1, 6)):
        d += R.choice([b'', b'', bytes(R.randint(1, 3000)),
                       R.randbytes(R.randint(1, 60000))])
        a = R.randrange(len(d))
        c = bytearray(d[a:a + R.randint(100, 200000)])
        for _ in range(R.choice([0, 0, 3, len(c) // 300])):
            c[R.randrange(len(c))] = R.randrange(256)
        d += c
    open(f, 'wb').write(d)
    for mode in MODES:
        limit = R.choice([1, 50, 5000, 65536, len(d) // 2, len(d)])
        out = []
        for exe in exes:
            for more in ([], ['--max-distance=%db' % limit]):
                subprocess.run([exe, *mode.split(), *more, f, f + '.osr'], check=True)
                out.append(open(f + '.osr', 'rb').read())
        assert out[:2] * len(exes) == out, (case, mode, limit, 'other bytes')
        far = max([m[2] for m in osr_decoder.Archive(out[1]).matches], default=0)
        assert far <= limit, (case, mode, limit, far)
        assert osr_decoder.decode(out[1]) == d, (case, mode, limit)
        if limit >= len(d):
            assert out[0] == out[1], (case, mode, 'a limit that does not limit')
        limited += out[0] != out[1]
assert limited > 20, limited
