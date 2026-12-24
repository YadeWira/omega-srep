#!/usr/bin/env bash
# Build the CLI on Windows itself with FPC 3.2.2 and a mingw gcc, and run
# tests/cli_smoke.sh with it (CI: .github/workflows/windows.yml).  For Git
# Bash; the other tests/*.sh use Unix things (signals, /proc, .so names) or
# paths that FPC does not understand.
#
#   FPC=/c/FPC/3.2.2/bin/i386-win32/fpc.exe tests/windows_native.sh x86_64
#   CC=/c/mingw32/bin/gcc.exe FPC=... tests/windows_native.sh i386
#
# FPC's own bin directory has an old gcc.exe: do not put it in the PATH before
# mingw.  The exe stays in tests/tmp/windows-<cpu>/.  RUNNER (default empty)
# starts the .exe files, to try this script from Linux: RUNNER=wine.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CPU=${1:-x86_64}
FPC=${FPC:-fpc}
CC=${CC:-gcc}
RUNNER=${RUNNER:-}

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

case $CPU in
  x86_64) target=-Twin64 machine=x86_64-w64-mingw32 kind='PE32+' ;;
  i386) target=-Twin32 machine=i686-w64-mingw32 kind='PE32 ' ;;
  *) fail "unknown cpu $CPU (x86_64, i386)" ;;
esac

# relative paths for gcc and fpc: MSYS leaves them alone
cd "$ROOT"
OUT=tests/tmp/windows-$CPU
rm -rf "$OUT"
mkdir -p "$OUT/obj" "$OUT/units"

echo "== building: Windows $CPU =="
[ "$("$CC" -dumpmachine | tr -d '\r')" = "$machine" ] || \
  fail "$CC builds for $("$CC" -dumpmachine), not for $machine"
ver=$($RUNNER "$FPC" -iV | tr -d '\r')
[ "$ver" = 3.2.2 ] || fail "$FPC is version $ver, not 3.2.2"
for f in osrep_cdc osrep_match osrep_lr osrep_vhash_nh osrep_crc_native; do
  "$CC" -O3 -fno-builtin -fno-stack-protector -c "src/c/$f.c" -o "$OUT/obj/$f.o" || \
    fail "gcc $f"
done
$RUNNER "$FPC" $target "-P$CPU" -Mobjfpc -O2 -Sh -Xs -Fusrc/pascal "-Fo$OUT/obj" \
  "-FU$OUT/units" "-FE$OUT" src/pascal/osrep.lpr >"$OUT/fpc.log" 2>&1 || {
  cat "$OUT/fpc.log"
  fail "fpc"
}
[ -f "$OUT/osrep.exe" ] || fail "no osrep.exe"
file "$OUT/osrep.exe" | grep -qF "$kind" || fail "not a $kind exe: $(file "$OUT/osrep.exe")"

# shellcheck disable=SC2086
bash tests/cli_smoke.sh "$OUT/osrep.exe" $RUNNER
echo "windows native $CPU: all checks passed"
