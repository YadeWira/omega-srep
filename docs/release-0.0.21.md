# OSREP 0.0.21 — safer runs, srep's method spellings (pre-release)

**2026-12-09.** What SREP 4.01 (srep-builds) does and OSREP did not, picked
from its documentation and checked against OSREP 0.0.20 by running both. The
formats, the archives and the library API are unchanged: the same input and
options give the same `.osr`, byte for byte.

## Fixes

- **An input that changed during compression gave a wrong archive, with
  exit code 0.** `-m6` reads its input twice; a file written to between the
  two reads (measured: 20 MB written into a 584 MB file 2 and 4 seconds into
  the run) gave an archive that decoded to neither the old nor the new file.
  OSREP now compares the input's size and modification time at the start
  and at the end: a change is an I/O error (3), `the input changed while it
  was being compressed`, and the output is deleted. Every method.
- **Ctrl+C left a partial output.** OSREP deleted its output after an
  error, not when it was interrupted. The `osrep` program now deletes the
  output file it is writing on Ctrl+C, SIGTERM and SIGHUP (Windows: Ctrl+C,
  Ctrl+Break, closing the console), then ends with the signal's status
  (Windows: 130). The temporary copy of stdin was already deleted by the
  system. The library is unchanged: it does not touch the host's signals.
- **A closed stdin, stdout or stderr** is reopened on the null device before
  anything else, so that no file the run opens takes that number and gets
  messages written into it (the bug SREP 3.99 fixed for FreeArc's
  `<stdin> <stdout>` mode). OSREP 0.0.20 was not hit in practice, because it
  writes nothing during a successful run; now it cannot be.

## Changes

- **An OSREP archive is not compressed again** by mistake: an input that
  starts like a v6 or v7 archive (a file or stdin) is a command-line error
  (2), `the input already is an OSREP archive`. `--recompress` compresses it
  anyway.
- **srep's method spellings:** `-m0f`..`-m5f` and `-m0o`..`-m5o` are
  `-m0`..`-m5`, and `-mx` is `-m5`. In srep the suffix picks a container
  (Future-LZ, I/O-LZ); OSREP's v6 archives have one container, Future-LZ,
  so the suffix changes nothing and the archive is the same. `-m6f` is an
  unknown option.

## Tests

- `tests/v6_read.sh`: the suffixes and `-mx` give the archives of `-m3` and
  `-m5`; an archive as the input (file and stdin, `-m6`, `-m3`, `-dup`) is
  refused and `--recompress` round-trips; SIGINT and SIGTERM during an
  encode leave no output.
- By hand on Linux: an input changed 2 and 4 seconds into a `-m6` run is
  refused (exit 3, no output); SIGINT, SIGTERM and SIGHUP with `-m6`, `-m3`
  and `-dup` leave nothing; with stdin, stdout and stderr all closed the
  archive is right.
- Windows 10 (x64 and x86): Ctrl+Break during an encode deletes the output;
  the refusals and spellings as on Linux.
- The full suite and the cross builds; the macOS binary from CI.

## Files

`osrep-linux-x86_64`, `osrep-linux-x86`, `osrep-linux-aarch64`,
`osrep-windows-x86_64.exe`, `osrep-windows-x86.exe`, `osrep-macos-arm64`,
`libosrep-linux-x86_64.so`, `libosrep-linux-x86.so`,
`osrep-windows-x86_64.dll`, `osrep-windows-x86.dll`, `osrep.h`,
`osrep-unit-0.0.21.tar.gz`, `SHA256SUMS`.

## License

MIT.
