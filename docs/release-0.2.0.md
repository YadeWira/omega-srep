# OSREP 0.2.0 — `--for`: tuned for what comes next; the library writes `-m6` (pre-release)

**2026-12-24.** A trial release on the way to 1.0.0. The formats are unchanged:
any OSREP from 0.0.15 on decodes these archives, and without the new option
they are byte for byte those of 0.1.3.

## New: `--for=xz`, `--for=zstd`, `--for=zpaq`

They tune `-m6` for the program that compresses the archive afterwards. Final
sizes, against plain `-m6`:

| data | `--for=xz`, then `xz -9` | `--for=zpaq`, then `zpaq -m1` |
|---|---:|---:|
| chrome, 2 versions | -14.9 % | -22.0 % |
| node, 2 versions | -13.0 % | -16.7 % |
| gh, 3 versions | 0.0 % | -38.1 % |
| .NET, 2 versions | 0.0 % | -7.3 % |
| silesia | +0.04 % | -1.0 % |

- **`--for=zpaq`** was smaller on all eight files measured. It is for
  `zpaq -m1`.
- **`--for=xz` and `--for=zstd`** help when the same data comes back farther
  than the dictionary of the backend, such as several versions of a large
  program. Elsewhere the result is about the same (up to 0.15 % larger), so
  they are not the default. `--window=<size>` gives the real dictionary.
- **They cost more:** on chrome (373 MB), about 20 s of CPU and 840 MB of memory
  with `--for=xz`, against 8 s and 114 MB. `--for=xz -l128` takes 12 s and
  234 MB, and saves 6 %.

## New in the libraries

- **`libosrep` (API 3):** `osrep_compress()` and `osrep_compress_file()` take
  method 6, the command line's default, with `align`, `backend` and
  `window_mb`. `osrep_api_version()` tells the API at run time. The options
  structure keeps its size.
- **`osrep_m6.pas`:** `OsrepM6ParamsFor(P, obXz | obZstd | obZpaq)`. The
  parameters record has four new fields: call `OsrepM6ParamsDefault` or
  `OsrepM6ParamsFor` first, or set them to 0.

## Better

- **Decoding `-m6` takes about 17 % less CPU.**
- **Library file calls** replace an existing output only when the new one is
  complete, and leave nothing behind after an error.

## What changes for you

- `osrep -i` prints `OSREP v7` for v7 archives. It always said `OSREP v6`.
- `-l`, `-c` and `-a` over 2147483647 are an error; they used to wrap around.
- A directory as the input gives a clear error.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86. **macOS support is
theoretical:** this release was not tested on a Mac and has no macOS binary.
