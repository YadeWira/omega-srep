#!/usr/bin/env bash
# libosrep L0 acceptance: build libosrep.so, build test_lib.c against
# include/osrep.h, run the self-tests and the corpus, then prove that the
# library's .osr is byte-for-byte the CLI's (default options and --seed=7)
# and that both read each other's archives and the pinned v6 fixtures.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/osrep-lib.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

LIB="$TMP/lib"
CORPUS="$TMP/corpus"
INPUTS="$TMP/inputs"
BUILD="$TMP/build"
UNITS="$TMP/units"
mkdir -p "$LIB" "$CORPUS" "$INPUTS" "$BUILD" "$UNITS"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "== building libosrep =="
bash "$ROOT/src/lib/build.sh" "$LIB" || fail "src/lib/build.sh"
SO="$LIB/libosrep.so"
[ -f "$SO" ] || fail "libosrep.so was not produced"
for sym in osrep_version osrep_options_default osrep_last_error \
           osrep_compress osrep_decompress osrep_free \
           osrep_compress_file osrep_decompress_file \
           osrep_api_version; do
  nm -D --defined-only "$SO" | awk '{print $3}' | grep -qx "$sym" || \
    fail "missing exported symbol: $sym"
done

echo "== building test_lib =="
cc -O2 -Wall -Wextra -pthread -I"$ROOT/include" "$ROOT/src/lib/test_lib.c" \
  -L"$LIB" -losrep -Wl,-rpath,"$LIB" -o "$TMP/test_lib" || fail "cc test_lib.c"

echo "== library self-tests =="
"$TMP/test_lib" | tee "$TMP/selftest.log"
grep -q ', 0 failures$' "$TMP/selftest.log" || fail "library self-tests"

echo "== corpus =="
bash "$ROOT/tests/gen_corpus.sh" "$CORPUS" >"$TMP/corpus.log" 2>&1 || {
  cat "$TMP/corpus.log"
  fail "tests/gen_corpus.sh"
}
"$TMP/test_lib" "$CORPUS"/text.bin "$CORPUS"/mixed.bin "$CORPUS"/zeros.bin \
  "$CORPUS"/random.bin "$CORPUS"/tiny.bin | tee "$TMP/corpus-test.log"
grep -q ', 0 failures$' "$TMP/corpus-test.log" || fail "library corpus round-trip"

echo "== building the CLI =="
CC=${CC:-cc}
$CC -O2 -fPIC -fno-builtin -fno-stack-protector \
  -c "$ROOT/src/c/osrep_cdc.c" -o "$BUILD/osrep_cdc.o" || fail "cc osrep_cdc.c"
$CC -O2 -fPIC -fno-builtin -fno-stack-protector \
  -c "$ROOT/src/c/osrep_match.c" -o "$BUILD/osrep_match.o" || fail "cc osrep_match.c"
$CC -O2 -fPIC -fno-builtin -fno-stack-protector \
  -c "$ROOT/src/c/osrep_lr.c" -o "$BUILD/osrep_lr.o" || fail "cc osrep_lr.c"
$CC -O2 -fPIC -fno-builtin -fno-stack-protector \
  -c "$ROOT/src/c/osrep_vhash_nh.c" -o "$BUILD/osrep_vhash_nh.o" || fail "cc osrep_vhash_nh.c"
$CC -O2 -fPIC -fno-builtin -fno-stack-protector \
  -c "$ROOT/src/c/osrep_crc_native.c" -o "$BUILD/osrep_crc_native.o" || fail "cc osrep_crc_native.c"
fpc -Mobjfpc -O2 -Sh -Fu"$ROOT/src/pascal" -Fo"$BUILD" -FU"$UNITS" -FE"$BUILD" \
  "$ROOT/src/pascal/osrep.lpr" >"$TMP/fpc.log" 2>&1 || {
  cat "$TMP/fpc.log"
  fail "fpc build"
}
CLI="$BUILD/osrep"
[ -x "$CLI" ] || fail "CLI binary was not produced"

echo "== library .osr == CLI .osr =="
for name in text mixed zeros random tiny; do
  f="$CORPUS/$name.bin"
  "$CLI" -m3 "$f" "$TMP/cli.osr" || fail "CLI encode $name"
  "$TMP/test_lib" --emit 0 "$f" "$TMP/lib.osr" || fail "library encode $name"
  cmp "$TMP/cli.osr" "$TMP/lib.osr" || fail "default .osr differs: $name"

  "$CLI" -m3 --seed=7 "$f" "$TMP/cli7.osr" || fail "CLI encode seed 7 $name"
  "$TMP/test_lib" --emit 7 "$f" "$TMP/lib7.osr" || fail "library encode seed 7 $name"
  cmp "$TMP/cli7.osr" "$TMP/lib7.osr" || fail "seed 7 .osr differs: $name"

  "$CLI" -d "$TMP/lib.osr" "$TMP/cli-back.bin" || fail "CLI decode library $name"
  cmp "$TMP/cli-back.bin" "$f" || fail "CLI decode of library archive: $name"
  "$TMP/test_lib" --decode "$TMP/cli.osr" "$TMP/lib-back.bin" || \
    fail "library decode CLI $name"
  cmp "$TMP/lib-back.bin" "$f" || fail "library decode of CLI archive: $name"
done

echo "== encoder options match the CLI =="
f="$CORPUS/mixed.bin"
"$CLI" -m3 -b1mb -l64 -c16 -a32 --seed=7 "$f" "$TMP/cli-opts.osr" || \
  fail "CLI encode with options"
"$TMP/test_lib" --emit-opt 7 1048576 64 32 16 "$f" "$TMP/lib-opts.osr" || \
  fail "library encode with options"
cmp "$TMP/cli-opts.osr" "$TMP/lib-opts.osr" || fail "option .osr differs"

echo "== method 6 == the CLI's -m6 (v7) =="
for name in text mixed zeros random tiny; do
  f="$CORPUS/$name.bin"
  for o in "0 0 1:-m6" "64 1 1:-m6 -l64 --align=1" "0 0 4:-m6 -t4"; do
    # shellcheck disable=SC2086
    "$CLI" ${o#*:} "$f" "$TMP/cli6.osr" || fail "CLI ${o#*:} $name"
    # shellcheck disable=SC2086
    "$TMP/test_lib" --emit-m6 ${o%%:*} "$f" "$TMP/lib6.osr" || \
      fail "library method 6 $name $o"
    cmp "$TMP/cli6.osr" "$TMP/lib6.osr" || fail "method 6 differs: $name $o"
    cmp "$TMP/cli6.osr" "$TMP/lib6.osr.file" || fail "method 6 file: $name $o"
  done
done

echo "== method 7 == the CLI's -m7 (v8), and read back =="
python3 - "$TMP/near.bin" <<'PY'
import random, sys
r = random.Random(6); a = r.randbytes(1500000); out = bytearray(a)
for v in range(2):
    b = bytearray(a)
    for k in range(500):
        p = r.randrange(len(b) - 4); b[p:p + 4] = r.randbytes(4)
    out += b
open(sys.argv[1], 'wb').write(out)
PY
for name in text mixed zeros random tiny near; do
  f="$CORPUS/$name.bin"; [ "$name" = near ] && f="$TMP/near.bin"
  for o in "0 0 1:-m7" "64 1 1:-m7 -l64 --align=1" "0 0 4:-m7 -t4"; do
    # shellcheck disable=SC2086
    "$CLI" ${o#*:} "$f" "$TMP/cli8.osr" || fail "CLI ${o#*:} $name"
    [ "$(head -c 4 "$TMP/cli8.osr")" = "OSR8" ] || fail "not v8: $name"
    # shellcheck disable=SC2086
    "$TMP/test_lib" --emit-m7 ${o%%:*} "$f" "$TMP/lib8.osr" || fail "library method 7 $name $o"
    cmp "$TMP/cli8.osr" "$TMP/lib8.osr" || fail "method 7 differs: $name $o"
    cmp "$TMP/cli8.osr" "$TMP/lib8.osr.file" || fail "method 7 file: $name $o"
    "$TMP/test_lib" --decode "$TMP/cli8.osr" "$TMP/lib8.bin" || fail "library decode v8 $name"
    cmp "$TMP/lib8.bin" "$f" || fail "library decode of v8: $name $o"
  done
done
[ "$(stat -c %s "$TMP/cli8.osr")" -lt 2000000 ] || fail "no near matches in near.bin"

echo "== backend == the CLI's --for =="
python3 - "$TMP/far.bin" <<'PY'
import random, sys
r = random.Random(5)
a = r.getrandbits(8 * (3 << 20)).to_bytes(3 << 20, 'little')
out = bytearray(a)
for k in range(40):
    p = r.randrange(len(a) - 700)
    out += a[p:p + r.randrange(20, 700)] + bytes([k])
open(sys.argv[1], 'wb').write(out)
PY
for name in text mixed zeros far; do
  f="$CORPUS/$name.bin"; [ "$name" = far ] && f="$TMP/far.bin"
  for o in "0 0 1:1 0:--for=xz" "0 0 1:1 1:--for=xz --window=1" \
           "40 2 4:2 2:--for=zstd --window=2 -l40 --align=2" "0 0 2:3 0:--for=zpaq"; do
    IFS=: read -r a b c <<<"$o"
    # shellcheck disable=SC2086
    "$CLI" $c "$f" "$TMP/cli6.osr" || fail "CLI $c $name"
    # shellcheck disable=SC2086
    "$TMP/test_lib" --emit-m6 $a "$f" "$TMP/lib6.osr" $b || fail "library $c $name"
    cmp "$TMP/cli6.osr" "$TMP/lib6.osr" || fail "backend differs: $name $c"
    "$CLI" -d "$TMP/lib6.osr" - | cmp - "$f" || fail "backend round trip: $name $c"
  done
done

echo "== max_distance_mb == --max-distance, methods 6 and 7 =="
python3 - "$TMP/dist.bin" <<'PY'
import random, sys
r = random.Random(4); a = r.randbytes(300000)
open(sys.argv[1], 'wb').write(a + a + r.randbytes(1500000) + a)
PY
for m in 6 7; do
  "$CLI" -m$m "$TMP/dist.bin" "$TMP/far.osr" || fail "-m$m"
  "$CLI" -m$m --max-distance=1 "$TMP/dist.bin" "$TMP/cli6.osr" || fail "-m$m --max-distance"
  "$TMP/test_lib" --emit-m$m 0 0 1 "$TMP/dist.bin" "$TMP/lib6.osr" 0 0 1 || fail "library max_distance_mb $m"
  cmp "$TMP/cli6.osr" "$TMP/lib6.osr" || fail "max_distance_mb differs: -m$m"
  "$CLI" -d "$TMP/lib6.osr" - | cmp - "$TMP/dist.bin" || fail "max_distance_mb round trip: -m$m"
  # one of the two repeats is too far
  python3 - "$TMP/far.osr" "$TMP/cli6.osr" <<'PY' || fail "sizes with --max-distance: -m$m"
import os, sys
a, b = map(os.path.getsize, sys.argv[1:])
sys.exit(not 290000 < b - a < 310000)
PY
done

echo "== the library reads v7 (-m6, the CLI default) =="
for name in text mixed zeros tiny; do
  f="$CORPUS/$name.bin"
  for opt in "" "-l64 --align=1 -b64kb" "-l32 -hash- -b64kb"; do
    # shellcheck disable=SC2086
    "$CLI" -m6 $opt "$f" "$TMP/cli7.osr" || fail "CLI -m6 $opt $name"
    [ "$(head -c 4 "$TMP/cli7.osr")" = "OSR7" ] || fail "not v7: $name $opt"
    "$TMP/test_lib" --decode "$TMP/cli7.osr" "$TMP/lib7-back.bin" || \
      fail "library decode v7 $name $opt"
    cmp "$TMP/lib7-back.bin" "$f" || fail "library decode of v7: $name $opt"
  done
done
"$CLI" "$CORPUS/text.bin" "$TMP/def7.osr" || fail "CLI default encode"
"$TMP/test_lib" --decode-limit "$TMP/def7.osr" 1048576 || \
  fail "max_output on a v7 archive"
python3 - "$ROOT/tests" "$TMP/def7.osr" "$TMP/bad7.osr" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from fuzz_v7 import Archive
d = open(sys.argv[2], 'rb').read()
a = Archive(d)
a.dist[0] += 1  # a valid table CRC, but the block digest no longer matches
open(sys.argv[3], 'wb').write(a.build())
PY
if "$TMP/test_lib" --decode "$TMP/bad7.osr" "$TMP/bad7.out" 2>/dev/null; then
  fail "library accepted a v7 archive with a wrong match"
fi

echo "== pinned v6 fixtures through the library =="
bash "$ROOT/tests/golden/inputs.sh" "$INPUTS" >"$TMP/inputs.log" 2>&1 || {
  cat "$TMP/inputs.log"
  fail "tests/golden/inputs.sh"
}
"$TMP/test_lib" --decode "$ROOT/tests/fixtures/v6/text-m3.osr" "$TMP/text.out" || \
  fail "library decode text-m3.osr"
cmp "$TMP/text.out" "$INPUTS/text.bin" || fail "text-m3.osr content"
"$TMP/test_lib" --decode "$ROOT/tests/fixtures/v6/text-dup-m3.osr" "$TMP/dup.out" || \
  fail "library decode text-dup-m3.osr"
cmp "$TMP/dup.out" "$INPUTS/text.bin" || fail "text-dup-m3.osr content"
"$TMP/test_lib" --decode-limit "$ROOT/tests/fixtures/v6/text-dup-m3.osr" 1048576 || \
  fail "max_output on the -dup final output"
"$TMP/test_lib" --decode "$ROOT/tests/fixtures/v6/empty-m3.osr" "$TMP/empty.out" || \
  fail "library decode empty-m3.osr"
[ ! -s "$TMP/empty.out" ] || fail "empty-m3.osr content"

echo "== an input that changes while it is read is an error =="
timeout -k 5 120 python3 - "$SO" "$TMP" <<'PY' || fail "changing input"
import ctypes, os, random, sys, threading, time
L, T = ctypes.CDLL(sys.argv[1]), sys.argv[2]
a = random.Random(1).randbytes(3000000)
for method in (1, 6):
    for change in (True, False):
        f, o = T + '/race.in', T + '/race.fifo'
        open(f, 'wb').write(a + a)
        os.utime(f, (1, 1))
        os.mkfifo(o)
        opt = (ctypes.c_int32 * 64)()
        L.osrep_options_default(opt)
        opt[1] = method
        rc = []
        t = threading.Thread(target=lambda: rc.append(
            L.osrep_compress_file(f.encode(), o.encode(), opt)))
        t.start()
        time.sleep(1)     # opening the output waits for its reader
        if change:
            with open(f, 'r+b') as h:
                h.seek(1000000)
                h.write(b'changed!')
        n = len(open(o, 'rb').read())
        t.join()
        os.unlink(o)
        if rc != [3 if change else 0] or n == 0:
            sys.exit('method %d, change %s: %s' % (method, change, rc))
PY

echo "libosrep: all checks passed"
