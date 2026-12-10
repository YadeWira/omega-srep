# OSREP 0.0.22 — progress and summary (-v), one object path for osrep-unit (pre-release)

**2026-12-09.** The formats, the archives and the library API are unchanged:
the same input and options give the same `.osr`, byte for byte, with or
without the new option.

## New

- **`-v` / `-v1`: a summary line.** When the command ends well, `osrep`
  writes one line to stderr:
  `OSREP: 584499200 -> 464289744 bytes (79.43 %), 3.32 s, 167.8 MiB/s`
  — the bytes read (the input, or the archive for `-d`), the bytes written,
  the archive's size as a share of the plain data's, the time, and the
  speed of the plain data. Encode and `-d`, files and pipes.
- **`-v2`: progress.** Also a progress line, `OSREP:  65 %  2.5 s`,
  rewritten in place (carriage return) every half second while it works,
  then the summary. After an error the progress line is ended where it was,
  before the error message. `-m6` counts its three passes over the input.
- `-v0` is the default: nothing on stderr during a successful run, as
  before. `--verify` and `-i` ignore `-v`.
- **`osrep-unit`: one object path for every target.** The package's
  objects are now also in `obj/` with the target in their name
  (`osrep_lr-linux-x86_64.o`, ...`-win32.o`), and the packaged units pick
  the ones for the target they are compiled for. One `-Fo<pkg>/obj` serves
  Linux x86_64, x86 and arm64 and Windows x64 and x86; `obj/<target>/` is
  still there with the plain names, so existing build scripts keep working.
  For another target, compile `src/c/*.c` and put them, with their plain
  names, on the object path.

## Not added: srep's `-d<N>` in-memory dictionary

Measured before deciding (each output then through `xz -6`):

| file | `srep -m3f` | `-d64mb` | `-d256mb` | `osrep -m6` |
|---|---|---|---|---|
| silesia.tar | 49,530,632 | 49,671,968 | 49,662,880 | **49,433,084** |
| versions.tar | 4,822,928 | 4,797,760 | 4,796,384 | **4,785,828** |
| zpaqstd-history.tar | 5,925,516 | 5,700,040 | 5,702,052 | **5,676,792** |

`-m6` already finds those matches over the whole input, and is smaller on
all three, so OSREP has no `-d`.

## Tests

- `tests/v6_read.sh`: for `-m3`, `-m6` and `-dup`, no stderr without `-v`;
  the same archive with `-v`; the summary's byte counts on encode, `-d` and
  `-d` from a pipe; `-v2` reaches 100 %; `-v3` is an unknown option.
- `osrep-unit`: a test program built against the package with one `-Fo`
  for Linux x86_64, x86, arm64 and Windows x64, x86 (run under qemu-user
  and wine) gives the same archive as `osrep -m6`.
- The full suite and the cross builds; the macOS binary from CI.

## Files

`osrep-linux-x86_64`, `osrep-linux-x86`, `osrep-linux-aarch64`,
`osrep-windows-x86_64.exe`, `osrep-windows-x86.exe`, `osrep-macos-arm64`,
`libosrep-linux-x86_64.so`, `libosrep-linux-x86.so`,
`osrep-windows-x86_64.dll`, `osrep-windows-x86.dll`, `osrep.h`,
`osrep-unit-0.0.22.tar.gz`, `SHA256SUMS`.

## License

MIT.
