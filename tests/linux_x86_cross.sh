#!/usr/bin/env bash
# Cross-build for Linux i386 and run tests/cli_smoke.sh: -m6 (default),
# -m3, -m5, -dup, stdin/stdout, the pinned v6 and v7 archives and the exit
# codes. A 32-bit Linux binary runs natively on the x86_64 host when
# /lib/ld-linux.so.2 is present.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/osrep-x86.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "== cross-build =="
bash "$ROOT/scripts/build_linux_x86.sh" "$TMP/x86" || fail "scripts/build_linux_x86.sh"
BIN="$TMP/x86/osrep"
[ -f "$BIN" ] || fail "missing i386 binary"
file "$BIN" | grep -qE 'ELF 32-bit.*Intel (i386|80386)' || fail "not an i386 ELF"

echo "== round trips, pinned v6 and v7 archives, exit codes =="
bash "$ROOT/tests/cli_smoke.sh" "$BIN" || fail "tests/cli_smoke.sh"
echo "== over 4 GiB: whole, not cut to the low 32 bits =="
# sparse, so it takes no disk; the exact size does not matter, the 7000000
# bytes over 2^32 are what up to 0.1.2 was archived with exit code 0
BIG="$TMP/big"
truncate -s 4301967296 "$BIG"
pids=()
for m in -m1 -m2 "-dup -m3" -m6; do
  (
    # shellcheck disable=SC2086
    "$BIN" $m "$BIG" "$TMP/big$m.osr" || fail "$m over 4 GiB"
    "$BIN" -d "$TMP/big$m.osr" - | cmp - "$BIG" || fail "$m over 4 GiB: round trip"
    rm -f "$TMP/big$m.osr"
  ) & pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || fail "over 4 GiB"; done
rm -f "$BIG"

echo "== little memory: an error or the same archive, never a crash =="
# up to 1.1.2 a thread without memory ended the process (exit code 217)
python3 - "$TMP/in" <<'PY'
import random, sys
r = random.Random(6)
a = r.randbytes(30 << 20)
open(sys.argv[1], 'wb').write(a + a[:9 << 20] + bytes(9 << 20))
PY
for m in "-m6 -l32" "-m7 -l32" -m3 -m2; do
  # shellcheck disable=SC2086
  "$BIN" $m "$TMP/in" "$TMP/ref.osr" || fail "$m"
  ok=0
  for v in 50000 70000 90000 110000 130000 150000 175000 200000 230000 260000 400000 900000; do
    rm -f "$TMP/low.osr"
    rc=0
    # shellcheck disable=SC2086
    (ulimit -v $v; ulimit -c 0; exec "$BIN" $m -t8 "$TMP/in" "$TMP/low.osr") 2>"$TMP/err" || rc=$?
    case $rc in
      0) cmp -s "$TMP/ref.osr" "$TMP/low.osr" || fail "$m, $v KB: other bytes"; ok=$((ok + 1)) ;;
      3) [ -s "$TMP/err" ] || fail "$m, $v KB: no message"
         [ ! -e "$TMP/low.osr" ] || fail "$m, $v KB: left its output" ;;
      *) fail "$m, $v KB: exit code $rc: $(cat "$TMP/err")" ;;
    esac
  done
  [ "$ok" -gt 0 ] || fail "$m never had enough memory"
  echo "  $m: $ok of 12 limits were enough"
done
# very little: threads that cannot start or end (they took the process down)
head -c 9000000 "$TMP/in" > "$TMP/in9"
for m in "-t8 -m6" "-t8 -m3 -b1mb" "-t8 -m1 -b1mb" "-t64 -m0 -b300kb" "-t8 -m7"; do
  for v in 5200 6500 8000 9500 14300 17000 18500 21500 24000 26900 31000 40000; do
    rm -f "$TMP/low.osr"
    rc=0
    # shellcheck disable=SC2086
    (ulimit -v $v; ulimit -c 0; exec timeout 60 "$BIN" $m "$TMP/in9" "$TMP/low.osr") 2>"$TMP/err" || rc=$?
    [ $rc = 0 ] || [ $rc = 3 ] || fail "$m, $v KB: exit code $rc: $(cat "$TMP/err")"
    [ $rc = 0 ] || [ ! -e "$TMP/low.osr" ] || fail "$m, $v KB: left its output"
  done
done
echo "  very little memory: 60 runs, no crash"
# an index of 4 GiB or more: up to 1.1.0 it got a part of its memory (an access
# violation).  The input is a hole: it is refused before it is read.
truncate -s 9G "$TMP/hole"
for o in "-m6 -l32" "-m6 -l64" "-m7 -l64" "-m6 --for=xz -l64"; do
  rc=0
  # shellcheck disable=SC2086
  timeout 60 "$BIN" $o "$TMP/hole" "$TMP/hole.osr" 2> "$TMP/err" || rc=$?
  [ "$rc" = 3 ] || fail "$o, 9 GiB: exit $rc, expected 3"
  grep -q "the index of this input takes .* 64-bit program" "$TMP/err" ||
    fail "$o, 9 GiB: $(cat "$TMP/err")"
  [ ! -e "$TMP/hole.osr" ] || fail "$o, 9 GiB: left an output"
done
rm -f "$TMP/hole"
echo "linux x86: all checks passed"
