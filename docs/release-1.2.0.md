# OSREP 1.2.0

**2026-12-25.** 32-bit programs work with inputs over 2 GB, the duplicate
remover takes a tenth of the memory, and the methods `-m0` to `-m5` have a
public Pascal API. v6 and v7 archives are byte for byte those of 1.1.2.

## 32 bits and memory

- **`-m1`, `-m2` and `-dup` read the input by parts** instead of holding it. A
  32-bit program takes any size (it refused 2 GiB or more), and every program
  takes less memory: for 380 MB, `-m1` went from 1,367 to 134 MB.
- **The 32-bit Windows programs can use up to 4 GB** of memory on 64-bit Windows
  (2 GB before). On 32-bit Windows the limit is still 2 GB.
- **Running out of memory is an error with a message (exit 3).** On Linux, a
  program with several threads could abort (exit 134 or 217) and leave a part
  of the archive. `-m3` to `-m5` now go on with fewer threads when the blocks
  do not fit; the archive is the same.
- **`-M` counts the lists of matches of a v6 archive.** It left them out,
  and the real use could be several times the limit. A tight limit
  may now refuse an archive that passed before. As before, it does not count
  the body of a `-dup` archive.
- `-m6` and `-m7` still keep an index that grows with the input and with a
  shorter `-l`. When it does not fit, the message says so and what to do.

## Fixed

- **A named pipe as the input made an empty archive and exited with 0** (`-m0`,
  `-m3` to `-m5`), so `osrep <(command) out.osr` lost the data. It is now an
  error (exit 3) that says to use stdin: `command | osrep - out.osr`. Earlier
  versions have this problem.
- A named pipe as the output made `osrep` wait for ever.
- `osrep_compress_file` in the library refuses an input that changes while it is
  read (`OSREP_E_IO`), as the program does.

## `-m7` and format v8 (still experimental)

- **Archives now declare their limits** before the data: the largest block, the
  largest patch area and the longest match distance. A reader knows the memory
  it needs before it starts, and refuses an archive that goes over them.
  `osrep -i` shows them.
- Blocks have 256 MiB at most.
- **The `-m7` archives of 1.1.x are still read.** 1.1.x does not read the new
  ones: it says that they need a newer OSREP (exit 4).
- v8 is **still a draft**, now the candidate to be frozen: keep the originals.

## Embedding (Pascal)

- **`osrep_v6.pas`**, new: `-m0` to `-m5`, with or without `-dup`, memory to
  memory. The same bytes as the program.
- **From file to file with little memory:** `OsrepM6DecodeStream` and
  `OsrepV6DecodeStream` read repeated data back from the output instead of
  keeping it. A 32-bit program restored 2.6 GB with 18 MB (`-m6`), 49 MB
  (`-m7`) or 30 MB (`-m1`). They take a memory limit, and a failing disk has its
  own error code, `OSREP_M6_E_IO` = 8.
- Both are in the 1.x promise (README, *Stability*). The other units are
  internal: `EncodeToStream`, `TArchiveReader` and `BuildDedup` may change, and
  `BuildDedup` did.
- Lack of memory is `OSREP_M6_E_MEM`; it was `OSREP_M6_E_ARG` in some cases.
- `OsrepM6DecMemOf` no longer believes false block headers.

Details in `docs/osrep-m6-api.md`.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86, from XP SP3 on. **macOS
support is theoretical:** this release has no macOS binary.
