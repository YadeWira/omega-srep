#!/usr/bin/env bash
# Cross-build the Windows binaries and (when wine is available) run
# tests/cli_smoke.sh with both: -m6 (default), -m3, -m5, -dup, stdin/stdout,
# the pinned v6 and v7 archives and the exit codes. The binaries are the same
# CLI as the Linux build.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/osrep-win.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "== cross-build =="
bash "$ROOT/scripts/build_windows.sh" "$TMP/win" || fail "scripts/build_windows.sh"
W64="$TMP/win/osrep-windows-x86_64.exe"
W32="$TMP/win/osrep-windows-x86.exe"
[ -f "$W64" ] || fail "missing x64 exe"
[ -f "$W32" ] || fail "missing x86 exe"
file "$W64" | grep -q 'PE32+' || fail "not a PE32+ x64 exe"
file "$W32" | grep -q 'PE32' || fail "not a PE32 x86 exe"
python3 - "$W32" <<'PY' || fail "the x86 exe is not large address aware"
import struct, sys
d = open(sys.argv[1], 'rb').read(4096)
p = struct.unpack_from('<I', d, 0x3c)[0]
sys.exit(0 if struct.unpack_from('<H', d, p + 22)[0] & 0x20 else 1)
PY


# a function that Windows XP does not have keeps the program from starting
# there, with no message (0xC0000139)
for f in "$W64" "$W32"; do
  if x86_64-w64-mingw32-objdump -p "$f" | grep -qw GetTickCount64; then
    fail "$(basename "$f") imports GetTickCount64 (Vista)"
  fi
done

if ! command -v wine >/dev/null 2>&1; then
  echo "wine not found; binaries built, checks skipped"
  exit 0
fi

export WINEDEBUG=${WINEDEBUG:--all}
[ -n "${DISPLAY:-}" ] || \
  export WINEDLLOVERRIDES=${WINEDLLOVERRIDES:-explorer.exe,winex11.drv=d}
if [ -z "${WINEPREFIX:-}" ]; then
  # A prefix of its own, with one wineserver for the whole run: with one per
  # command, a start can meet the previous server going down ("recvmsg:
  # connection reset by peer").  A prefix given by the caller is left alone.
  export WINEPREFIX="$TMP/wine"
  mkdir -p "$WINEPREFIX"
  trap 'wineserver -k || true; rm -rf "$TMP"' EXIT
  wineserver -p
  wineboot -i >/dev/null 2>&1 || fail "wineboot"
fi

for exe in "$W64" "$W32"; do
  bash "$ROOT/tests/cli_smoke.sh" "$exe" wine || \
    fail "tests/cli_smoke.sh $(basename "$exe")"
done

echo "windows cross: all checks passed"
