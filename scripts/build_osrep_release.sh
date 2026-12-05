#!/bin/bash
# Build the OSREP release assets from Linux x86_64 (everything but macOS,
# which .github/workflows/macos-arm64.yml builds):
#
#   scripts/build_osrep_release.sh <out dir>
#
# <out dir>/out gets osrep-linux-x86_64, osrep-linux-x86,
# osrep-linux-aarch64, osrep-windows-x86_64.exe, osrep-windows-x86.exe,
# libosrep-linux-x86_64.so, libosrep-linux-x86.so,
# osrep-windows-x86_64.dll, osrep-windows-x86.dll, osrep.h and
# osrep-unit-<ver>.tar.gz.  The cross compilers live in
# /mnt/IA_LAB/agentes/osrep/fpc-cross (X=...).
set -euo pipefail
R=${1:?usage: build_osrep_release.sh <out dir>}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
X=${X:-/mnt/IA_LAB/agentes/osrep/fpc-cross}
mkdir -p "$R"
R=$(cd "$R" && pwd)
cd "$ROOT"
VER=$(sed -n "s/.*OsrepProductVersion *= *'\(.*\)';.*/\1/p" src/pascal/osrep_format.pas)
O=$R/out
mkdir -p "$O" "$R/x64/o" "$R/x64/u"
C_SRC="osrep_cdc osrep_match osrep_lr osrep_vhash_nh osrep_crc_native"

echo "== CLI: Linux x86_64"
for f in $C_SRC; do
  gcc -O3 -fno-builtin -fno-stack-protector -c "src/c/$f.c" -o "$R/x64/o/$f.o"
done
fpc -Mobjfpc -O2 -Sh -Xs -Fusrc/pascal -Fo"$R/x64/o" -FU"$R/x64/u" -FE"$R/x64" \
  src/pascal/osrep.lpr > "$R/x64/fpc.log" 2>&1 || { tail "$R/x64/fpc.log"; exit 1; }
cp "$R/x64/osrep" "$O/osrep-linux-x86_64"
echo "== CLI: Windows x64/x86, Linux x86, Linux arm64"
bash scripts/build_windows.sh "$R/win" > "$R/win.log"
cp "$R/win/osrep-windows-x86_64.exe" "$R/win/osrep-windows-x86.exe" "$O/"
bash scripts/build_linux_x86.sh "$R/l32" > "$R/l32.log"
cp "$R/l32/osrep" "$O/osrep-linux-x86"
bash scripts/build_arm64.sh "$R/a64" > "$R/a64.log"
cp "$R/a64/osrep" "$O/osrep-linux-aarch64"

echo "== libosrep: Linux x86_64, Windows x64/x86"
bash src/lib/build.sh "$R/libx64" > "$R/libx64.log"
cp "$R/libx64/libosrep.so" "$O/libosrep-linux-x86_64.so"
FPC=$X/bin/fpc-win64 CC=x86_64-w64-mingw32-gcc bash src/lib/build.sh "$R/libw64" > "$R/libw64.log"
cp "$R/libw64/osrep.dll" "$O/osrep-windows-x86_64.dll"
FPC=$X/bin/fpc-win32 CC=i686-w64-mingw32-gcc bash src/lib/build.sh "$R/libw32" > "$R/libw32.log"
cp "$R/libw32/osrep.dll" "$O/osrep-windows-x86.dll"

echo "== libosrep: Linux x86 (ppcross386, -Cg)"
W=$R/libl32
mkdir -p "$W/obj" "$W/units" "$W/toolbin"
FPC_X86=$X/lib/fpc/3.2.2/ppcross386
UNITROOT=$(dirname "$FPC_X86")/units/i386-linux
GCC32=$(dirname "$(gcc -m32 -print-file-name=libgcc.a)")
printf '#!/bin/sh\nexec as --32 "$@"\n' > "$W/toolbin/i386-linux-as"
printf '#!/bin/sh\nexec ld "$@"\n' > "$W/toolbin/i386-linux-ld"
cp "$W/toolbin/i386-linux-ld" "$W/toolbin/i386-linux-ld.bfd"
printf '#!/bin/sh\nexec ar "$@"\n' > "$W/toolbin/i386-linux-ar"
printf '#!/bin/sh\nexec strip "$@"\n' > "$W/toolbin/i386-linux-strip"
chmod +x "$W"/toolbin/*
gcc -m32 -O2 -fPIC -fwrapv -ffp-contract=off -fno-stack-protector -fno-builtin \
  -c src/lib/osrep7z.c -o "$W/obj/osrep7z.o"
for f in $C_SRC; do
  gcc -m32 -O2 -fPIC -fwrapv -ffp-contract=off -fno-builtin -fno-stack-protector \
    -c "src/c/$f.c" -o "$W/obj/$f.o"
done
PATH="$W/toolbin:$PATH" "$FPC_X86" -n -Tlinux -Pi386 -XPi386-linux- -O2 -Sh -Cg -Xs \
  -Fu"$UNITROOT" -Fu"$UNITROOT/rtl" -Fusrc/pascal -Fl/usr/lib32 -Fl"$GCC32" \
  -Fo"$W/obj" -FU"$W/units" -FE"$W" -o"$W/libosrep.so" src/lib/osrep_lib.pas \
  > "$W/fpc.log" 2>&1 || { grep -i 'error\|fatal' "$W/fpc.log" | head; exit 1; }
cp "$W/libosrep.so" "$O/libosrep-linux-x86.so"

echo "== osrep.h, osrep-unit-$VER.tar.gz"
cp include/osrep.h "$O/"
bash scripts/build_osrep_unit.sh "$R/unit" > "$R/unit.log"
cp "$R/unit/osrep-unit-$VER.tar.gz" "$O/"
ls -l "$O"
