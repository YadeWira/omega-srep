#!/usr/bin/env bash
# Inputs over 2^32 bytes with -m6 and -m3, v6 blocks of 2^32 - 1, and around 2^31 bytes through the methods that hold the input in memory
# (-m1, -m2, -dup) and the in-memory library calls: up to 0.1.1 they wrote an
# empty or zero-filled archive with exit code 0.  Needs about 5 GB of disk in
# TMPDIR and 5 GB of memory; run it separately (about five minutes).
#   tests/big_2gib.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/osrep-2gib.XXXXXX")"
trap 'rm -rf "$T"' EXIT
CC=${CC:-cc}
fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$T/u"
for f in osrep_cdc osrep_match osrep_lr osrep_vhash_nh osrep_crc_native; do
  $CC -O2 -fPIC -fno-builtin -fno-stack-protector \
    -c "$ROOT/src/c/$f.c" -o "$T/$f.o" || fail "cc $f"
done
for p in src/pascal/osrep.lpr tests/big_2gib.lpr; do
  fpc -Mobjfpc -O2 -Sh -Fu"$ROOT/src/pascal" -Fo"$T" -FU"$T/u" -FE"$T" \
    "$ROOT/$p" >"$T/fpc.log" 2>&1 || { cat "$T/fpc.log"; fail "fpc $p"; }
done

python3 - "$T/in" <<'PY'
import random, sys
r = random.Random(3)
b = [r.getrandbits(8 << 20).to_bytes(1 << 20, 'little') for _ in range(24)]
with open(sys.argv[1], 'wb') as f:
    for i in range(2048):
        f.write(b[(i * 7 + i // 24) % 24])
    f.write(b'the tail past 2^31')
PY
for o in "-m1" "-m2" "-dup -m3"; do
  # shellcheck disable=SC2086
  "$T/osrep" $o "$T/in" "$T/a.osr" || fail "$o: encode"
  "$T/osrep" -d "$T/a.osr" - | cmp - "$T/in" || fail "$o: round trip"
  echo "  $o ok"
done
"$T/osrep" -m1 - "$T/b.osr" < "$T/in" || fail "-m1 stdin"
"$T/osrep" -m1 "$T/in" "$T/a.osr" && cmp "$T/a.osr" "$T/b.osr" || fail "-m1 stdin: other bytes"
rm -f "$T/a.osr" "$T/b.osr"
"$T/big_2gib" "$T/in" || fail "library calls in memory"

# over 2^32: the same blocks at the start and past 4 GiB, a hole between
python3 - "$T/in" <<'PY'
import os, sys
with open(sys.argv[1], 'r+b') as f:
    head = f.read(24 << 20)
    f.truncate(24 << 20)
    f.seek((4 << 30) + 12345)
    f.write(head + b'the tail past 2^32')
PY
for o in "-m6" "-m3"; do
  "$T/osrep" $o "$T/in" "$T/a.osr" || fail "$o over 4 GiB: encode"
  "$T/osrep" -d "$T/a.osr" - | cmp - "$T/in" || fail "$o over 4 GiB: round trip"
  echo "  $o over 4 GiB ok"
done
"$T/osrep" -m6 "$T/in" "$T/a.osr"
[ "$(wc -c < "$T/a.osr")" -lt 26000000 ] || fail "-m6: the repeat past 4 GiB was not found"
rm -f "$T/in" "$T/a.osr"

# v6 blocks of the largest size, 2^32 - 1 (format-v6.md 2.2), made by hand:
# one with a match, and one that the block before it fills
python3 - "$ROOT/tests" "$T" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from hostile import rec, v6
n = (1 << 32) - 1
open(sys.argv[2] + '/one.osr', 'wb').write(v6(n, [(n, rec(0, n - 2, 1), b'xy')]))
open(sys.argv[2] + '/two.osr', 'wb').write(v6(n + 1, [(1, rec(0, n - 1, 1), b'x'), (n, b'', b'y')]))
PY
xs() { python3 -c 'import sys
b = b"x" * (1 << 20)
for i in range(4095): sys.stdout.buffer.write(b)
sys.stdout.buffer.write(b[:(1 << 20) - 2 + int(sys.argv[1])] + b"y")' "$1"; }
for a in one:0 two:1; do
  "$T/osrep" -d "$T/${a%:*}.osr" - | cmp - <(xs "${a#*:}") || fail "4 GiB - 1 block (${a%:*})"
  echo "  4 GiB - 1 block (${a%:*}) ok"
done
echo "big_2gib: all checks passed"
