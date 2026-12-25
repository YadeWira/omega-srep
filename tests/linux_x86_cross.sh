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
echo "== over 4 GiB: whole or refused, never cut to the low 32 bits =="
# sparse, so it takes no disk; the exact size does not matter, the 7000000
# bytes over 2^32 are what up to 0.1.2 was archived with exit code 0
BIG="$TMP/big"
truncate -s 4301967296 "$BIG"
for m in -m1 -m2 "-dup -m3"; do
  rc=0
  # shellcheck disable=SC2086
  "$BIN" $m "$BIG" "$TMP/big.osr" 2>"$TMP/err" || rc=$?
  [ "$rc" -eq 3 ] || fail "$m over 4 GiB: exit code $rc"
  grep -q 'hold the whole input in memory' "$TMP/err" || fail "$m: $(cat "$TMP/err")"
  [ ! -e "$TMP/big.osr" ] || fail "$m left its output"
done
"$BIN" -m6 "$BIG" "$TMP/big.osr" || fail "-m6 over 4 GiB"
"$BIN" -d "$TMP/big.osr" - | cmp - "$BIG" || fail "-m6 over 4 GiB: round trip"
rm -f "$BIG" "$TMP/big.osr"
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
