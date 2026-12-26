# OSREP 1.3.2

**2026-12-26.** `-m7` writes much smaller archives of data with very many small
changes, and `-mem` says when it does nothing. The archives of `-m0` to `-m6` are byte
for byte those of 1.3.1. Those of `-m7` change, but the format does not: 1.2.0 and
later read them.

## Changed

- **`-m7` keeps exact repeats from 256 bytes on**, not 512, where a region with
  changes is not worth its patches. The shorter ones became plain data, so an archive
  could be many times larger than that of `-m6`. Reported by ytool.

  | input | `-m6` | `-m7` 1.3.1 | `-m7` 1.3.2 | `-m7` after `xz -9` |
  |---|---|---|---|---|
  | 100 MB of zeros with scattered bytes | 5.0 MB | 46.1 MB | 22.1 MB | +2.8 % |
  | 154 MB of nearly equal records | 21.9 MB | 73.3 MB | 21.9 MB | -1.5 % |
  | 18 real inputs, together | not measured | 1,414 MB | 1,400 MB | -0.01 % |

  Among the real inputs, the size after xz went from -0.20 % to +0.04 %. `-m7`
  is still meant for xz or zstd behind it: without one, use `-m6`.

- **`-mem` with a method that ignores it** (`-m0`, `-m1`, `-m2`, `-m6`, `-m7`) prints
  a warning on stderr. The archive and the exit code (0) are the same as before.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86, from XP SP3 on. **macOS
support is theoretical:** this release has no macOS binary.
