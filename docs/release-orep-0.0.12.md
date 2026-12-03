# OREP 0.0.12 — `--help` on stdout with exit code 0 (pre-release)

**2026-12-02.** A fix in the command-line program only. The stream format
(version 4, frozen), the Pascal unit and the C core are the same as in
0.0.11: streams are byte for byte the same, and programs that link the unit
(PArc) need nothing.

## Changes

- **Help on request:** `orep -h`, `-?` and `--help` printed the help to
  stderr and exited with code 2, as for a bad command line. They now print
  it to stdout and exit with 0. Only these exact forms ask for help; before,
  any option starting with `-h` (such as `-hx`) did.
- **`--version`** prints `OREP 0.0.12` and exits with 0.
- Unchanged: a bad command line (an unknown option, a bad value, a missing
  or extra file name) prints the help to stderr and exits with 2; a file
  that cannot be opened or created, or a damaged stream, exits with 1.

Found by Testillo, the server's command-line tester, and checked by hand.

## Tests

- `tests/orep.sh`: a new section checks the exit codes and the streams of
  `-h`, `-?`, `--help`, `--version`, bad command lines and a missing input;
  the rest of the suite (round trips, threads, API, corrupt streams, the
  pinned format 4 streams, edge cases, the spec-oracle fuzz) passes.
- The Linux x86, ARM64 (qemu) and Windows x64/x86 (wine) binaries give the
  same stream as the Linux x86_64 one, round-trip it, and exit with 0 on
  `--help` and 2 on a bad option; the macOS binary passes the suite in CI.

## Files

`orep-linux-x86_64`, `orep-linux-x86`, `orep-linux-arm64`,
`orep-windows-x86_64.exe`, `orep-windows-x86.exe`, `orep-macos-arm64`,
`orep-unit-0.0.12.tar.gz`, `SHA256SUMS`.

## License

MIT.
