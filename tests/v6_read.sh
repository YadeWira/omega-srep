#!/usr/bin/env bash
# v6 reader acceptance: build with FPC, decode the nine non-dup fixtures,
# restore the -dup fixture, verify all ten, and exercise the negative
# CLI/data paths.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/osrep-v6-read.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

IN="$TMP/inputs"
OUT="$TMP/out"
BUILD="$TMP/build"
UNITS="$TMP/units"
mkdir -p "$IN" "$OUT" "$BUILD" "$UNITS"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "== building with fpc + native CDC =="
CC=${CC:-cc}
$CC -O2 -fPIC -fno-builtin -fno-stack-protector \
  -c "$ROOT/src/c/osrep_cdc.c" -o "$BUILD/osrep_cdc.o" || fail "cc osrep_cdc.c"
$CC -O2 -fPIC -fno-builtin -fno-stack-protector \
  -c "$ROOT/src/c/osrep_match.c" -o "$BUILD/osrep_match.o" || fail "cc osrep_match.c"
$CC -O2 -fPIC -fno-builtin -fno-stack-protector \
  -c "$ROOT/src/c/osrep_lr.c" -o "$BUILD/osrep_lr.o" || fail "cc osrep_lr.c"
$CC -O2 -fPIC -fno-builtin -fno-stack-protector \
  -c "$ROOT/src/c/osrep_vhash_nh.c" -o "$BUILD/osrep_vhash_nh.o" || fail "cc osrep_vhash_nh.c"
$CC -O2 -fPIC -fno-builtin -fno-stack-protector \
  -c "$ROOT/src/c/osrep_crc_native.c" -o "$BUILD/osrep_crc_native.o" || fail "cc osrep_crc_native.c"
fpc -Mobjfpc -O2 -Sh -Fu"$ROOT/src/pascal" -Fo"$BUILD" -FU"$UNITS" -FE"$BUILD" \
  "$ROOT/src/pascal/osrep.lpr" >"$TMP/fpc.log" 2>&1 || {
  cat "$TMP/fpc.log"
  fail "fpc build"
}
BIN="$BUILD/osrep"
[ -x "$BIN" ] || fail "binary was not produced"

echo "== version =="
[ "$("$BIN" --version)" = "OSREP 1.3.1 (2026-12-26)" ] || fail "--version text"

echo "== fixtures: -d round-trip =="
if ! bash "$ROOT/tests/golden/inputs.sh" "$IN" >"$TMP/inputs.log" 2>&1; then
  cat "$TMP/inputs.log"
  fail "tests/golden/inputs.sh"
fi
while read -r id input; do
  "$BIN" -d "$ROOT/tests/fixtures/v6/$id.osr" "$OUT/$id.out" || fail "-d $id"
  cmp "$OUT/$id.out" "$IN/$input" || fail "round-trip $id != $input"
done <<'EOF'
empty-m3 empty.bin
text-m3 text.bin
text-m4 text.bin
text-m5 text.bin
tiny-m1 tiny.bin
zeros-m0 zeros.bin
zruns-m3 zruns.bin
text-b1mb-m3 text.bin
text-hashnone-m3 text.bin
EOF

echo "== dup fixture: -d restores the original input =="
"$BIN" -d "$ROOT/tests/fixtures/v6/text-dup-m3.osr" "$OUT/text-dup-m3.out" || \
  fail "-d text-dup-m3"
cmp "$OUT/text-dup-m3.out" "$IN/text.bin" || fail "text-dup restore != text.bin"

echo "== fixtures: --verify (including the dup meta CRC) =="
for f in "$ROOT"/tests/fixtures/v6/*.osr; do
  "$BIN" --verify "$f" || fail "--verify $(basename "$f")"
done

echo "== negative: corrupt block must be rejected with exit 4 =="
cp "$ROOT/tests/fixtures/v6/text-m3.osr" "$TMP/corrupt-block.osr"
python3 - "$TMP/corrupt-block.osr" <<'PY'
import sys
p = sys.argv[1]
d = bytearray(open(p, 'rb').read())
d[200] ^= 0x01
open(p, 'wb').write(d)
PY
set +e
"$BIN" --verify "$TMP/corrupt-block.osr" >/dev/null 2>&1
rc=$?
"$BIN" -d "$TMP/corrupt-block.osr" "$OUT/corrupt.out" >/dev/null 2>&1
rc_d=$?
set -e
[ "$rc" -eq 4 ] || fail "corrupt block --verify rc=$rc (expected 4)"
[ "$rc_d" -eq 4 ] || fail "corrupt block -d rc=$rc_d (expected 4)"

echo "== negative: corrupt dup meta must be rejected with exit 4 =="
cp "$ROOT/tests/fixtures/v6/text-dup-m3.osr" "$TMP/corrupt-meta.osr"
python3 - "$TMP/corrupt-meta.osr" <<'PY'
import sys
p = sys.argv[1]
d = bytearray(open(p, 'rb').read())
# text-dup-m3: meta_offset = 1149
d[1149 + 10] ^= 0x01
open(p, 'wb').write(d)
PY
set +e
"$BIN" --verify "$TMP/corrupt-meta.osr" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 4 ] || fail "corrupt meta rc=$rc (expected 4)"

echo "== negative: changed block digest must pass --verify but fail -d =="
cp "$ROOT/tests/fixtures/v6/text-m3.osr" "$TMP/bad-digest.osr"
python3 - "$TMP/bad-digest.osr" <<'PY'
import struct
import sys

p = sys.argv[1]
d = bytearray(open(p, 'rb').read())

def crc32c(data):
    crc = 0
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ 0x82F63B78 if crc & 1 else crc >> 1
    return crc

boff = 60
lit, orig, stat, _ = struct.unpack('<IIII', d[boff:boff + 16])
digest_off = boff + 16
d[digest_off] ^= 0x01
payload = d[digest_off:digest_off + 16 + stat + lit]
d[boff + 12:boff + 16] = struct.pack('<I', crc32c(payload))
footer = len(d) - 36
d[footer + 28:footer + 32] = struct.pack(
    '<I', crc32c(d[boff + 12:boff + 16]))
d[footer + 32:footer + 36] = struct.pack(
    '<I', crc32c(d[footer:footer + 32]))
open(p, 'wb').write(d)
PY
"$BIN" --verify "$TMP/bad-digest.osr" || fail "--verify rejected bad-digest"
set +e
"$BIN" -d "$TMP/bad-digest.osr" "$OUT/bad-digest.out" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 4 ] || fail "bad digest -d rc=$rc (expected 4)";

echo "== info output is stable =="
INFO="$("$BIN" -i "$ROOT/tests/fixtures/v6/text-m3.osr")"
EXPECTED="OSREP v6
blocks=1
max_match=8388584
original_size=4194304
stat_size=7
meta_size=0
hash_id=4
hash_size=16"
[ "$INFO" = "$EXPECTED" ] || fail "-i output changed:
$INFO"

INFO="$("$BIN" -i "$ROOT/tests/fixtures/v6/text-dup-m3.osr")"
printf '%s\n' "$INFO" | grep -qx 'original_size=101907' || \
  fail "-i -dup original_size: $INFO"
printf '%s\n' "$INFO" | grep -qx 'restored_size=4194304' || \
  fail "-i -dup restored_size: $INFO"

"$BIN" -m6 "$IN/tiny.bin" "$TMP/i7.osr"
[ "$("$BIN" -i "$TMP/i7.osr" | head -1)" = "OSREP v7" ] || fail "-i of a v7 archive"

echo "== stdout output =="
"$BIN" -d "$ROOT/tests/fixtures/v6/tiny-m1.osr" - | cmp - "$IN/tiny.bin" || \
  fail "-d to stdout"

echo "== exit codes: 2 for command line, 3 for I/O =="
set +e
"$BIN" --not-an-option >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "unknown option rc=$rc (expected 2)"
set +e
"$BIN" --verify "$TMP/does-not-exist.osr" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 3 ] || fail "missing input rc=$rc (expected 3)"
set +e
"$BIN" -d >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "missing -d argument rc=$rc (expected 2)"

echo "== the output is the input: refused, the input left as it was =="
S="$TMP/same"
mkdir -p "$S"
cp "$IN/tiny.bin" "$S/z.bin"
ln "$S/z.bin" "$S/hard.bin"
ln -s z.bin "$S/sym.bin"
want=$(cksum < "$IN/tiny.bin")
for m in -m6 -m0 -m3 -m1 -m2 -dup; do
  for out in "$S/z.bin" "$S/./z.bin" "$S/hard.bin" "$S/sym.bin"; do
    set +e
    "$BIN" $m "$S/z.bin" "$out" >/dev/null 2>"$S/err"
    rc=$?
    set -e
    [ "$rc" -eq 2 ] && grep -q 'the output is the input file itself' "$S/err" || \
      fail "$m z.bin -> $out: rc=$rc $(cat "$S/err")"
    [ "$(cksum < "$S/z.bin")" = "$want" ] || fail "$m z.bin -> $out: input changed"
    [ -e "$S/sym.bin" ] && [ -e "$S/hard.bin" ] || fail "$m -> $out: a name was deleted"
  done
done
"$BIN" -m3 "$S/z.bin" "$S/a.osr"
cp "$S/a.osr" "$S/a.ref"
set +e
"$BIN" -d "$S/a.osr" "$S/a.osr" >/dev/null 2>"$S/err"
rc=$?
set -e
[ "$rc" -eq 2 ] && grep -q 'the output is the archive itself' "$S/err" || fail "-d a.osr a.osr: rc=$rc"
cmp -s "$S/a.osr" "$S/a.ref" || fail "-d a.osr a.osr: archive changed"

echo "== one-dash long options (srep's spelling), messages =="
"$BIN" -m6 --align=4 --seed=0x1234 --temp="$S" - - < "$IN/tiny.bin" > "$S/two.osr"
"$BIN" -m6 -align=4 -seed=0x1234 -temp="$S" - - < "$IN/tiny.bin" > "$S/one.osr"
cmp -s "$S/one.osr" "$S/two.osr" || fail "-align=/-seed=/-temp= differ from --align=/--seed=/--temp="
cli_err() { # cli_err <expected message> <args...>
  msg=$1; shift
  set +e
  "$BIN" "$@" >/dev/null 2>"$S/err"
  rc=$?
  set -e
  [ "$rc" -eq 2 ] && grep -qF -e "$msg" "$S/err" || fail "$*: rc=$rc, $(head -1 "$S/err")"
}
cli_err 'unknown option: -temp' -tempx "$S/z.bin" "$S/o.osr"
cli_err 'unknown option: -lzma' -lzma "$S/z.bin" "$S/o.osr"
cli_err 'invalid -t thread count: -t4x' -t4x "$S/z.bin" "$S/o.osr"
cli_err 'only one method (-m0..-m7) can be given' -m3 -m6 "$S/z.bin" "$S/o.osr"
cli_err 'only one mode can be selected' -d -m6 "$S/z.bin" "$S/o.osr"
cli_err '--temp: not a directory' -temp="$S/nope" "$S/z.bin" "$S/o.osr"
[ ! -e "$S/o.osr" ] || fail "a refused command line left o.osr"

echo "== srep's method spellings, --recompress =="
"$BIN" -m3 "$S/z.bin" "$S/m3.osr"
for a in -m3f -m3o; do
  "$BIN" $a "$S/z.bin" "$S/alias.osr" || fail "$a"
  cmp -s "$S/alias.osr" "$S/m3.osr" || fail "$a differs from -m3"
done
"$BIN" -m5 "$S/z.bin" "$S/m5.osr"
"$BIN" -mx "$S/z.bin" "$S/alias.osr" && cmp -s "$S/alias.osr" "$S/m5.osr" || fail "-mx is not -m5"
cli_err 'unknown option: -m6f' -m6f "$S/z.bin" "$S/o.osr"
cli_err 'only one method' -m3 -m3f "$S/z.bin" "$S/o.osr"
for m in -m6 -m3 -dup; do
  cli_err 'already is an OSREP archive' $m "$S/m3.osr" "$S/o.osr"
done
set +e
"$BIN" -m6 - - < "$S/m3.osr" > "$S/o.osr" 2>"$S/err"; rc=$?
set -e
[ "$rc" -eq 2 ] && grep -q 'already is an OSREP archive' "$S/err" || fail "stdin archive: rc=$rc"
rm -f "$S/o.osr"
"$BIN" --recompress "$S/m3.osr" "$S/o.osr" || fail "--recompress"
"$BIN" -d "$S/o.osr" "$S/o.back" && cmp -s "$S/o.back" "$S/m3.osr" || fail "--recompress round trip"
rm -f "$S/o.osr" "$S/o.back"

echo "== a signal deletes the output being written =="
python3 -c 'import random; r=random.Random(5); open("'"$S"'/big.bin","wb").write(bytes(r.getrandbits(8) for _ in range(4000000))*30)'
for sig in INT TERM; do
  "$BIN" -m3 -t1 "$S/big.bin" "$S/sig.osr" &
  pid=$!
  for _ in $(seq 100); do [ -e "$S/sig.osr" ] && break; sleep 0.05; done
  kill -s $sig $pid
  set +e; wait $pid; rc=$?; set -e
  [ ! -e "$S/sig.osr" ] || fail "SIG$sig left sig.osr (status $rc)"
  [ "$rc" -ge 128 ] || [ "$rc" -eq 0 ] || fail "SIG$sig: status $rc"
done
rm -f "$S/big.bin" "$S/sig.osr"

echo "== -v: a summary line on stderr, the same archive =="
for m in -m3 -m6 -dup; do
  "$BIN" $m "$S/z.bin" "$S/q.osr" 2>"$S/err" || fail "$m quiet"
  [ ! -s "$S/err" ] || fail "$m without -v wrote to stderr"
  "$BIN" -v $m "$S/z.bin" "$S/v.osr" 2>"$S/err" || fail "$m -v"
  cmp -s "$S/q.osr" "$S/v.osr" || fail "$m -v changed the archive"
  n=$(wc -c < "$S/z.bin" | tr -d " "); o=$(wc -c < "$S/v.osr" | tr -d " ")
  grep -q "^OSREP: $n -> $o bytes" "$S/err" || fail "$m -v summary: $(cat "$S/err")"
  "$BIN" -v2 $m "$S/z.bin" "$S/v.osr" 2>"$S/err" || fail "$m -v2"
  tr '\r' '\n' < "$S/err" | grep -q '^OSREP: 100 %' || fail "$m -v2 progress"
  "$BIN" -v2 -d "$S/v.osr" "$S/v.back" 2>"$S/err" || fail "$m -v2 -d"
  cmp -s "$S/v.back" "$S/z.bin" || fail "$m -v2 -d round trip"
  grep -q "^OSREP: $o -> $n bytes" "$S/err" || fail "$m -d summary"
  "$BIN" -v -d - - < "$S/v.osr" 2>"$S/err" | cmp -s - "$S/z.bin" || fail "$m -v pipe"
  grep -q "^OSREP: $o -> $n bytes" "$S/err" || fail "$m -d pipe summary"
done
cli_err 'unknown option: -v3' -v3 "$S/z.bin" "$S/o.osr"
rm -f "$S/q.osr" "$S/v.osr" "$S/v.back"

echo "== -M decode limit, srep spellings, no names, -delete (0.0.23) =="
set +e
"$BIN" -m6 "$S/z.bin" "$S/m.osr" || fail "-m6"
"$BIN" -m3 "$S/z.bin" "$S/m3.osr" || fail "-m3"
for a in m.osr m3.osr; do
  rm -f "$S/m.out"
  "$BIN" -d -M1kb "$S/$a" "$S/m.out" 2>"$S/err"; rc=$?
  [ "$rc" -eq 3 ] && grep -q 'more than the limit' "$S/err" || fail "-M1kb $a: rc=$rc"
  [ ! -e "$S/m.out" ] || fail "-M1kb $a left its output"
  "$BIN" -d -M1gb "$S/$a" "$S/m.out" && cmp -s "$S/m.out" "$S/z.bin" || fail "-M1gb $a"
  "$BIN" -d -mem1kb "$S/$a" "$S/m.out" 2>/dev/null && fail "-mem1kb with -d accepted"
done
cli_err '-M is a limit for -d and --verify' -M64 "$S/z.bin" "$S/o.osr"
"$BIN" -V | grep -q '^OSREP ' || fail "-V"
"$BIN" --decompress "$S/m.osr" "$S/m.out" && cmp -s "$S/m.out" "$S/z.bin" || fail "--decompress"
"$BIN" --info "$S/m.osr" >/dev/null || fail "--info"
"$BIN" -s- -rem:note -ia- -mmap -slp -slp- -pc -pc2 -m3f "$S/z.bin" "$S/s.osr" 2>"$S/err" || fail "ignored srep switches"
[ ! -s "$S/err" ] && cmp -s "$S/s.osr" "$S/m3.osr" || fail "ignored srep switches changed the run"
"$BIN" -s "$S/z.bin" "$S/s.osr" 2>"$S/err" && tr '\r' '\n' < "$S/err" | grep -q '^OSREP: 100 %' || fail "-s progress"
"$BIN" < "$S/z.bin" > "$S/n.osr" || fail "no names, redirected"
cmp -s "$S/n.osr" "$S/m.osr" || fail "no names: not the -m6 archive"
"$BIN" -d < "$S/n.osr" > "$S/n.out" && cmp -s "$S/n.out" "$S/z.bin" || fail "-d no names"
cp "$S/z.bin" "$S/del.bin"
"$BIN" -delete "$S/del.bin" "$S/del.osr" || fail "-delete encode"
[ ! -e "$S/del.bin" ] || fail "-delete kept the input"
"$BIN" -d -delete "$S/del.osr" "$S/del.bin" && cmp -s "$S/del.bin" "$S/z.bin" || fail "-d -delete"
[ ! -e "$S/del.osr" ] || fail "-d -delete kept the archive"
cli_err '-delete needs a named input' -delete - "$S/o.osr"
"$BIN" -b1 "$S/z.bin" "$S/b1.osr" && "$BIN" -b1mb "$S/z.bin" "$S/b1m.osr" && cmp -s "$S/b1.osr" "$S/b1m.osr" || fail "-b1 is not 1 MB"
"$BIN" -b65536b "$S/z.bin" "$S/b1.osr" && "$BIN" -b64kb "$S/z.bin" "$S/b1m.osr" && cmp -s "$S/b1.osr" "$S/b1m.osr" || fail "-b65536b is not 64 KiB"
cli_err '-b block size below 4 KiB' -b32b "$S/z.bin" "$S/o.osr"
rm -f "$S/b1.osr" "$S/b1m.osr"
rm -f "$S"/m.osr "$S"/m3.osr "$S"/m.out "$S"/s.osr "$S"/n.osr "$S"/n.out "$S"/del.bin
set -e

echo "== a failed run leaves an existing output as it was (0.1.2) =="
set +e
O="$S/old"; rm -rf "$O"; mkdir "$O"
"$BIN" -m6 "$S/z.bin" "$O/ok.osr" || fail "encode"
n=$(wc -c < "$O/ok.osr" | tr -d " ")
head -c $((n / 2)) "$O/ok.osr" > "$O/cut.osr"
# one literal byte changed: found only while decoding
python3 - "$O/ok.osr" "$O/bad.osr" <<'EOF'
import sys
b = bytearray(open(sys.argv[1], 'rb').read())
b[-60] ^= 1
open(sys.argv[2], 'wb').write(bytes(b))
EOF
only_keep() { # only_keep <what>: the old file whole, no temporary file left
  [ "$(cat "$O/keep")" = precious ] || fail "$1: the old output is gone"
  [ -z "$(find "$O" -name '*.tmp')" ] || fail "$1: left a temporary file"
}
echo precious > "$O/keep"; echo text > "$O/text"
for a in text cut.osr bad.osr; do
  "$BIN" -d "$O/$a" "$O/keep" 2>/dev/null; rc=$?
  [ "$rc" -eq 4 ] || fail "-d $a: rc=$rc"
  only_keep "-d $a"
done
"$BIN" -d -M1kb "$O/ok.osr" "$O/keep" 2>/dev/null && fail "-M1kb accepted"
only_keep "-d -M1kb"
"$BIN" -d - "$O/keep" < "$O/bad.osr" 2>/dev/null && fail "-d - accepted"
only_keep "-d -"
"$BIN" -d "$O/bad.osr" "$O/new" 2>/dev/null
[ ! -e "$O/new" ] || fail "-d left a new output after an error"
# a file with two names is written in place, after the archive is verified
ln "$O/keep" "$O/keep2"
"$BIN" -d "$O/bad.osr" "$O/keep" 2>/dev/null && fail "two names: accepted"
only_keep "two names"
rm "$O/keep2"
# a good run replaces it, keeps its permissions and follows a link
chmod 640 "$O/keep"; ln -s keep "$O/link"
"$BIN" -d "$O/ok.osr" "$O/link" || fail "-d through a link"
cmp -s "$O/keep" "$S/z.bin" || fail "-d did not replace the output"
[ -L "$O/link" ] || fail "-d replaced the link"
case $(ls -l "$O/keep") in -rw-r-----*) ;; *) fail "-d changed the permissions";; esac
echo precious > "$O/keep"
"$BIN" -m3 "$S/z.bin" "$O/keep" || fail "encode over a file"
"$BIN" -d "$O/keep" - | cmp -s - "$S/z.bin" || fail "encode over a file: round trip"
if [ "$(id -u)" -ne 0 ]; then
  echo precious > "$O/keep"; chmod 444 "$O/keep"
  "$BIN" -d "$O/ok.osr" "$O/keep" 2>/dev/null && fail "replaced a read-only file"
  only_keep "read-only"
  chmod 644 "$O/keep"
fi
"$BIN" -d "$O/ok.osr" /dev/null || fail "-d to /dev/null"
[ -c /dev/null ] || fail "/dev/null is gone"
rm -rf "$O"
set -e

echo "== numbers over 32 bits, a directory as the input =="
cli_err 'invalid -l minimum match' -m3 -l4gb "$S/z.bin" "$S/o.osr"
cli_err 'invalid -c stride' -m3 -c4294967297 "$S/z.bin" "$S/o.osr"
cli_err 'invalid -a chain depth' -m3 -a4294967297 "$S/z.bin" "$S/o.osr"
for a in "-m6" "-m1" "-d"; do
  rc=0; "$BIN" $a "$S" "$S/o.osr" 2>"$S/err" || rc=$?
  [ "$rc" -eq 3 ] && grep -q 'is a directory' "$S/err" || fail "$a directory: rc=$rc"
done

echo "v6_read: PASS"
