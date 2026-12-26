#!/bin/bash
# Format v8 (-m7): round trips on random inputs with near repeats, a build
# with range checks against the normal one with tiny buffers and threads; and
# archives that the encoder never writes, against a decoder written from the
# specification alone (osr_decoder.py).
#   tests/v8_near.sh [cases per process, default 40]
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd); cd "$ROOT"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
mkdir -p "$W"/{o,n,c,r,fx}
for f in osrep_cdc osrep_match osrep_lr osrep_vhash_nh osrep_crc_native; do
  gcc -O3 -fno-builtin -fno-stack-protector -c "src/c/$f.c" -o "$W/o/$f.o" || exit 1
done
fpc -Mobjfpc -O2 -Sh -Fusrc/pascal -Fo"$W/o" -FU"$W/n" -FE"$W/n" src/pascal/osrep.lpr > "$W/n.log" 2>&1 || { tail "$W/n.log"; exit 1; }
fpc -Mobjfpc -O2 -Sh -Cr -Co -Ci -gl -Fusrc/pascal -Fo"$W/o" -FU"$W/c" -FE"$W/c" src/pascal/osrep.lpr > "$W/c.log" 2>&1 || { tail "$W/c.log"; exit 1; }
for s in 1 2 3 4 5 6 7 8; do echo $s; done |
  xargs -P8 -I{} python3 tests/v8_roundtrip.py {} "${1:-40}" "$W/c/osrep" "$W/n/osrep" "$W" || { echo FAIL; exit 1; }
echo "== progress and cancel hooks, with 1 and 4 threads =="
fpc -Mobjfpc -O1 -Sh -Co -Cr -Fusrc/pascal -Fo"$W/o" -FU"$W/c" -FE"$W/c" tests/v8_hooks.lpr > "$W/k.log" 2>&1 || { tail "$W/k.log"; exit 1; }
python3 - "$W/k" <<'PY'
import random, sys
R = random.Random(9); b = R.randbytes(4000000); o = bytearray(b)
for v in range(3):
    c = bytearray(b)
    for _ in range(9000):
        p = R.randrange(len(c) - 9); c[p:p + 4] = R.randbytes(4)
    o += c
open(sys.argv[1], 'wb').write(o)
PY
for t in 1 4; do "$W/c/v8_hooks" "$W/k" $t || { echo FAIL; exit 1; }; done
echo "== archives made by hand =="
python3 tests/v8_cases.py "$W/c/osrep" "$W/n/osrep" "$W/h" > "$W/h.log" || { grep BAD "$W/h.log"; echo FAIL; exit 1; }
tail -1 "$W/h.log"
for s in 1 2 3 4 5 6 7 8; do echo $s; done |
  xargs -P8 -I{} python3 tests/v8_cases.py "$W/c/osrep" "$W/n/osrep" "$W/h{}" {} "${1:-40}" || { echo FAIL; exit 1; }
echo "== the encoder's archives with that decoder =="
python3 - "$W" <<'PY' || { echo FAIL; exit 1; }
import random, subprocess, sys
w = sys.argv[1]; sys.path.insert(0, 'tests')
import osr_decoder
R = random.Random(3); base = R.randbytes(60000); d = base
for v in range(3):
    b = bytearray(base)
    for _ in range(120):
        p = R.randrange(len(b) - 4); b[p:p + 4] = R.randbytes(4)
    d += bytes(b) + R.randbytes(R.randint(1, 99))
open(w + '/e', 'wb').write(d)
for o in ([], ['-b64kb'], ['-b5000b', '-l64', '--align=1'], ['-hash-', '-l32']):
    subprocess.run([w + '/n/osrep', '-m7', *o, w + '/e', w + '/e.osr'], check=True)
    a = open(w + '/e.osr', 'rb').read()
    assert osr_decoder.decode(a) == d, o
    assert len(a) < len(d) * .5, (o, len(a))
# nearly equal records: up to 1.3.1 the repeats under 512 bytes were dropped
# and more than half of this input ended as literals
R = random.Random(5); rec = R.randbytes(700); d = bytearray()
while len(d) < 6000000:
    r = bytearray(rec); r[R.randrange(700)] = R.randrange(256); d += r
open(w + '/e', 'wb').write(d)
subprocess.run([w + '/n/osrep', '-m7', w + '/e', w + '/e.osr'], check=True)
a = open(w + '/e.osr', 'rb').read()
assert osr_decoder.decode(a) == d
assert len(a) < len(d) * .25, ('records', len(a))
PY
echo "== pinned archives, and the build without C =="
bash tests/gen_corpus.sh "$W/fx" > "$W/g.log" 2>&1 || { tail "$W/g.log"; echo FAIL; exit 1; }
python3 tests/fixtures/v8/inputs.py "$W/fx" || { echo FAIL; exit 1; }
fpc -Mobjfpc -O2 -Sh -dOSREP_NO_NATIVE -Fusrc/pascal -FU"$W/r" -FE"$W/r" src/pascal/osrep.lpr > "$W/r.log" 2>&1 || { tail "$W/r.log"; exit 1; }
python3 tests/v8_fixtures.py check "$W/fx" "$W/c/osrep" "$W/r/osrep" || { echo FAIL; exit 1; }
n=0
for v in 7 8; do
  while read -r sha f; do
    for e in c r; do
      "$W/$e/osrep" -d "tests/fixtures/v$v/$f" - > "$W/out" && echo "$sha  $W/out" | sha256sum -c --quiet || { echo "FAIL: $f"; exit 1; }
    done
    n=$((n + 1))
  done < "tests/fixtures/v$v/outputs.sha256"
done
[ "$n" = 13 ] || { echo "FAIL: $n outputs"; exit 1; }
echo "v8_near: OK"
