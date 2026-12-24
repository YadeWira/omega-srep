#!/usr/bin/env bash
# Hostile archives (tests/hostile.py): forged sizes, piles of overlapping
# matches, digest types not implemented and later formats, through the CLI
# and libosrep, with limits on memory and CPU time.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/osrep-hostile.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

CC=${CC:-cc}
B="$TMP/build"
mkdir -p "$B/u" "$TMP/work"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "== building =="
for f in osrep_cdc osrep_match osrep_lr osrep_vhash_nh osrep_crc_native; do
  $CC -O2 -fPIC -fno-builtin -fno-stack-protector \
    -c "$ROOT/src/c/$f.c" -o "$B/$f.o" || fail "cc $f"
done
fpc -Mobjfpc -O2 -Sh -Fu"$ROOT/src/pascal" -Fo"$B" -FU"$B/u" -FE"$B" \
  "$ROOT/src/pascal/osrep.lpr" >"$TMP/fpc.log" 2>&1 || {
  cat "$TMP/fpc.log"
  fail "fpc"
}
bash "$ROOT/src/lib/build.sh" "$B/lib" >"$TMP/lib.log" 2>&1 || {
  cat "$TMP/lib.log"
  fail "libosrep"
}
$CC -O2 -I"$ROOT/include" "$ROOT/tests/fuzz_v6_lib.c" -L"$B/lib" -losrep \
  -Wl,-rpath,"$B/lib" -o "$B/fuzz_v6_lib" || fail "cc fuzz_v6_lib.c"

echo "== hostile archives =="
ulimit -f 200000
python3 "$ROOT/tests/hostile.py" "$B/osrep" "$B/fuzz_v6_lib" "$TMP/work" || \
  fail "hostile archives"
echo "== overlapping matches, literal blocks with records =="
for seed in 1 2 3 4; do
  python3 "$ROOT/tests/v6_rules.py" "$B/osrep" "$B/fuzz_v6_lib" "$TMP/work" 300 $seed &
  pids[seed]=$!
done
for seed in 1 2 3 4; do
  wait "${pids[seed]}" || fail "v6 rules, seed $seed"
done
echo "hostile: all checks passed"
