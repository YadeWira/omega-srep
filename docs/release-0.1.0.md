# OSREP 0.1.0 — a faster, smaller -m6, and threads on macOS (pre-release)

**2026-12-22.** The formats, the command line and the library API are
unchanged: the same input and options give the same `.osr`, byte for byte, as
0.0.23.

## Changes

- **macOS uses several threads.** Free Pascal reports one CPU on macOS, so
  `osrep` ran single-threaded there. It now asks the system, as it already did
  on Linux.
- **`-m6` encodes a little faster.** Its main loop was rewritten: about
  6-11 % faster with `-t1` and 4-6 % with 8 threads (measured on the
  prototype, on a Linux x86_64 server).
- **`-m6` uses less memory with the default `-l512` and longer matches.** The
  input window is 8 MiB instead of 32 MiB: 68 MB -> 44 MB of peak memory on
  silesia (203 MB), 153 -> 130 MB on a 1 GB input. Below `-l512` the window
  stays at 32 or 64 MiB, because a small one reads much of the file again
  there.

## Version number

This release follows 0.0.23. It is still a pre-release.

## Tests

- The full suite; the outputs compared with 0.0.23 on six corpus files with
  `-m6`, `-m6 -t1` and `-m6 -l64`.
- The window size: bytes read at `-l64` to `-l512`, and time with a cold cache
  and with little memory. A spinning disk was not measured.
- On macOS, CI counts the threads of a running encode.

## Files

`osrep-linux-x86_64`, `osrep-linux-x86`, `osrep-linux-aarch64`,
`osrep-windows-x86_64.exe`, `osrep-windows-x86.exe`, `osrep-macos-arm64`,
`libosrep-linux-x86_64.so`, `libosrep-linux-x86.so`,
`osrep-windows-x86_64.dll`, `osrep-windows-x86.dll`, `osrep.h`,
`osrep-unit-0.1.0.tar.gz`, `SHA256SUMS`.

## License

MIT.
