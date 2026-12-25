# OSREP 1.1.1

**2026-12-25.** For the 32-bit programs with large inputs. The archives are
byte for byte those of 1.1.0, and the formats and the API do not change.

## Fixed

- **32-bit programs, `-m6` and `-m7`, an index of 4 GiB or more:** the program
  reserved only a part of the memory and stopped with "Access violation"
  (exit 3). It now refuses the input before reading it, and says how much
  memory the index takes. This is what a 32-bit program refuses:

  | `-l` | input over |
  |---|---|
  | 32 | 4 GiB |
  | 64 | 8 GiB |
  | 128 (default of `-m7`) | 16 GiB |
  | 512 (default of `-m6`) | 64 GiB |

  Use a longer `-l` or the 64-bit program: the archive is the same in both.
- **Not enough memory for the index**, on any platform, is now said at the
  start, with its size. A 32-bit Windows program has 2 GB in all, so this
  happens there with inputs smaller than those above.

This applies to `libosrep` and `osrep_m6.pas` too; they return their
out-of-memory error, as before.

`-m7` is still **experimental** and its format, v8, a draft: keep the originals.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86, from XP SP3 on. **macOS
support is theoretical:** this release has no macOS binary.
