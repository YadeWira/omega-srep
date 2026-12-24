# OSREP 0.1.1 — threads in the embeddable -m6 API (pre-release)

**2026-12-24.** The formats, the command line and the archives are unchanged:
the same input and options give the same bytes as 0.1.0.

## Changes

- **`osrep_m6.pas` uses the threads it is given.** `TOsrepM6Params.Threads`
  was accepted but ignored: `OsrepM6Encode` always searched on one thread.
  Now:
  - `1` (the default) stays on the calling thread, as before;
  - `0` is one thread per CPU, up to 8;
  - any other value is the number of threads, at most 64.

  The stream is byte for byte the same for any value. Decoding still uses one
  thread.
- **`OsrepM6EncMem` counts those threads:** up to about 25 MB more per thread
  as a bound; the measured cost is about 7 MB each.
- **Missing threads are not an error.** If the system refuses to start a
  thread, `-m6` goes on with fewer. A Unix program built without `cthreads`
  searches on the calling thread.

**If you embed the unit:** a program that already passed `Threads` above 1, or
0, now really starts that many threads and uses more memory. Pass 1 to keep the
old behaviour. On Unix, `cthreads` must be the first unit of the program.

The `osrep` program already used threads with `-m6`, so its speed is the same.

## Speed

`OsrepM6Encode`, default parameters, 1.04 GB input, on a loaded server with CPU
turbo off; two runs, so these are rough numbers:

| Threads | time | peak memory besides input and output |
|---:|---:|---:|
| 1 | 11.0-13.1 s | 67 MB |
| 2 | 9.2-9.5 s | 75 MB |
| 4 | 7.4-8.3 s | 88 MB |
| 8 | 4.5-6.7 s | 114 MB |

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86. **macOS support is
theoretical:** the code is meant to build and run there, but this release was
not tested on a Mac.

## Tests

- The API suite, now with several thread budgets (same bytes), a count of the
  threads that really run (Linux) and a program without `cthreads`; the v6, v7,
  CLI and library suites.
- 6.5 GiB through the API: 4 threads give the same stream as 1.
- Linux x86, ARM64 (qemu) and Windows 10 x64/x86 give the same bytes as Linux
  x86_64 with 1 and 4 threads (ARM64 and Linux x86: 4).

## Files

`osrep-linux-x86_64`, `osrep-linux-x86`, `osrep-linux-aarch64`,
`osrep-windows-x86_64.exe`, `osrep-windows-x86.exe`,
`libosrep-linux-x86_64.so`, `libosrep-linux-x86.so`,
`osrep-windows-x86_64.dll`, `osrep-windows-x86.dll`, `osrep.h`,
`osrep-unit-0.1.1.tar.gz`, `SHA256SUMS`. No macOS binary in this release:
build it from source.

## License

MIT.
