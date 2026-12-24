#!/usr/bin/env bash
# What any build of the CLI must do on its target, whatever runs it: round
# trips of the default method (-m6), -m3, -m5 and -dup, stdin/stdout, the
# pinned v6 and v7 archives (sha256 of the archive and content), and the exit
# codes 0, 2, 3 and 4.
#
#   tests/cli_smoke.sh <osrep binary> [runner...]
#   tests/cli_smoke.sh build/osrep.exe wine
#   tests/cli_smoke.sh build/osrep qemu-aarch64 -L /usr/aarch64-linux-gnu
#
# Used by windows_native.sh, windows_cross.sh, linux_x86_cross.sh and
# arm64_cross.sh.  Runs in Linux and in Git Bash on Windows: every file name
# given to the binary is relative to the work directory, so nothing depends
# on how MSYS rewrites paths.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EXE=${1:?usage: cli_smoke.sh <osrep binary> [runner...]}
shift
RUN=("$@")
TMP="$(mktemp -d "${TMPDIR:-/tmp}/osrep-smoke.XXXXXX")"
# Windows does not delete the current directory
trap 'cd / && rm -rf "$TMP" || true' EXIT
NAME=$(basename "$EXE")
EXE="$(cd "$(dirname "$EXE")" && pwd)/$NAME"

fail() {
  echo "FAIL: $NAME: $*" >&2
  exit 1
}

osrep() { ${RUN[@]+"${RUN[@]}"} "$EXE" "$@"; }

# expect <exit code> <args...>
expect() {
  local want=$1 rc=0
  shift
  osrep "$@" >stdout.txt 2>stderr.txt </dev/null || rc=$?
  [ "$rc" -eq "$want" ] || fail "osrep $*: exit $rc, expected $want: $(head -3 stderr.txt)"
}

magic() { [ "$(head -c 4 "$1")" = "$2" ] || fail "$1 is not $2"; }

# Windows' Python may be only "python"
if ! python3 -c 'import random; random.randbytes' >/dev/null 2>&1; then
  python3() { python "$@"; }
  export -f python3
fi

# --version, whole: the release in the source
VER=$(sed -n "s/.*OsrepProductVersion *= *'\(.*\)';.*/\1/p" "$ROOT/src/pascal/osrep_format.pas")
[ -n "$VER" ] || fail "no OsrepProductVersion in the source"

bash "$ROOT/tests/golden/inputs.sh" "$TMP/in" >"$TMP/inputs.log" 2>&1 || {
  cat "$TMP/inputs.log"
  fail "tests/golden/inputs.sh"
}
cd "$TMP"
# rversions.bin: tests/fixtures/v7/README.md
python3 - in/random.bin in/rversions.bin <<'PY'
import sys
r = open(sys.argv[1], 'rb').read()[:65536]
out = bytearray()
for v in range(3):
    b = bytearray(r)
    for k in range(12):
        p = (k * 7919 + v * 104729) % (len(b) - 8)
        b[p:p + 4] = b'v%03d' % v
    out += b
open(sys.argv[2], 'wb').write(bytes(out))
PY

osrep --version >version.txt || fail "--version"
grep -q "^OSREP $VER " version.txt || fail "--version: $(cat version.txt), expected $VER"

echo "== $NAME: round trips =="
i=0
for m in "" "-m6 -l64 --align=1 -b64kb" "-m3" "-m5" "-dup"; do
  case $m in ''|-m6*) sig=OSR7 ;; *) sig=OSR6 ;; esac
  for f in mixed text rversions tiny empty; do
    i=$((i + 1))
    # shellcheck disable=SC2086
    osrep $m "in/$f.bin" "$i.osr" || fail "encode '$m' $f"
    magic "$i.osr" "$sig"
    osrep --verify "$i.osr" >/dev/null || fail "--verify '$m' $f"
    osrep -d "$i.osr" out.bin || fail "-d '$m' $f"
    cmp out.bin "in/$f.bin" || fail "round trip '$m' $f"

    # through pipes: the same archive, the same data
    # shellcheck disable=SC2086
    cat "in/$f.bin" | osrep $m - - >pipe.osr || fail "stdin encode '$m' $f"
    cmp pipe.osr "$i.osr" || fail "'$m' $f: stdin/stdout gives another archive"
    cat pipe.osr | osrep -d - - >out.bin || fail "stdin decode '$m' $f"
    cmp out.bin "in/$f.bin" || fail "pipe round trip '$m' $f"
    rm -f "$i.osr" pipe.osr out.bin
  done
done
osrep -m6 in/mixed.bin m6.osr || fail "-m6"
osrep in/mixed.bin default.osr || fail "default method"
cmp m6.osr default.osr || fail "the default method is not -m6"
[ "$(wc -c <m6.osr)" -lt "$(wc -c <in/mixed.bin)" ] || fail "-m6 found no repeats in mixed.bin"

echo "== $NAME: pinned v6 and v7 archives =="
nfx=0
for set in v6 v6-new v7; do
  while IFS=$'\t' read -r sha id input args; do
    case "$id" in ''|\#*) continue ;; esac
    cp "$ROOT/tests/fixtures/$set/$id.osr" fx.osr || fail "missing fixture $set/$id"
    [ "$(sha256sum <fx.osr | cut -c1-64)" = "$sha" ] || fail "sha256 of fixture $set/$id"
    osrep --verify fx.osr >/dev/null || fail "--verify $set/$id"
    osrep -d fx.osr out.bin || fail "-d $set/$id"
    cmp out.bin "in/$input" || fail "fixture $set/$id: other content"
    osrep -d - - <fx.osr | cmp - "in/$input" || fail "fixture $set/$id through pipes"
    rm -f out.bin
    nfx=$((nfx + 1))
  done <"$ROOT/tests/fixtures/$set/manifest.tsv"
done
[ "$nfx" -eq 20 ] || fail "expected 20 fixtures, read $nfx"

echo "== $NAME: exit codes =="
expect 0 --verify m6.osr
expect 2 --not-an-option
expect 2 -d
expect 2 -m3 -m6 in/tiny.bin no.osr
expect 2 -m6 m6.osr no.osr                # already an archive
cp in/tiny.bin same.bin
expect 2 -m6 same.bin same.bin            # the output is the input
cmp same.bin in/tiny.bin || fail "a refused run changed its input"
expect 3 --verify missing.osr
expect 3 -m6 missing.bin no.osr
expect 3 -m6 in/tiny.bin missing-dir/no.osr
expect 3 -d -M1kb m6.osr no.osr           # over the -M limit
osrep -m3 in/mixed.bin m3.osr || fail "-m3"
for a in m6 m3; do
  cp "$a.osr" bad.osr
  # inside the random bytes, the last third of the archive
  printf '\377\377\377\377\377\377\377\377' |
    dd of=bad.osr bs=1 seek=$(($(wc -c <bad.osr) * 2 / 3)) conv=notrunc 2>/dev/null
  expect 4 --verify bad.osr
  expect 4 -d bad.osr no.osr
  head -c $(($(wc -c <"$a.osr") / 2)) "$a.osr" >cut.osr
  expect 4 -d cut.osr no.osr
done
[ ! -e no.osr ] || fail "a failed run left its output"

echo "$NAME: $i round trips, $nfx pinned archives, stdin/stdout and exit codes OK"
