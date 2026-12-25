# OSREP 1.1.0

**2026-12-25.** Adds `-m7`, an **experimental** method for several versions of
the same program or file. Nothing else changes: `-m6` is still the default, and
the other methods write byte for byte the archives of 1.0.1.

## New: `-m7` (experimental)

`-m6` finds exact repeats. `-m7` also finds repeats **with changes inside** and
stores only the differences.

```sh
osrep -m7 versions.tar versions.osr && xz -9 versions.osr
```

Final size against `-m6`, on 2026-12-24:

| data | with `xz -9` | with `zstd -19 --long=27` |
|---|---|---|
| Raspberry Pi firmware, 6 versions | -41.8 % | -42.2 % |
| WebKit, 2 versions | -36.7 % | -23.2 % |
| Chrome, 2 versions | -23.6 % | -23.8 % |
| Node, 2 versions | -20.2 % | -10.9 % |
| numpy, 4 versions | -12.2 % | -13.3 % |
| silesia | -0.07 % | -0.15 % |
| 30 sets together (4.7 GB) | -4.5 % | -4.0 % |

- **Worst case of the 30:** 0.12 % larger.
- **Cost, all 30 with 4 threads:** compressing took 78 s against 39 s, and the
  peak memory was 307 MB against 106 MB. Decompressing took 16 s against 14 s.
- `-l64` finds a little more, for about 25 % more time and up to twice the
  memory.
- **It needs a compressor behind it.** The `.osr` alone may be larger than that
  of `-m6`.

**Do not keep your only copy in it.** `-m7` writes the format v8, which is a
draft: a later version may not read these archives, and 1.0.x does not. It is
outside the stability promise until v8 is frozen. The specification is
`spec/format-v8.md`.

## For other programs

- **C library:** method 7 (`OSREP_API_VERSION` 4). Set `block_size` to 0 with it.
  `osrep_decompress*()` reads v8.
- **Pascal unit `osrep_m6.pas`:** `OsrepM7ParamsDefault`, `OsrepM7Check`,
  `OsrepM7Bound`, `OsrepM7EncMem` and `OsrepM7Encode`. `OsrepM6Decode` reads v8,
  and `OsrepM6DecMemOf` gives the memory a stream needs. There is a new unit,
  `osrep_near.pas`, in the package.
- Existing functions and structures do not change.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86, from XP SP3 on. **macOS
support is theoretical:** this release has no macOS binary.
