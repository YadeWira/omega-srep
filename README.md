# OSREP and OREP

This repository hosts two MIT-licensed products, each with its own release
line:

- **OSREP** (tags `osrep-vX.Y.Z`; `v0.0.1` to `v0.2.1` before 1.0.0): an LZ77 preprocessor for `.osr` streams with
  huge dictionaries, described first below.
- **OREP** (tags `orep-vX.Y.Z`): a one-pass streaming long-range dedup
  written for the PArc archiver as a replacement for FreeArc's REP; see
  [OREP](#orep).

## OSREP

**OSREP** is an LZ77 preprocessor for `.osr` streams, built for huge
dictionaries, deterministic output and integrity-checked files. It turns the
input into matches and literals; it is **not** an entropy coder or an
archiver. The final compression is a separate stage: a backend such as xz,
zstd or `zpaq-std`. The code is Free Pascal, with C for the hot loops, and
its license is MIT.

**Status: 1.1.2 (2026-12-25), stable since 1.0.0.** [Stability](#stability)
says what will not change in 1.x. Read [Known limits](#known-limits) before you
use it on data you cannot replace.

```sh
osrep file                      # -> file.osr (method -m6)
osrep -d file.osr               # -> file
osrep --verify file.osr         # check the CRCs without decoding
osrep -i file.osr               # sizes and header fields
tar c dir | osrep - - | xz > dir.tar.osr.xz
```

- **Methods:**
  - `-m6`, the default: long range. One index over the whole input finds
    repeats at any distance. Its defaults (`-l512 --align=16`) are for a
    backend such as xz, zstd or `zpaq -m5`. Use `--for=zpaq` in front of
    `zpaq -m1` (`-l64 --align=1` up to 0.1.3), `--for=xz` or `--for=zstd` for
    several versions of large programs, and `-l32 --align=1` without a backend.
  - `-m7`, **experimental** (since 1.1.0): as `-m6`, and it also finds repeats
    with changes inside, such as several versions of a program. With xz -9
    behind, two versions of Chrome end 24 % smaller than with `-m6`, and files
    of other kinds about the same. It takes about twice the time and up to
    three times the memory to compress.
  - `-m3`, `-m4`, `-m5`: LZ77 inside each block (greedy, lazy, deeper).
  - `-m1`, `-m2`, `-dup`: remove duplicate chunks, cut by content.
  - `-m0`: store.
- **Formats:** two of its own. `-m6` writes **v7** (`OSR7`, frozen since
  0.0.15); the other methods write **v6** (`OSR6`, frozen since 2026-12-24).
  `osrep` and `libosrep` read both. `-m7` writes **v8** (`OSR8`), which is a
  **draft**: a later version may not read the archives of this one. Keep the
  originals. OSREP does not read or write SREP's formats.
- **Integrity:** a CRC-32C in every part of the archive and a VHASH-128
  digest per block, checked when decoding.
- **Deterministic:** the same input and options give the same archive, on
  every platform and with any number of threads (`-t`).
- **srep's command lines:** many of srep's spellings are accepted. The whole
  command line is described in `spec/cli.md`.
- **For other programs:** a C library, a 7-Zip plugin and Pascal units to
  link in; see [Library](#library).

Measurements against SREP, REP and Omega SREP are in `docs/scoreboard.md`,
each with its date. What changed in each version is in
`docs/release-<version>.md`.

### Platforms

| platform | how it is tested |
|---|---|
| Linux x86_64 | natively |
| Linux x86 | cross-built, run natively |
| Linux ARM64 | cross-built, run under qemu |
| Windows x64 and x86 | cross-built, run on Windows 10, 7 SP1 and (x86) XP SP3, and under Wine |
| macOS ARM64 | **theoretical support: not tested.** The code is meant to build there; 1.1.2 has no macOS binary |

### Stability

For every 1.x release:

- **Archives:** v6 and v7 are always read. Both formats are frozen. v8 and
  `-m7` are experimental and outside this promise until v8 is frozen.
- **Command line:** the options and exit codes in `spec/cli.md` keep their
  meaning. New ones may be added.
- **C library:** the functions of `include/osrep.h`, their error codes and the
  layout of `osrep_options` do not change. New functions may be added, and new
  fields only in its `reserved` words.
- **Pascal units:** the same for the interfaces of `osrep_m6.pas` (`-m6`) and
  `osrep_v6.pas` (`-m0` to `-m5`, since 1.2.0), for `OsrepRunArgs` and `osrep_run` in `osrep_cli.pas`, and for `OsrepSetHooks` and
  `OsrepClearHooks` in `osrep_format.pas`. `TOsrepM6Params` and
  `TOsrepV6Params` may grow: fill them with `OsrepM6ParamsDefault`,
  `OsrepM6ParamsFor` or `OsrepV6ParamsDefault` first. Everything else in the
  units is internal and may change in any version: `TEncoderOptions`,
  `EncodeToStream`, `TArchiveReader` and `BuildDedup` among them.

**Not promised:** that two versions write the same bytes for the same input and
options. One version does, on every platform; a later one may compress better.
The wording of messages may change too.

### Known limits

- **Archives made before 0.1.2 with `-m1`, `-m2` or `-dup` from an input of
  2 GiB or more are wrong**, although the exit code was 0. Compress the
  originals again. The 32-bit programs did the same up to 0.1.2 from 4 GiB
  on; from 0.1.3 to 1.1.2 they refused 2 GiB or more, and now take any size. `-m6`, `-m0` and `-m3` to `-m5` were not
  affected.
- **Memory:** up to 1.1.2, `-m1`, `-m2` and `-dup` held the whole input; now
  they read it by parts. Decoding `-m6`
  archives keeps the data that later matches need, which grows with inputs
  that have many distant repeats. `-d -M<N>` sets a limit.

The full list is at the end of `spec/cli.md`.

## OREP

**OREP** (`src/orep/`, `src/c/orep_core.c`) is a one-pass **streaming**
long-range dedup that runs in front of a backend compressor. It was written
for PArc as a clean-room MIT replacement for FreeArc's REP, with its own
stream format (`spec/orep-format.md`, version 4, frozen on 2026-11-21).

- **Status: orep-v0.0.15 (pre-release, 2026-12-25).** PArc uses it as its
  long-range stage. The stream format 4 is frozen and pinned by
  `tests/fixtures/orep4/`.
- **API:** a zlib-style Pascal unit (`OrepEnc*`/`OrepDec*`, in/out buffers,
  no callbacks) plus memory-to-memory calls; the decoder can hand out its
  output in place (`OrepDecPeek`/`OrepDecSkip`) and be reused
  (`OrepDecReset`); the decoder is bounded on corrupt input.
- **Threads:** the encoder searches with a pipeline of segments on up to N
  threads, with hooks so a host can lend and take back threads from its own
  budget. The stream is the same with any thread count and on every
  platform.
- **Against REP inside PArc** (OREP 0.0.9, measured 2026-11-20, 11 inputs,
  `-m1`…`-m9`, 1 and 4 threads): the total of every level is smaller than REP's (−0.02 to
  −0.19 %) and only 13 of 198 cases are larger, all by under 0.05 %.
  Compression time ties or wins, including TILIN.tar `-m1` with 4 threads
  (5.71 s, like REP, with less CPU); the decoder stage alone ties REP.
- **Platforms:** Linux x86_64, x86 and ARM64; Windows x64 and x86 (tested on
  Windows 10, 7 and XP). macOS ARM64 support is theoretical: not tested.
- **Docs:** `docs/orep.md` (design, in Spanish), the release notes
  `docs/release-orep-0.0.1.md` … `docs/release-orep-0.0.15.md`, and the wiki
  page *OREP*.

## Library

`libosrep` is a shared library with a C interface (`include/osrep.h`), over
the same code as the command line:

- `osrep_compress()` and `osrep_decompress()` in memory, and the same with
  files (`osrep_compress_file()`, `osrep_decompress_file()`). They write v6
  (methods 1 to 5, default `-m3`), v7 (method 6, since 0.2.0) or v8
  (method 7, experimental, since 1.1.0) and read the three. For the same options
  the archive is byte for byte the command line's.
- `osrep_run(argc, argv, in, out, err)`: the whole command line as a
  function, `-m6` included.

```sh
src/lib/build.sh build/lib          # build/lib/libosrep.so (osrep.dll)
cc -Iinclude src/lib/test_lib.c -Lbuild/lib -losrep -o test_lib
./tests/lib.sh                      # C ABI, corpus, threads, CLI comparison
./tests/lib_run.sh                  # osrep_run()
./tests/lib_7z.sh                   # 7-Zip: -m0=OSREP and OSREP+LZMA2
```

`libosrep` is also a **7-Zip codec plugin**, the method `OSREP`, as `pja.so`
is for PJA. Put the library in 7-Zip's `Codecs/` folder (or run the test,
which builds a private copy) and use:

```sh
7z a -m0=OSREP -m1=LZMA2 files.7z files/     # 7-Zip-zstd: -m1=zstd
7z x files.7z                                # needs the plugin
```

OSREP is the preprocessor; LZMA2 (or zstd on 7-Zip-zstd) is the final coder.
The method ID `03 7F 03` is the experimental slot until 7-Zip assigns one.

A Free Pascal program can link OSREP in without the library:
`src/pascal/osrep_m6.pas` is `-m6` (and `-m7`) from memory to memory
(`docs/osrep-m6-api.md`), and `src/pascal/osrep_cli.pas` is the command line
(`OsrepRunArgs`). `scripts/build_osrep_unit.sh` packages both.

`docs/osrep-library.md` (in Spanish) has the details of the library and the
integration plan.

## Where it comes from

OSREP is new code, not a continuation of a codebase. The method and the format
have a history:

- **SREP** — Bulat Ziganshin's huge-dictionary LZ77 **preprocessor**
  (2009–2014, frozen at 3.93a): it produced a match stream for a backend
  compressor; it was never a complete compressor by itself.
- **Omega SREP** — the previous project (1.0–3.0.0) that made a Free Pascal
  port of SREP and designed the v6 container. OSREP keeps the v6 format and
  the lessons, but the implementation is a clean-room rewrite. Omega SREP
  stays in `main` and in the tags up to `v3.0.0` as legacy; it is **not**
  covered by OSREP's MIT license, and its code must not be mixed with this
  branch.

OSREP reads the v6 archives written by Omega SREP 3.0.0
(`tests/fixtures/v6/`), but it does not depend on it to build or run.

## Layout

```
spec/        cli.md, format-v6.md, payload.md, format-v7.md, orep-format.md
             (normative); format-v8.md (draft)
include/     osrep.h, the C interface of libosrep
src/pascal/  formats, encoder, decoder, command line, embeddable -m6 unit
src/c/       match finders, chunkers, CRC-32C, VHASH, OREP's core
src/lib/     libosrep, the 7-Zip plugin, their build and tests
src/orep/    OREP: the unit and its command line
scripts/     cross builds and release packages
tests/       test scripts, corpus generator, pinned archives, fuzzers
tools/       scoreboard and zpaq comparison tools
docs/        release notes, measurements, design notes (partly in Spanish)
```

The C code of the encoder and the decoder has a Pascal reference: `osrep`
built with `-dOSREP_NO_NATIVE` needs no C and writes the same archives.

## Clean room

The implementation is written from `spec/` and `tests/fixtures/` only. The
rules for the implementation session are in `CLEAN-ROOM.md`; the plan is
`docs/clean-room-plan.md`.
