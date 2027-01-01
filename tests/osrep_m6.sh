#!/usr/bin/env bash
# The embeddable -m6 API (src/pascal/osrep_m6.pas): its built-in checks
# (tests/osrep_m6_test.lpr) with the native and the reference build, and
# the same streams as the CLI both ways: the API writes byte for byte what
# `osrep -m6` writes, decodes the CLI's streams, and the CLI decodes its.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/osrep-m6api.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

CC=${CC:-cc}
CORPUS="$TMP/corpus"
NAT="$TMP/native"
REF="$TMP/reference"
mkdir -p "$CORPUS" "$NAT/u" "$REF/u" "$TMP/w"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "== corpus =="
bash "$ROOT/tests/gen_corpus.sh" "$CORPUS" >"$TMP/corpus.log" 2>&1 || {
  cat "$TMP/corpus.log"
  fail "gen_corpus"
}
: > "$CORPUS/empty.bin"
python3 - "$CORPUS/text.bin" "$CORPUS/versions.bin" <<'EOF'
import sys
t = open(sys.argv[1], 'rb').read()[:300000]
out = bytearray()
for v in range(3):
    b = bytearray(t)
    for k in range(20):
        p = (k * 7919 + v * 104729) % (len(b) - 8)
        b[p:p + 4] = b'v%03d' % v
    out += b
open(sys.argv[2], 'wb').write(bytes(out))
EOF

echo "== builds =="
for f in osrep_cdc osrep_match osrep_lr osrep_vhash_nh osrep_crc_native; do
  $CC -O2 -fPIC -fno-builtin -fno-stack-protector \
    -c "$ROOT/src/c/$f.c" -o "$NAT/$f.o" || fail "cc $f"
done
for p in "$ROOT/src/pascal/osrep.lpr" "$ROOT/tests/osrep_m6_test.lpr"; do
  fpc -Mobjfpc -O2 -Sh -Fu"$ROOT/src/pascal" -Fo"$NAT" \
    -FU"$NAT/u" -FE"$NAT" "$p" >"$TMP/native.log" 2>&1 || {
    cat "$TMP/native.log"
    fail "native fpc $p"
  }
  fpc -Mobjfpc -O2 -Sh -dOSREP_NO_NATIVE -Fu"$ROOT/src/pascal" \
    -FU"$REF/u" -FE"$REF" "$p" >"$TMP/ref.log" 2>&1 || {
    cat "$TMP/ref.log"
    fail "reference fpc $p"
  }
done

echo "== built-in checks: native, reference, and with overflow, range and stack checks (-Co -Cr -Ct -CR) =="
CHK="$TMP/checked"
RCK="$TMP/refchecked"
mkdir -p "$CHK/u" "$RCK/u"
fpc -Mobjfpc -O1 -Sh -Co -Cr -Ct -CR -Fu"$ROOT/src/pascal" -Fo"$NAT" \
  -FU"$CHK/u" -FE"$CHK" "$ROOT/tests/osrep_m6_test.lpr" >"$TMP/chk.log" 2>&1 || {
  cat "$TMP/chk.log"
  fail "checked fpc"
}
fpc -Mobjfpc -O1 -Sh -Co -Cr -Ct -CR -dOSREP_NO_NATIVE -Fu"$ROOT/src/pascal" \
  -FU"$RCK/u" -FE"$RCK" "$ROOT/tests/osrep_m6_test.lpr" >"$TMP/rck.log" 2>&1 || {
  cat "$TMP/rck.log"
  fail "checked reference fpc"
}
pids=()
for b in "$NAT" "$REF" "$CHK" "$RCK"; do
  "$b/osrep_m6_test" self & pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || fail "built-in checks"; done

echo "== the API and the CLI write the same streams =="
n=0
for f in "$CORPUS"/*; do
  name=$(basename "$f")
  # minlen align block digest
  for opts in "512 16 8388608 0" "64 1 65536 0" "32 1 65536 1" "128 32 1048576 0"; do
    set -- $opts
    cli=(-m6 "-l$1" "--align=$2" "-b$3b")
    [ "$4" = 0 ] && cli+=(-hash-)
    w="$TMP/w/$name.$1.$2.$3.$4"
    "$NAT/osrep" "${cli[@]}" "$f" "$w.cli" >/dev/null 2>&1 || fail "cli $name $opts"
    "$NAT/osrep_m6_test" enc "$f" "$w.api" "$@" || fail "api $name $opts"
    cmp -s "$w.cli" "$w.api" || fail "api != cli: $name $opts"
    "$REF/osrep_m6_test" enc "$f" "$w.ref" "$@" || fail "ref api $name $opts"
    cmp -s "$w.cli" "$w.ref" || fail "reference api != cli: $name $opts"
    "$NAT/osrep_m6_test" dec "$w.cli" "$w.out" || fail "api decodes cli: $name $opts"
    cmp -s "$f" "$w.out" || fail "api decode of cli: $name $opts"
    "$REF/osrep_m6_test" dec "$w.cli" "$w.out" || fail "ref decodes cli: $name $opts"
    cmp -s "$f" "$w.out" || fail "reference decode of cli: $name $opts"
    "$NAT/osrep" -d "$w.api" "$w.out2" >/dev/null 2>&1 || fail "cli decodes api: $name $opts"
    cmp -s "$f" "$w.out2" || fail "cli decode of api: $name $opts"
    rm -f "$w".*
    n=$((n + 1))
  done
done
echo "  $n cases"

echo "== -m7: the API and the CLI write the same streams =="
python3 - "$TMP/w/near.bin" <<'PY'
import random, sys
r = random.Random(8); a = r.randbytes(700000); out = bytearray(a)
for v in range(3):
    b = bytearray(a)
    for k in range(2500):
        p = r.randrange(len(b) - 4); b[p:p + 4] = r.randbytes(4)
    out += b
open(sys.argv[1], 'wb').write(out)
PY
for f in "$CORPUS"/* "$TMP/w/near.bin"; do
  name=$(basename "$f")
  for opts in "128 16 33554432 0 1" "64 1 65536 1 1" "32 1 1048576 0 3"; do
    # shellcheck disable=SC2086
    set -- $opts
    cli=(-m7 "-l$1" "--align=$2" "-b$3b"); [ "$4" = 0 ] && cli+=(-hash-)
    "$NAT/osrep" "${cli[@]}" "$f" "$TMP/w/7.cli" || fail "cli -m7 $name $opts"
    for b in "$NAT" "$REF"; do
      "$b/osrep_m6_test" enc7 "$f" "$TMP/w/7.api" "$@" > /dev/null || fail "api -m7 $name $opts"
      cmp -s "$TMP/w/7.cli" "$TMP/w/7.api" || fail "-m7: api != cli: $name $opts"
      "$b/osrep_m6_test" dec "$TMP/w/7.cli" "$TMP/w/7.out" || fail "api decodes -m7: $name"
      cmp -s "$f" "$TMP/w/7.out" || fail "api decode of -m7: $name $opts"
    done
  done
done
rm -f "$TMP"/w/7.* "$TMP/w/near.bin"

echo "== OsrepM6ParamsFor == the CLI's --for =="
for f in "$CORPUS"/*; do
  name=$(basename "$f")
  for o in "1 65536 1:--for=xz --window=64kb" "1 0 2:--for=xz" \
           "2 1048576 4:--for=zstd --window=1mb" "3 0 1:--for=zpaq"; do
    # shellcheck disable=SC2086
    "$NAT/osrep" ${o#*:} -hash- "$f" "$TMP/w/f.cli" || fail "cli ${o#*:} $name"
    for b in "$NAT" "$REF"; do
      # shellcheck disable=SC2086
      "$b/osrep_m6_test" for "$f" "$TMP/w/f.api" ${o%%:*} >/dev/null || fail "api ${o#*:} $name"
      cmp -s "$TMP/w/f.cli" "$TMP/w/f.api" || fail "ParamsFor != ${o#*:}: $name"
    done
  done
done

echo "== threads =="
# 48 MB, so the search lasts long enough to count its threads
python3 - "$TMP/w/big.bin" <<'EOF'
import random, sys
r = random.Random(5)
base = r.getrandbits(8 * (12 << 20)).to_bytes(12 << 20, 'little')
with open(sys.argv[1], 'wb') as f:
    for v in range(4):
        b = bytearray(base)
        for k in range(3000):
            b[r.randrange(len(b))] = v
        f.write(b)
EOF
"$NAT/osrep_m6_test" enc "$TMP/w/big.bin" "$TMP/w/t1" 64 1 8388608 0 1 || fail "1 thread"
for t in 0 2 4; do
  "$NAT/osrep_m6_test" enc "$TMP/w/big.bin" "$TMP/w/t" 64 1 8388608 0 $t || fail "$t threads"
  cmp -s "$TMP/w/t1" "$TMP/w/t" || fail "$t threads: other bytes"
done
# the budget is what really runs: the caller plus N
if [ -r /proc/self/status ]; then
  for t in 1:1 2:3 4:5; do
    "$NAT/osrep_m6_test" enc "$TMP/w/big.bin" "$TMP/w/t" 64 1 8388608 0 "${t%:*}" &
    pid=$!; max=0
    while n=$(awk '/^Threads:/{print $2}' "/proc/$pid/status" 2>/dev/null) && [ -n "$n" ]; do
      if [ "$n" -gt "$max" ]; then max=$n; fi
      sleep 0.01
    done
    wait $pid || fail "threads ${t%:*}"
    [ "$max" -eq "${t#*:}" ] || fail "Threads=${t%:*}: $max threads, expected ${t#*:}"
  done
fi
# a Unix program without cthreads: any budget runs on the calling thread
mkdir -p "$TMP/nothr/u"
fpc -Mobjfpc -O2 -Sh -dNO_CTHREADS -Fu"$ROOT/src/pascal" -Fo"$NAT" \
  -FU"$TMP/nothr/u" -FE"$TMP/nothr" "$ROOT/tests/osrep_m6_test.lpr" \
  >"$TMP/nothr.log" 2>&1 || { cat "$TMP/nothr.log"; fail "fpc without cthreads"; }
for t in 0 4; do
  "$TMP/nothr/osrep_m6_test" enc "$TMP/w/big.bin" "$TMP/w/t" 64 1 8388608 0 $t \
    || fail "no cthreads, Threads=$t"
  cmp -s "$TMP/w/t1" "$TMP/w/t" || fail "no cthreads: other bytes"
done
rm -f "$TMP/w/big.bin" "$TMP/w/t1" "$TMP/w/t"

echo "== a v6 stream is refused =="
"$NAT/osrep" -m3 "$CORPUS/text.bin" "$TMP/w/v6.osr" >/dev/null 2>&1 || fail "v6 encode"
"$NAT/osrep_m6_test" reject "$TMP/w/v6.osr" || fail "v6 accepted"

echo "osrep_m6: all checks passed"
