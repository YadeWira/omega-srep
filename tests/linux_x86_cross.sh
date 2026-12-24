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
echo "linux x86: all checks passed"
