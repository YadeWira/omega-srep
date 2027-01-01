#!/usr/bin/env bash
# The embeddable -m0 to -m5 API (src/pascal/osrep_v6.pas): its built-in checks
# (tests/osrep_v6_test.lpr) with the native build, the reference one and both
# with run-time checks, and the same streams as the command line both ways.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/osrep-v6api.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
CC=${CC:-cc}
NAT="$TMP/native" REF="$TMP/reference" CHK="$TMP/checked" RCK="$TMP/refchecked" CORPUS="$TMP/corpus"
mkdir -p "$NAT/u" "$REF/u" "$CHK/u" "$RCK/u" "$CORPUS"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

bash "$ROOT/tests/gen_corpus.sh" "$CORPUS" >"$TMP/corpus.log" 2>&1 || {
  cat "$TMP/corpus.log"
  fail "gen_corpus"
}
: > "$CORPUS/empty.bin"
# 40 MB with repeated parts: more than one slice of the chunk search, and a
# -dup body over 32 MB, which the command line restores from a temporary file
python3 - "$CORPUS/big.bin" <<'PY'
import random, sys
r = random.Random(3)
a = r.randbytes(34 << 20)
open(sys.argv[1], 'wb').write(a + a[5000001:9000000] + b'x' * 2000000)
PY

echo "== builds =="
for f in osrep_cdc osrep_match osrep_lr osrep_vhash_nh osrep_crc_native; do
  $CC -O2 -fPIC -fno-builtin -fno-stack-protector \
    -c "$ROOT/src/c/$f.c" -o "$NAT/$f.o" || fail "cc $f"
done
build() { # build <dir> <source> <flags>
  local d=$1 p=$2
  shift 2
  fpc -Mobjfpc -Sh "$@" -Fu"$ROOT/src/pascal" -Fo"$NAT" -FU"$d/u" -FE"$d" \
    "$p" >"$d/log" 2>&1 || { cat "$d/log"; fail "fpc $p $*"; }
}
T="$ROOT/tests/osrep_v6_test.lpr"
{ build "$NAT" "$ROOT/src/pascal/osrep.lpr" -O2 && build "$NAT" "$T" -O2; } & a=$!
build "$REF" "$T" -O2 -dOSREP_NO_NATIVE & b=$!
build "$CHK" "$T" -O1 -Co -Cr -Ct -CR & c=$!
# the Pascal hashes are only in this one (-m3 to -m5 failed here up to 1.3.2)
build "$RCK" "$T" -O1 -Co -Cr -Ct -CR -dOSREP_NO_NATIVE & e=$!
for p in $a $b $c $e; do wait "$p" || fail "builds"; done

echo "== built-in checks: native, reference, and with overflow, range and stack checks =="
pids=()
for b in "$NAT" "$REF" "$CHK" "$RCK"; do
  "$b/osrep_v6_test" self & pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || fail "built-in checks"; done

echo "== the API and the command line write the same streams =="
one() { # one <file>
  local f=$1 name w opts cli n=0 b
  name=$(basename "$f")
  w="$TMP/w.$name"
  # method dup digest minlen block depth stride threads seed
  for opts in "0 0 1 4 8388608 16 1 1 0" "1 1 1 4 8388608 16 1 1 0" \
              "2 1 0 4 65536 16 1 1 0" "3 0 1 4 8388608 16 1 2 0" \
              "4 0 1 16 1048576 8 1 1 99" "5 0 0 32 65536 4 2 4 0" \
              "0 1 1 4 8388608 16 1 1 0" "3 1 1 8 1048576 16 1 1 7"; do
    # shellcheck disable=SC2086
    set -- $opts
    cli=("-m$1" "-l$4" "-b$5b" "-a$6" "-c$7" "--seed=$9")
    [ "$2" = 1 ] && cli+=(-dup)
    [ "$3" = 0 ] && cli+=(-hash-)
    "$NAT/osrep" "${cli[@]}" "$f" "$w.cli" >/dev/null 2>&1 || fail "cli $name $opts"
    for b in "$NAT" "$REF"; do
      # the reference search is slow: not on the large file
      [ "$b/$name" = "$REF/big.bin" ] && [ "$1" -ge 3 ] && continue
      "$b/osrep_v6_test" enc "$f" "$w.api" "$@" || fail "api $name $opts"
      cmp -s "$w.cli" "$w.api" || fail "api != cli: $name $opts"
      "$b/osrep_v6_test" dec "$w.cli" "$w.out" || fail "api decodes cli: $name $opts"
      cmp -s "$f" "$w.out" || fail "api decode of cli: $name $opts"
    done
    n=$((n + 1))
  done
  rm -f "$w".*
  echo "  $name: $n sets"
}
pids=()
for f in "$CORPUS"/*; do
  one "$f" & pids+=($!)
  if [ ${#pids[@]} -ge 4 ]; then
    for p in "${pids[@]}"; do wait "$p" || fail "streams"; done
    pids=()
  fi
done
for p in "${pids[@]}"; do wait "$p" || fail "streams"; done

echo "== the frozen v6 fixtures =="
n=0
while IFS= read -r f; do
  "$NAT/osrep" -d "$f" "$TMP/fx.cli" >/dev/null 2>&1 || continue
  "$NAT/osrep_v6_test" dec "$f" "$TMP/fx.api" || fail "fixture $f"
  cmp -s "$TMP/fx.cli" "$TMP/fx.api" || fail "fixture $f: other bytes"
  n=$((n + 1))
done < <(find "$ROOT/tests/fixtures/v6" -name '*.osr')
[ "$n" -gt 0 ] || fail "no fixtures"
echo "  $n fixtures"

echo "== the memory limit against the most the heap held =="
python3 - "$TMP" <<'PY'
import random, struct, sys
r = random.Random(9)
T = sys.argv[1]
w = [''.join(r.choices('abcdefghij', k=r.randint(2, 9))) for _ in range(3000)]
open(T + '/words', 'w').write(' '.join(r.choices(w, k=2000000)))
tab = []
for i in range(256):
    for _ in range(8):
        i = i >> 1 ^ (0x82F63B78 if i & 1 else 0)
    tab.append(i)
def crc(b):
    c = 0
    for x in b:
        c = tab[(c ^ x) & 255] ^ c >> 8
    return struct.pack('<I', c)
def vi(n):
    o = b''
    while n > 127:
        o += bytes([n & 127 | 128]); n >>= 7
    return o + bytes([n])
def v6(blocks):
    h = struct.pack('<IBBBBIIQ', 0x3652534F, 6, 0, 1, 0, 0, len(blocks), sum(b[0] for b in blocks))
    o, bc, st = h + crc(h), b'', 0
    for n, rec, lit in blocks:
        c = crc(rec + lit); bc += c; st += len(rec)
        o += struct.pack('<III', len(lit), n, len(rec)) + c + rec + lit
    f = struct.pack('<IIQQI', 0x4652534F, len(blocks), st, 0, 0) + crc(bc)
    return o + f + crc(f)
k = 400000                        # one-byte matches: the lists are the memory
rec = vi(0) + vi(1) + vi(k) + (vi(1) + vi(1) + vi(k)) * (k - 1)
lit = r.randbytes(k)
open(T + '/mem.local', 'wb').write(v6([(2 * k, rec, lit)]))
open(T + '/mem.cross', 'wb').write(v6([(k, rec, lit), (k, b'', b'')]))
PY
for m in "-m0" "-m1" "-m3" "-m3 -dup" "-m5 -b1mb"; do
  # shellcheck disable=SC2086
  "$NAT/osrep" $m "$TMP/words" "$TMP/mem.${m//[ -]/}" >/dev/null 2>&1 || fail "words $m"
done
for f in "$TMP"/mem.*; do
  ok=0 no=0
  for l in 1 2 4 7 10 13 16 20 25 32 50 90; do
    r=$("$NAT/osrep_v6_test" decs "$f" "$TMP/mem_out" $((l * 1000000))) || fail "${f##*/}: limit $l MB"
    if [ "${r% *}" = ok ]; then
      ok=$((ok + 1))
      [ "${r#* }" -le $((l * 1000000)) ] || fail "${f##*/}: limit of $l MB, used ${r#* } bytes"
    else
      no=$((no + 1))
    fi
  done
  [ $ok -gt 0 ] && [ $no -gt 0 ] || fail "${f##*/}: $ok accepted, $no refused"
  echo "  ${f##*/}: $ok limits held, $no refused"
done

echo "osrep_v6: all checks passed"
