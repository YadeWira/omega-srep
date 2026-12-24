# OSREP 0.1.2 — data-loss fixes (pre-release)

**2026-12-24.** Update if you use `-m1`, `-m2`, `-dup` or the library. The
formats are unchanged, and valid archives are byte for byte those of 0.1.1.

## Fixes

- **Inputs of 2 GiB and more with `-m1`, `-m2` or `-dup` gave a wrong archive
  with exit code 0.** `--verify` also accepted it, but it decoded to other data.
  The library's `osrep_compress` (in memory) had the same defect with every
  method, and `osrep_compress_file` with methods 1 and 2 or `dedup`.
  **Archives made that way cannot be recovered: compress the originals
  again.** To check an old one, decode it and compare it with the input. The
  default method, `-m6`, and `-m0`, `-m3`, `-m4` and `-m5` without `-dup`
  were not affected on the command line.
- **`osrep -d` deleted an existing output when the archive was bad.** For
  example, `osrep -d notes.txt report.txt` lost `report.txt`. Now an
  existing output is replaced only when the new one is complete, both when
  encoding and when decoding; after any error the old file is as it was.
- **Two `-dup` restores at the same time could mix their data.** An archive with
  more than 32 MiB of unique data is restored through a temporary file, whose
  name another run could take. The file is now private to the run, and
  `--temp=<dir>` applies to it.
- **An archive with a block of 2 GiB or more decoded to an empty file with exit
  code 0.** OSREP does not write such blocks. They now decode whole.
- **Library: `osrep_compress_file` with the same path as input and output
  replaced the input** with methods 1 and 2 or `dedup`. It now returns
  `OSREP_E_IO`.

## What changes for you

- Replacing an existing output needs room for both files until the end: the
  new one is written next to it as `<name>.<pid>-<n>.tmp`. A run killed with
  SIGKILL, or a power cut, can leave that file behind.
- The old file's permissions are kept, and a symbolic link is followed. A file
  with several hard links, or of another user, is still written in place; with
  `-d` the archive is verified first.
- `-dup`, `-m1` and `-m2` use less memory: the body is no longer copied.
- If you embed `osrep_m6.pas`, add the unit `osrep_tempfile.pas`, which
  `osrep_decoder` now uses. It is in `osrep-unit-0.1.2.tar.gz`.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86. **macOS support is
theoretical:** this release was not tested on a Mac and has no macOS binary.

