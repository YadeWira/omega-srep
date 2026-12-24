# OSREP 1.0.0

**2026-12-24.** The first stable release. OSREP is a preprocessor for huge
dictionaries: it removes long repeats at any distance, and a compressor such as
xz, zstd or zpaq does the rest.

```sh
osrep big.tar big.osr && xz -9 big.osr
osrep -d big.osr big.tar
```

Archives are byte for byte those of 0.2.1.

## What stays the same in 1.x

- **Archives:** formats v6 and v7 are frozen and will always be read.
- **Command line:** options and exit codes keep their meaning.
- **C library and Pascal units for embedders:** existing functions and structures do
  not change; new ones may be added.

Not promised: that a later version writes the same bytes. It may compress better.
The full text is in the README, *Stability*.

## What it has

- **`-m6`, the default:** long-range search over the whole input, on several
  threads. `--for=xz`, `--for=zstd` and `--for=zpaq` tune it for the program that
  comes next.
- **`-m0` to `-m5` and `-dup`:** store, chunk deduplication and LZ77 by blocks.
- **Checked data:** a CRC-32C in every part and a digest per block.
- **The same archive** on every platform and with any number of threads.
- **For other programs:** `libosrep` (C, also a 7-Zip plugin) and Pascal units,
  with progress and cancellation in the units.

## Since 0.2.1

- The 7-Zip plugin reports its version with the major number (10000).
- The stability promise above.

## If you come from an older version

- **Archives made before 0.1.2 with `-m1`, `-m2` or `-dup` from 2 GiB or more
  are wrong**, although the exit code was 0. Compress the originals again. The
  32-bit programs up to 0.1.2 did the same from 4 GiB on.
- The tags of stable releases start with `osrep-`. `v1.0.0` to `v3.0.0` in this
  repository belong to Omega SREP, the previous project.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86, from XP SP3 on. **macOS
support is theoretical:** this release was not tested on a Mac and has no macOS
binary.
