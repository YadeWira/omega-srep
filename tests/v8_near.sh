#!/bin/bash
# Format v8 (-m7): round trips on random inputs with near repeats, a build
# with range checks against the normal one with tiny buffers.
#   tests/v8_near.sh [cases per process, default 40]
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd); cd "$ROOT"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
mkdir -p "$W"/{o,n,c}
for f in osrep_cdc osrep_match osrep_lr osrep_vhash_nh osrep_crc_native; do
  gcc -O3 -fno-builtin -fno-stack-protector -c "src/c/$f.c" -o "$W/o/$f.o" || exit 1
done
fpc -Mobjfpc -O2 -Sh -Fusrc/pascal -Fo"$W/o" -FU"$W/n" -FE"$W/n" src/pascal/osrep.lpr > "$W/n.log" 2>&1 || { tail "$W/n.log"; exit 1; }
fpc -Mobjfpc -O2 -Sh -Cr -Co -Ci -gl -Fusrc/pascal -Fo"$W/o" -FU"$W/c" -FE"$W/c" src/pascal/osrep.lpr > "$W/c.log" 2>&1 || { tail "$W/c.log"; exit 1; }
for s in 1 2 3 4 5 6 7 8; do echo $s; done |
  xargs -P8 -I{} python3 tests/v8_roundtrip.py {} "${1:-40}" "$W/c/osrep" "$W/n/osrep" "$W" || { echo FAIL; exit 1; }
echo "v8_near: OK"
