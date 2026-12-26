# OSREP 1.3.1

**2026-12-26.** A limit for the distance of the repeats, functions that say how
much memory an archive needs, and a wrong error code fixed. Without the new option the
archives are byte for byte those of 1.3.0, with every method.

## New

- **`--max-distance=N`** (`-m6`, `-m7`; MB, or with `kb`/`mb`/`gb`): no repeat from
  further back than that. A reader then has to keep no more of its output,
  so decoding to a pipe takes less memory: on 700 MB of several versions of
  large programs, 23 MB instead of 211 with a limit of 64 MB. The repeats that are
  further away are lost (there, the archive went from 326 to 623 MB), so use it only when
  the reader needs it.
- The same in the C library, `osrep_options.max_distance_mb` (API 5; it was
  `reserved[0]`, so the layout does not change), and in the Pascal unit,
  `TOsrepM6Params.MaxDistance`.
- **How much memory a stream needs, as a number** (Pascal): `OsrepM6Info` and
  `OsrepM6InfoStream` for `-m6` and `-m7`, and `OsrepV6DecodeStreamMem` for the
  others. The first two also give the format version, which tells whether
  `OsrepM7Encode` had to write v7, the largest block and the longest distance.

`TOsrepM6Params` has a new field: fill it with `OsrepM6ParamsDefault` or
`OsrepM6ParamsFor` first, as the stability promise asks.

## Fixed

- **A damaged list of chunks in a `-dup` archive is reported as damage.** The
  Pascal unit could say `OSREP_M6_E_DST` ("not the original size"), and
  `osrep -i` and `OsrepV6OrigSize` could give a false size: they did not check
  the CRC of the list. Decoding did check it and always
  ended with an error.

- **Sizes where a bare number is MB** (`-b`, `-M`, `-mem`, `--window`) took a
  hexadecimal number that ends in a letter, such as `0xa`, as bytes.
- The stream functions of the `osrep_m6` unit say `OSREP_M6_E_VERSION` for a
  damaged v6 stream too, as those in memory do.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86, from XP SP3 on. **macOS
support is theoretical:** this release has no macOS binary.
