# OSREP 1.0.1

**2026-12-25.** A fix for `--for=xz` and `--for=zstd`. The formats, the options
and the library interface are unchanged, and archives of 1.0.0 are right: there
is no need to make them again.

## Fixed

- **`--for=xz` and `--for=zstd` could take a near repeat for a far one.** The
  finder compared the source of one repeat with the destination of another, so
  it sometimes kept a short repeat that the next compressor finds by itself.
  Archives always restored correctly; sizes change very little (Chrome, two
  versions: -0.02 % with xz, +0.01 % with zstd).
- **For programs that build the Pascal units with overflow checks (`-Co`):** the
  same mistake could stop the encoder with an arithmetic overflow. Reported by
  the author of loly.

Without `--for=xz` or `--for=zstd`, archives are byte for byte those of 1.0.0.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86, from XP SP3 on. **macOS
support is theoretical:** this release has no macOS binary.
