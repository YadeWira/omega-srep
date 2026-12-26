# The `osrep` command line

**Normative.** This describes the command line of OSREP 1.3.1. The library
function `osrep_run()` and the Pascal unit `osrep_cli.pas` are the same code,
so all of it holds for them, except where it says "the program".

OSREP is a **preprocessor**. An `.osr` file holds matches and literals, not
entropy-coded data; a backend (xz, zstd, zpaq, an archiver) does the final
compression. "Compress" below means "write the `.osr`".

The texts of messages are not part of this contract; the options, the output
of `-i` and the exit codes are.

## Invocation

```
osrep [-m0..-m7] [options] <input> [<output>]     compress
osrep -d [options] <archive> [<output>]           decompress
osrep --verify [options] <archive>                check without decoding
osrep -i <archive>                                show the header's data
osrep --version | -V
osrep --help | -h
```

- With a file name and no mode, it compresses.
- Options and names may come in any order. One mode and one method per
  command line; `-m<N>` counts as the compress mode. `--version` and `--help`
  act as soon as they are read and exit with 0.
- An unknown option is an error (2). The options that are accepted without
  effect are listed under "srep's spellings".
- Encoder options with `-d`, `--verify` or `-i` are an error (2).

### Names

- Input `-` is stdin and output `-` is stdout.
- Without an output name:
  - compress: `x` gives `x.osr`;
  - `-d`: `x.osr` gives `x` (the suffix in any case), and any other name `x`
    gives `x.out`;
  - with stdin as the input, stdout.
- With no names at all, and stdin and stdout both a pipe or a file (not a
  terminal or a device such as `/dev/null`), it compresses stdin to stdout,
  or with `-d` decompresses it.

### Input rules

- **The input is already an `.osr`** (v6, v7 or v8, by its first four bytes, also
  on stdin): error 2, unless `--recompress` is given.
- **The input changes while it is compressed** (its size or modification time
  differs at the end): error 3, and the output is deleted.
- **stdin** is copied to memory up to 32 MiB, and beyond that to a temporary
  file, since both encoding and decoding need to go back in their input. The
  file goes to `--temp=DIR` or the system's temporary directory. The system
  deletes it even if the process dies.

### Output rules

- **The output is the input itself**, under any name (a link, another path,
  another case on Windows): error 2, before anything is read or written.
- **An existing output file is replaced without asking, but only when the new
  one is complete** (since 0.1.2). The new one is written next to it as
  `<name>.<pid>-<n>.tmp` and then takes its name and permissions, so both need
  room until the end. A symbolic link is followed. A file with several hard
  links or of another user, or in a folder where no file can be created, is
  written in place; `-d` then verifies the archive first. A file that cannot
  be written is error 3.
- **When a compress or `-d` fails**, what it wrote is deleted. What went to
  stdout cannot be undone.
- The program (not the library) also deletes it when it is ended by Ctrl+C,
  SIGTERM or SIGHUP (Windows: Ctrl+C, Ctrl+Break, closing the console). After
  SIGKILL or a power cut the `.tmp` file can stay.
- The program reopens a closed stdin, stdout or stderr on the null device
  before anything else.

## Methods

| method | what it does | format |
|---|---|---|
| `-m0` | stores the blocks | v6 |
| `-m1` | removes duplicate chunks (fixed-window chunker), stores the rest | v6 |
| `-m2` | removes duplicate chunks (order-1 chunker), stores the rest | v6 |
| `-m3` | LZ77 inside each block, greedy | v6 |
| `-m4` | as `-m3`, with one-byte lazy matching | v6 |
| `-m5` | as `-m4`, with twice the `-a` depth (at most 256) | v6 |
| `-m6` | long range: repeats at any distance in the input | v7 |
| `-m7` | as `-m6`, and repeats with changes inside. Since 1.1.0 | v8 |

**Default: `-m6`.** With `-dup` and no method it is `-m3`.

There is no option to choose the format: the method decides it. OSREP does
not write or read SREP's containers.

- **`-m1`** cuts where a 48-byte rolling hash is under 2^64 / 8192, between
  4,096 and 520,192 bytes per chunk.
- **`-m2`** cuts with zpaq's order-1 hash (about 64 KiB on average), with the
  same limits.
- **`-dup`** removes duplicate chunks before the method: with the chunker of
  `-m1` for `-m1` and that of `-m2` for the rest. `-m1` and `-m2` imply it.
  It does not combine with `-m6` or `-m7` (error 2). `-d` restores the input by
  itself.
- **`-m6`** is meant for a backend behind it. For xz, zstd or `zpaq -m5` use
  its defaults or `--for`; for `zpaq -m1`, `--for=zpaq`; without a backend,
  `-l32 --align=1`. `-a` and `-mem` have no effect on it.
- **`-m7`** is for several versions of a program or of a file, with xz or zstd
  behind it. It keeps a repeat with changes only when that is estimated to end
  smaller after the backend, so the `.osr` itself may be larger than that of
  `-m6`: compare the final sizes. `-l64` finds a little more, for about 25 %
  more time and up to twice the memory. Without a backend use `-m6`. Its
  format, v8, is frozen since 1.3.0 (`format-v8.md`). It is read by 1.2.0 and
  later; the `-m7` archives of 1.1.x were a draft, which only 1.1.x and 1.2.0
  read (later versions: error 4).

## Encoder options

Sizes take `k`/`kb`, `m`/`mb`, `g`/`gb` (powers of 1024, any case) or `b` for
bytes. Numbers are decimal, or hexadecimal with `0x`; a final `b` is always the
suffix (`0x1b` is 1 byte, `0x1bmb` is 27 MB). `-t`, `-b`, `-l`, `-c`
and `-a` are recognised only when a digit follows the letter.

| option | default | meaning |
|---|---|---|
| `-b<N>` | 8 MiB, 32 MiB with `-m7` | block size. A bare number is **megabytes**. At least 4 KiB, under 2 GiB |
| `-l<N>` | 512 with `-m6`, 128 with `-m7`, else 4 | minimum match, in bytes. Under 4 means 4; with `-m6` and `-m7`, under 32 means the default |
| `-c<N>` | 1 | `-m3`..`-m5`: insert one position in N. `-m6`, `-m7`: index a window every N bytes; 1 means the default, `-l / 2` |
| `-a<N>[/M]` | 16 | hash chain depth, `-m3`..`-m5`. `M` is ignored |
| `-t<N>` | 0 | threads: 0 is one per CPU up to 8; more than 64 means 64 |
| `-mem<N>`, `-mem=<N>` | no limit | memory budget, `-m3`..`-m5`. A bare number is megabytes |
| `--align=<N>` | 16 | `-m6`, `-m7`: match lengths are multiples of N (1 to 4096) |
| `--for=<xz\|zstd\|zpaq>` | off | `-m6` tuned for the program that comes after; see below (since 0.2.0) |
| `--window=<size>` | 64mb, 128mb | the dictionary of that xz, or of that zstd; a bare number is MB |
| `--max-distance=<size>` | no limit | `-m6`, `-m7`: no repeat from further back than this; a bare number is MB (since 1.3.1) |
| `--seed=<N>` | 0 | number the digest's seed is made from |
| `-hash-` | | no digest; also `-hash=none` |
| `-hash=<name>` | `vhash` | `vhash`, `vmac` and `on` are VHASH-128; `none` and `-` are no digest |
| `-dup` | off | remove duplicate chunks first |
| `--recompress` | off | accept an input that is an `.osr` |

`-c` is not srep's `-c`: there it is the length of the dictionary's chunks.

**Threads.** The archive is the same byte for byte with any `-t`. `-m0` to
`-m5` encode whole blocks at the same time. `-m6` hashes the input in
parallel and picks the matches on one thread; `-m7` also extends and prices
the repeats in parallel.

**Distance limit.** With `--max-distance` a reader never needs more than that
much of the output it already wrote. `-d` to a pipe then takes less memory:
at most about the limit, two blocks, the patches of one, and 8 MB for each GiB
of the original (130 MB at most). It does not
change what the encoder takes, and repeats that are further away are lost: on
700 MB with several versions of large programs, 64 MB took the memory to decode
from 211 to 23 MB and the archive from 326 to 623 MB. It is error 2 with the
other methods, whose repeats stay in a block. `-i` shows the longest distance of
a v8 archive.

**Memory budget.** `-mem` rounds the block size down to a power of two and
halves it, to 64 KiB at the least, until 8 threads fit in the budget. It then
runs as many threads as fit. The block does not depend on `-t`, so the
archive does not either. A budget too small for one thread with a 64 KiB
block is an error (2). It counts the tables of `-m3` to `-m5`, not the input
that `-dup` holds. It has no effect with the other methods: a warning on stderr
says so since 1.3.2, and the exit code is still 0.

## Decoder options

`-M<N>` (with `-d` or `--verify`; a bare number is megabytes) sets a memory
limit for decoding. `-mem<N>` with `-d` or `--verify` means the same, as in
srep; `-M` wins if both are given.

- An archive that needs more is refused with exit code 3. v7 and v8 are measured
  before anything is written. v6 stops at the first block or window that
  passes the limit, so stdout may already have data.
- It counts the decoding buffers: the kept pages, the window and the block.
  It does not limit the size of the output, nor count a `-dup` body.
- `--verify` accepts it, but needs little memory and never applies it.

## Options for both

| option | meaning |
|---|---|
| `--temp=<DIR>` | directory for the copy of stdin. A missing directory is an error (2) |
| `-v`, `-v1` | at the end, one line on stderr with the sizes, the time and the speed |
| `-v2` | also a progress line on stderr, every half second |
| `-v0` | nothing (the default) |
| `-delete` | delete the input after success |

- `-v` never changes the output. `--verify` and `-i` ignore it. The line is
  `OSREP: <in> -> <out> bytes (<pct> %), <s> s, <rate> MiB/s`, where `<pct>`
  is the size of the archive relative to the plain data, and the rate is that
  of the plain data. The progress line is rewritten in place with a carriage
  return.
- `-delete` works with compress and `-d`, and needs named files. After a
  compress the archive is first decoded and compared with the input byte for
  byte; if they differ, the input is kept and the exit code is 3.

`-align=`, `-seed=`, `-temp=`, `-recompress` and `--delete` are also
accepted.

## srep's spellings

Accepted so that a srep command line runs:

| spelling | effect |
|---|---|
| `-m0f`..`-m5f`, `-m0o`..`-m5o` | `-m0`..`-m5` |
| `-mx` | `-m5` |
| `-V`, `--decompress`, `--info` | `--version`, `-d`, `-i` |
| `-s-` | `-v0` |
| `-s`, `-s+`, `-s<X.Y>` | `-v2` |
| `-s<N>`, `-rem...`, `-ia`, `-ia-`, `-mmap`, `-slp`, `-slp+`, `-slp-`, `-pc[N]` | none: accepted and ignored |

Any other srep option is unknown (error 2): for example `-ia+`, `-index=`,
`-nommap`, `-bar`, `-v3`, `--format=`.

## `--verify`

Checks the structure and every CRC without decoding. It does not recompute
the digests or rebuild the data (`format-v6.md` §2.3, `format-v7.md`). It
prints nothing when the archive is good; the exit code tells.

## `-i`

Prints one `key=value` per line on stdout after a first line, with no paths:

```
OSREP v7
blocks=N
max_match=N
original_size=N
restored_size=N
stat_size=N
meta_size=N
hash_id=N
hash_size=N
max_origsize=N
max_patch_bytes=N
max_distance=N
```

- The first line has the format of the archive, `OSREP v6`, `OSREP v7`
  or `OSREP v8`. Up
  to 0.1.3 it was always `OSREP v6`.
- `max_match` is the header field where OSREP writes its block size.
- `restored_size` appears only in archives with a dup meta. It is the size of
  the input, and `original_size` is then that of the deduplicated body.
- `stat_size` is the size of the match records (v6) or of the match table
  (v7 and v8).
- `max_origsize`, `max_patch_bytes` and `max_distance` appear only for v8: the
  limits that the archive declares (`format-v8.md`).
- `-i` checks the header, the footer and, in v7 and v8, the match table. It does not
  read the blocks.

## Exit codes

| code | meaning |
|---:|---|
| 0 | success |
| 2 | command line error |
| 3 | input/output error, out of memory, or over the `-M` limit |
| 4 | damaged data, or not an archive this version reads |

A program ended by a signal has the signal's own status; on Windows, 130.

An archive in a later format (`OSR9`, or a v8 one with a critical extension)
gives 4 and a message that says
a newer OSREP wrote it; a digest type this version lacks also gives 4.

## `--version`

Prints `OSREP <version> (<date>)`. This is the version of the program, not of
the format. The changes of each version are in `docs/release-<version>.md`.
1.0.0 is the first stable release: in 1.x the options and exit codes of this
document keep their meaning (README, *Stability*).

## `--for`

The archive is an ordinary v7 one, which any version from 0.0.15 on decodes.
Only `-m6` takes it (error 2 with another method).

- **`--for=xz`** (for `xz -9`) and **`--for=zstd`** (for `--long=27`): the
  defaults, plus shorter repeats, down to 32 bytes, when the source is farther
  back than the dictionary of the backend. `--window` gives another size.
  `-l<N>` is then the shortest repeat, 32 or more: `-l128` takes about the CPU
  of the default. They only help when the same data comes back farther than the
  dictionary, such as several versions of a large program; on other data the
  result is about the same (up to 0.15 % larger in the tests) and costs more.
- **`--for=zpaq`** (for `zpaq -m1`): `-l64 --align=1`, plus repeats of 16 bytes
  or more at the same distance as the match before. Smaller in every test.
- `--align` replaces the alignment of all the matches.

Memory grows with the input: about 840 MB for 373 MB of input with `--for=xz`,
234 MB with `-l128` too, and 114 MB without `--for`. Measurements are in `docs/benchmarks.md`.

## Known limits

- **`-m1`, `-m2` and `-dup`** up to 0.1.1 wrote a wrong archive, with exit code
  0, from 2 GiB of input on; 32-bit programs up to 0.1.2, from 4 GiB on. Up to
  1.1.2 they held the whole input in memory, and a 32-bit program refused 2 GiB
  or more. Since 1.2.0 they read the input twice, by parts, and take about 100
  bytes of memory for each chunk (8 to 64 KiB on average).
- **A 32-bit program has little address space**: 2 GB on 32-bit Windows and, since
  1.2.0, 4 GB on 64-bit Windows (2 before), as on Linux. `-m3` to `-m5` use
  fewer threads there when the blocks are large, and when memory runs out; the
  archive is the same.
- **`-m6` and `-m7` keep an index in memory** that grows with the input and with
  a shorter `-l`. A 32-bit program refuses (exit 3) one of 4 GiB or more: inputs
  over 4 GiB with `-l32`, 8 GiB with `-l64`, 16 GiB with `-l128`, 64 GiB with
  `-l512`; with 2 GB in all it runs out before. Up to 1.1.0
  it stopped with an access violation.
- **stdin and read errors**: up to 1.1.1, an error while reading stdin (a failing
  disk or network share behind `osrep - out < file`) was taken for its end, and
  the archive had only the data read before it, with exit code 0. It is now
  error 3. Inputs given by name were never affected.
- **A named input must have a size:** a pipe or a device is error 3; give it on
  stdin (since 1.2.0). The output can be a pipe or a device.
- **`-m7`** takes blocks (`-b`) of 256 MiB at most; more is error 2 (since 1.2.0).
- **`--verify` does not rebuild the data**: `-d` can still refuse an archive
  that it accepts.
- **`-l`, `-c` and `-a`** go up to 2147483647; more is error 2.
- **The input is one file.** A directory is refused (exit 3).
