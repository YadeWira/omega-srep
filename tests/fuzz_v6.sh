#!/usr/bin/env bash
# Fuzz the v6 decoder (format-v6.md), -dup metadata included, with
# structure-aware mutations: the CLI (-d, --verify) and libosrep on every
# case, on a build with range, stack and object checks (-Cr -Ct -CR; no -Co:
# the hashes wrap on purpose).  Memory and CPU time per case are limited, so
# a small archive that makes the decoder allocate gigabytes is a failure.
#   FUZZ_CASES (default 3000), FUZZ_SEED (default 1), FUZZ_KEEP=1
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/osrep-fuzz6.XXXXXX")"
KEEP=${FUZZ_KEEP:-}
trap '[ -n "$KEEP" ] || rm -rf "$TMP"' EXIT

CC=${CC:-cc}
CASES=${FUZZ_CASES:-3000}
SEED=${FUZZ_SEED:-1}
B="$TMP/build"
S="$TMP/seeds"
W="$TMP/work"
mkdir -p "$B/u" "$S" "$W"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "== checked build =="
for f in osrep_cdc osrep_match osrep_lr osrep_vhash_nh osrep_crc_native; do
  $CC -O1 -g -fPIC -fno-builtin -fno-stack-protector \
    -c "$ROOT/src/c/$f.c" -o "$B/$f.o" || fail "cc $f"
done
fpc -Mobjfpc -O1 -Sh -Cr -Ct -CR -gl -Fu"$ROOT/src/pascal" -Fo"$B" \
  -FU"$B/u" -FE"$B" "$ROOT/src/pascal/osrep.lpr" >"$TMP/fpc.log" 2>&1 || {
  cat "$TMP/fpc.log"
  fail "fpc"
}
FPC="fpc -Cr -Ct -CR -gl" bash "$ROOT/src/lib/build.sh" "$B/lib" >"$TMP/lib.log" 2>&1 || {
  cat "$TMP/lib.log"
  fail "libosrep"
}
$CC -O1 -I"$ROOT/include" "$ROOT/tests/fuzz_v6_lib.c" -L"$B/lib" -losrep \
  -Wl,-rpath,"$B/lib" -o "$B/fuzz_v6_lib" || fail "cc fuzz_v6_lib.c"

echo "== seeds =="
bash "$ROOT/tests/gen_corpus.sh" "$TMP/corpus" >"$TMP/corpus.log" 2>&1 || {
  cat "$TMP/corpus.log"
  fail "gen_corpus"
}
python3 - "$TMP/corpus/versions.bin" "$TMP/corpus/copies.bin" <<'PY'
# versions: 40 KB of pseudo-random words, three times with edits (matches
# with literals between them, inside and across blocks); copies: random
# 30 KB pieces that come back whole, for -dup
import random, sys
r = random.Random(7)
words = [''.join(r.choice('abcdefghij') for _ in range(r.randint(2, 9)))
         for _ in range(4000)]
t = bytearray(' '.join(r.choice(words) for _ in range(7000)).encode()[:40000])
out = bytearray()
for v in range(3):
    for k in range(40):
        p = r.randrange(len(t) - 8)
        t[p:p + r.randint(0, 6)] = b'v%03d' % (v * 100 + k)
    out += t
open(sys.argv[1], 'wb').write(bytes(out))
piece = [r.getrandbits(8 * 30000).to_bytes(30000, 'little') for _ in range(2)]
open(sys.argv[2], 'wb').write(piece[0] + piece[1] + piece[0] + piece[0] + piece[1] * 2)
PY
head -c 70000 "$TMP/corpus/mixed.bin" >"$TMP/corpus/mixed-s.bin"
head -c 300000 "$TMP/corpus/zeros.bin" >"$TMP/corpus/zeros-s.bin"
: >"$TMP/corpus/empty.bin"
seed() { # seed <name> <corpus file> <options...>
  local name=$1 in=$2
  shift 2
  cp "$TMP/corpus/$in.bin" "$S/$name"
  "$B/osrep" "$@" "$S/$name" "$S/$name.osr" || fail "seed $name"
}
for f in versions mixed-s tiny zeros-s empty; do
  seed "$f-m5" $f -m5 -l64 -b32kb
  seed "$f-m3" $f -m3 -l32 -hash- -b64kb
  seed "$f-dup" $f -dup -m4 -l64 -b32kb
  # matches that cross blocks, as Omega SREP writes them
  seed "$f-cross" $f -m6 -l32 --align=1 -b8kb
  python3 "$ROOT/tests/fuzz_v6.py" --cross "$S/$f-cross.osr" "$S/$f-cross.osr"
done
seed versions-m1 versions -m1
seed copies-m2 copies -m2
seed copies-dup copies -dup -m3 -hash-
# written by Omega SREP 3.0.0
for f in text-b1mb-m3 text-dup-m3; do
  cp "$ROOT/tests/fixtures/v6/$f.osr" "$S/$f.osr"
  cp "$TMP/corpus/text.bin" "$S/$f"
done

echo "== fuzz: $CASES cases, seed $SEED =="
ulimit -f 200000
python3 "$ROOT/tests/fuzz_v6.py" "$B/osrep" "$B/fuzz_v6_lib" "$S" "$W" \
  "$CASES" "$SEED" || {
  KEEP=1
  echo "failing cases kept in $W" >&2
  fail "fuzz"
}
echo "v6 fuzz: all checks passed"
