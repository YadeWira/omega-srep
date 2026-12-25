# fixtures/v8/draft-1.1 has archives of the draft of 1.1.x, without the limits
# v8_fixtures.py make OSREP CORPUS_DIR        writes tests/fixtures/v8
# v8_fixtures.py check CORPUS_DIR OSREP...     every archive decodes to its
#   input, with each OSREP and with osr_decoder.py
import hashlib
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FX = HERE + '/fixtures/v8'
sys.path.insert(0, HERE)
import osr_decoder

CASES = [
    ('empty-m7', 'empty.bin', '-m7'),
    ('text-m7', 'text.bin', '-m7'),
    ('tiny-m7-l32', 'tiny.bin', '-m7 -l32'),
    ('zeros-m7-hashnone', 'zeros.bin', '-m7 -hash-'),
    ('nversions-m7', 'nversions.bin', '-m7'),
    ('nversions-m7-l32-a1-b5000b', 'nversions.bin', '-m7 -l32 --align=1 -b5000b'),
]


def read(name):
    with open(name, 'rb') as f:
        return f.read()


if sys.argv[1] == 'make':
    exe, corpus = sys.argv[2:4]
    with open(FX + '/manifest.tsv', 'w') as m:
        for name, inp, args in CASES:
            out = FX + '/' + name + '.osr'
            subprocess.run([exe, *args.split(), '--seed=7', corpus + '/' + inp, out],
                           check=True)
            m.write('\t'.join((hashlib.sha256(read(out)).hexdigest(), name, inp, args)) + '\n')
            print(name, os.path.getsize(out))
else:
    corpus, exes = sys.argv[2], sys.argv[3:]
    n = 0
    for d, line in [(d, l) for d in (FX, FX + '/draft-1.1')
                    for l in open(d + '/manifest.tsv')]:
        sha, name, inp, args = line.rstrip('\n').split('\t')
        path = d + '/' + name + '.osr'
        a, want = read(path), read(corpus + '/' + inp)
        assert hashlib.sha256(a).hexdigest() == sha, name + ': sha256'
        for e in exes:
            subprocess.run([e, '--verify', path], check=True, stdout=subprocess.DEVNULL)
            r = subprocess.run([e, '-d', path, '-'], check=True, stdout=subprocess.PIPE)
            assert r.stdout == want, (name, e)
        assert osr_decoder.decode(a) == want, name + ': osr_decoder'
        assert (osr_decoder.Archive(a).limits is None) == (d != FX), name
        n += 1
    assert n == 2 * len(CASES), n
    print(n, 'pinned archives ok')
