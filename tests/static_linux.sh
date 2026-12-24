#!/usr/bin/env bash
# Static Linux executables with the osrep units and -dOSREP_NO_THREADS: any
# thread count, -m6, -m3 and -v2, with the bytes of a normal build.  Without
# the define they end in an access violation from two threads up (FPC 3.2.2:
# cthreads loads the thread library with dlopen).
#   tests/static_linux.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/osrep-static.XXXXXX")"
trap 'rm -rf "$T"' EXIT
CC=${CC:-cc}
fail() { echo "FAIL: $*" >&2; exit 1; }

A="$($CC -print-file-name=libc.a)"
[ -f "$A" ] || { echo "no static libc: skipped"; exit 0; }
G="$(dirname "$($CC -print-file-name=libgcc.a)")"
mkdir -p "$T/n/u" "$T/s/u"
for f in osrep_cdc osrep_match osrep_lr osrep_vhash_nh osrep_crc_native; do
  $CC -O2 -fPIC -fno-builtin -fno-stack-protector \
    -c "$ROOT/src/c/$f.c" -o "$T/$f.o" || fail "cc $f"
done
# glibc's static start-up wants it, and FPC links its own start-up object
echo 'void _dl_relocate_static_pie(void) {}' > "$T/stub.c"
$CC -c -O2 -fno-pic -fno-pie "$T/stub.c" -o "$T/stub.o"
for p in tests/osrep_m6_test.lpr src/pascal/osrep.lpr; do
  fpc -Mobjfpc -O2 -Sh -Fu"$ROOT/src/pascal" -Fo"$T" -FU"$T/n/u" -FE"$T/n" \
    "$ROOT/$p" >"$T/log" 2>&1 || { cat "$T/log"; fail "fpc $p"; }
  fpc -Mobjfpc -O2 -Sh -dOSREP_NO_THREADS -XS -Xt -k-static -k"$T/stub.o" \
    -k--start-group -k-lc -k-lgcc -k-lgcc_eh -k--end-group \
    -Fl"$(dirname "$A")" -Fl"$G" -Fu"$ROOT/src/pascal" -Fo"$T" \
    -FU"$T/s/u" -FE"$T/s" "$ROOT/$p" >"$T/log" 2>&1 || {
    cat "$T/log"; fail "static fpc $p"; }
done
file "$T/s/osrep" | grep -q 'statically linked' || fail "not static"

python3 - "$T/in" <<'PY'
import random, sys
r = random.Random(11)
b = r.getrandbits(8 * (5 << 20)).to_bytes(5 << 20, 'little')
open(sys.argv[1], 'wb').write(b + b[1000:] + b[:3 << 20] + bytes(12 << 20))
PY
"$T/s/osrep_m6_test" self || fail "static self-test"
for o in "-m6 -t1" "-m6 -t0" "-m6 -t8 -v2" "-m3 -t4 -b1mb" "-dup -m3 -t4 -v2"; do
  # shellcheck disable=SC2086
  "$T/n/osrep" $o "$T/in" "$T/n.osr" 2>/dev/null || fail "$o"
  # shellcheck disable=SC2086
  "$T/s/osrep" $o "$T/in" "$T/s.osr" 2>"$T/log" || { cat "$T/log"; fail "static $o"; }
  cmp "$T/n.osr" "$T/s.osr" || fail "static $o: other bytes"
  "$T/s/osrep" -d "$T/s.osr" - | cmp - "$T/in" || fail "static $o: round trip"
done
echo "static_linux: all checks passed"
