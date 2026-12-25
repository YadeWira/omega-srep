# OSREP 1.1.2

**2026-12-25.** A data-safety fix for input from stdin. The archives are byte
for byte those of 1.1.1, and the formats and the API do not change.

## Fixed

- **A read error on stdin was taken for the end of the input.** With
  `osrep - out.osr < file`, if the disk or the network share failed half way,
  the archive had only the data read before the error, and the program exited
  with 0. `--verify` could not see it, because the archive itself was valid. It
  is now an error (exit 3), and no output is left. The same holds for `-d -` and
  the other modes that read stdin.

Earlier versions have this problem. **An input given by its name was never
affected**, and neither is a pipe whose writer ends normally. If you made an
archive from stdin on storage that was failing, compare its size (`osrep -i`)
with that of the original.

`-m7` is still **experimental** and its format, v8, a draft: keep the originals.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86, from XP SP3 on. **macOS
support is theoretical:** this release has no macOS binary.
