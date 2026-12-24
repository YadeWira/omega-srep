#!/bin/bash
# FPC 3.2.2 for a second Linux target from Ubuntu's own packages, without
# building a cross compiler and without root (CI: .github/workflows/linux.yml).
#
#   scripts/ci_fpc_cross.sh i386|aarch64 <dir>
#
# Takes the compiler and the RTL units out of the i386 / arm64 .deb of Ubuntu
# 24.04 (the release pocket, so version and sha256 do not change).  The
# compiler is a static binary: the i386 one runs as it is on x86_64, the arm64
# one under qemu-aarch64 (which starts the host's aarch64-linux-gnu-as/ld).
# Prints the variable that scripts/build_linux_x86.sh or build_arm64.sh reads:
#   FPC_X86=<dir>/lib/fpc/3.2.2/ppc386
#   FPC_AARCH64=<dir>/lib/fpc/3.2.2/ppcrossa64
# Still needed from apt: i386: gcc-multilib; aarch64: gcc-aarch64-linux-gnu,
# libc6-dev-arm64-cross, qemu-user.
set -euo pipefail
ARCH=${1:?usage: ci_fpc_cross.sh i386|aarch64 <dir>}
DIR=${2:?usage: ci_fpc_cross.sh i386|aarch64 <dir>}
VER=3.2.2+dfsg-32
case $ARCH in
  i386)
    deb=i386 tuple=i386-linux-gnu
    url=http://archive.ubuntu.com/ubuntu
    sha_fpc=e5f46c147d0f8ed3e3d19b7ac588a67d56049dceefc76a4e72b815816759e9b2
    sha_rtl=883bc01f4f4becba8a95483e2206a0d00d9f1c765af722dbb1bcdd89b998262c ;;
  aarch64)
    deb=arm64 tuple=aarch64-linux-gnu
    url=http://ports.ubuntu.com/ubuntu-ports
    sha_fpc=12e443c400fd3322cf4ca190265aa2f1ef8824e1c213798301b04c3f2fedd5cf
    sha_rtl=a2491ba9034c7bdcb22fe22c37c30b3ca83cf5f372948c0aba7920144c22069e ;;
  *) echo "unknown target $ARCH" >&2; exit 2 ;;
esac
mkdir -p "$DIR/lib/fpc"
DIR=$(cd "$DIR" && pwd)

get() { # get <package> <sha256>
  local f=$DIR/$1.deb
  curl -fsSL --retry 5 --retry-all-errors --connect-timeout 30 -o "$f" \
    "$url/pool/universe/f/fpc/$1-3.2.2_${VER}_$deb.deb"
  echo "$2  $f" | sha256sum -c - >&2
  dpkg-deb -x "$f" "$DIR/root"
}
get fp-compiler "$sha_fpc"
get fp-units-rtl "$sha_rtl"
ln -sfn "$DIR/root/usr/lib/$tuple/fpc/3.2.2" "$DIR/lib/fpc/3.2.2"

L=$DIR/lib/fpc/3.2.2
if [ "$ARCH" = i386 ]; then
  echo "FPC_X86=$L/ppc386"
else
  printf '#!/bin/sh\nexec qemu-aarch64 "%s/ppca64" "$@"\n' "$L" > "$L/ppcrossa64"
  chmod +x "$L/ppcrossa64"
  # build_arm64.sh looks for the binutils in <dir>/bin-aarch64
  mkdir -p "$DIR/bin-aarch64"
  for t in as ld ld.bfd ar nm objcopy objdump ranlib strip; do
    ln -sfn "$(command -v aarch64-linux-gnu-$t)" "$DIR/bin-aarch64/aarch64-linux-$t"
  done
  echo "FPC_AARCH64=$L/ppcrossa64"
fi
