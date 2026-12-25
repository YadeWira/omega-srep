#!/bin/sh
# Package the embeddable -m6 API (src/pascal/osrep_m6.pas) for programs that
# vendor it (PArc): the Pascal units it needs, the C sources, the C objects
# for each target, LICENSE, VERSION and a README.
#
#   scripts/build_osrep_unit.sh <out dir>   -> <out>/osrep-unit-<ver>.tar.gz
#
# The objects are freestanding (no libc calls; checked with nm).  A build
# with -dOSREP_NO_NATIVE needs no object at all (all Pascal, same streams).
set -eu
OUT=${1:?usage: build_osrep_unit.sh <out dir>}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
VER=$(sed -n "s/.*OsrepProductVersion *= *'\(.*\)';.*/\1/p" "$ROOT/src/pascal/osrep_format.pas")
NAME=osrep-unit-$VER
D=$OUT/$NAME
rm -rf "$D"
mkdir -p "$D/src/pascal" "$D/src/c" "$D/obj"
UNITS="osrep_m6 osrep_v6 osrep_cli osrep_encoder osrep_near osrep_decoder osrep_dedup osrep_tempfile osrep_format osrep_crc osrep_vhash osrep_aes"
CSRC="osrep_lr osrep_match osrep_cdc osrep_vhash_nh osrep_crc_native"
for u in $UNITS; do cp "$ROOT/src/pascal/$u.pas" "$D/src/pascal/"; done
for c in $CSRC; do cp "$ROOT/src/c/$c.c" "$D/src/c/"; done
cp "$ROOT/LICENSE" "$D/"
FLAGS="-O3 -fno-builtin -fno-stack-protector -fno-asynchronous-unwind-tables"

objs() { # objs <target> <cc> [flags]
  t=$1 cc=$2; shift 2
  mkdir -p "$D/obj/$t"
  for c in $CSRC; do
    # shellcheck disable=SC2086
    $cc $FLAGS "$@" -c "$ROOT/src/c/$c.c" -o "$D/obj/$t/$c.o"
    if nm "$D/obj/$t/$c.o" | grep -q ' U '; then
      echo "$t/$c.o calls out:"; nm "$D/obj/$t/$c.o" | grep ' U '
      exit 1
    fi
  done
}
# Each object also goes flat into obj/ with the target in its name, and the
# packaged units pick theirs at compile time (below): one -Fo<pkg>/obj for
# every target.
flat() { # flat <target>
  for c in $CSRC; do cp "$D/obj/$1/$c.o" "$D/obj/$c-$1.o"; done
}
objs linux-x86_64 gcc -fno-pic
objs linux-x86 gcc -m32 -fno-pic
objs linux-arm64 aarch64-linux-gnu-gcc
objs win64 x86_64-w64-mingw32-gcc
objs win32 i686-w64-mingw32-gcc
for t in linux-x86_64 linux-x86 linux-arm64 win64 win32; do flat "$t"; done
# the packaged units: {$L osrep_X.o} becomes a choice by target, with the
# plain name for any other target (compile src/c for it)
for u in $UNITS; do
  awk '
    /^\{\$L osrep_[a-z_]+\.o\}$/ {
      o = substr($0, 5, length($0) - 7)
      print "{$if defined(CPUX86_64) and defined(LINUX)}{$L " o "-linux-x86_64.o}"
      print "{$elseif defined(CPUI386) and defined(LINUX)}{$L " o "-linux-x86.o}"
      print "{$elseif defined(CPUAARCH64) and defined(LINUX)}{$L " o "-linux-arm64.o}"
      print "{$elseif defined(CPUX86_64) and defined(WINDOWS)}{$L " o "-win64.o}"
      print "{$elseif defined(CPUI386) and defined(WINDOWS)}{$L " o "-win32.o}"
      print "{$else}{$L " o ".o}{$endif}"
      next
    }
    { print }
  ' "$D/src/pascal/$u.pas" > "$D/src/pascal/$u.pas.tmp"
  mv "$D/src/pascal/$u.pas.tmp" "$D/src/pascal/$u.pas"
done

cat > "$D/VERSION" <<EOF
OSREP $VER, embeddable APIs (osrep_m6.pas, osrep_v6.pas) and command line (osrep_cli.pas), stream formats .osr v6 and v7 (frozen) and v8 (-m7, a draft)
EOF
cat > "$D/README.md" <<'EOF'
# OSREP embeddable -m6 API

`src/pascal/osrep_m6.pas` is OSREP's long-range method (`-m6`) memory to
memory: `OsrepM6Encode` writes a standard `.osr` v7 stream (the `osrep` CLI
decodes it, and this unit decodes the CLI's), `OsrepM6Decode` writes the
original in place into a buffer of its exact size. See the unit's header
and `TOsrepM6Params`.

`src/pascal/osrep_v6.pas` (since 1.2.0) is the same for `-m0` to `-m5`, with or
without `-dup`: `OsrepV6Encode` and `OsrepV6Decode`, stream format v6. It also
needs `osrep_dedup.pas` and `osrep_cdc.o`.

Build: put `src/pascal` on the unit path (`-Fu`) and `obj` on the object
path (`-Fo`), the same for every target: the units pick the objects of the
target they are compiled for (`osrep_lr-linux-x86_64.o`, ...-win32.o) for
linux-x86_64, linux-x86, linux-arm64, win64 and win32. For another target
compile `src/c/*.c` with `-O3 -fno-builtin -fno-stack-protector` (they call
nothing from libc) and put them, with their plain names (`osrep_lr.o`), on
the object path. `obj/<target>/` still has each target's objects under
their plain names, as before.
With `-dOSREP_NO_NATIVE` the units are all Pascal and need no object: the
streams are byte for byte the same, slower.

Memory: `OsrepM6EncMem` and `OsrepM6DecMem` (besides the input and output
buffers). Threads: `TOsrepM6Params.Threads` (default 1: only the calling
thread; 0: one per CPU, up to 8) speeds up `OsrepM6Encode`; the stream is
the same for any value. On Unix the program needs `cthreads` first in its
uses clause; without it the search stays on the calling thread. Decoding
uses one thread. In a static Linux executable the threads of Free Pascal
crash: compile with `-dOSREP_NO_THREADS`, and everything stays on the calling
thread.

Progress and cancellation: `OsrepSetHooks` and `OsrepClearHooks`, in
`osrep_format.pas`.

## The command line in the program: `osrep_cli.pas`

`OsrepRunArgs(Args, InH, OutH, ErrH, CloseHandles)` runs one `osrep`
command line (without the program name) in the calling process: "-" is
`InH`/`OutH` (POSIX descriptors, Windows HANDLEs; -1 = the process's own),
the messages go to `ErrH`, and it returns the CLI's exit code (0, 2 command
line, 3 I/O or memory, 4 damaged data) without ending the process. The
bytes are the `osrep` program's with the same arguments. `osrep_run` is the
same with C arguments (libsrep's `srep_run` form, UTF-8 strings); it closes
the handles it was given. Each call keeps its state to itself, frees what
it allocated and stops the threads it started (`-m6 -tN`), so calls may run
at the same time; on Unix the program uses `cthreads` first, and ignores
SIGPIPE if it writes to pipes. It uses the same objects plus
`osrep_cdc.o` (`-dup`, `-m1`, `-m2`).

License: MIT (`LICENSE`).
EOF
(cd "$OUT" && tar czf "$NAME.tar.gz" "$NAME")
echo "$OUT/$NAME.tar.gz"
