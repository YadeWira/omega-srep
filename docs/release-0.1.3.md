# OSREP 0.1.3 — 32-bit data-loss fix, hostile archives (pre-release)

**2026-12-24.** Update if you use a 32-bit build (Windows x86, Linux x86) with
`-m1`, `-m2` or `-dup`, or if you decode archives you do not trust. The formats
are unchanged, and archives are byte for byte those of 0.1.2.

## Fixes

- **32-bit programs: `-m1`, `-m2` and `-dup` archived only a part of an input
  over 4 GiB, with exit code 0** (its size modulo 4 GiB). Found by the ytool
  project. **Such archives cannot be recovered: compress the originals
  again.** These methods hold the whole input in memory, so a 32-bit program
  now refuses an input of 2 GiB or more with exit code 3. `-m6`, the default,
  was not affected; 64-bit programs were not either.
- **Small forged archives no longer take gigabytes of memory or minutes of
  CPU.** The declared sizes are checked before memory is allocated for them,
  and the work that overlapping v6 matches can ask for is bounded.
- **Two `osrep` runs can write to `/dev/null` at the same time.**

## Better

- **Decoding `-m6` archives with very long repeats takes much less memory:** a
  1 GB run of zeros needs 16 MB instead of 1007. On ordinary files it is about
  the same.
- **Clearer errors:** an archive written by a newer OSREP says so, and so does a
  digest type that this version does not implement. The exit code is still 4;
  the library returns `OSREP_E_VERSION` and `OSREP_E_UNSUPPORTED`.

## What changes for you

- `--verify` now refuses archives with a digest type that OSREP does not
  implement (MD5, SHA-1, SHA-512, SipHash). It used to accept them without
  checking the digest. OSREP does not write them.
- A small valid archive can still expand to many gigabytes. For data you do not
  trust, use `-M<N>` (memory) or the library's `max_output`.

## Also

- The specifications, the README and the library guides were rewritten against
  the code.
- Every change is now built and tested automatically on Linux x86_64, x86 and
  ARM64 (emulated), and on Windows x64 and x86. A v6 fuzzer joins the v7 one.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86. **macOS support is
theoretical:** this release was not tested on a Mac and has no macOS binary.
