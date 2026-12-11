# OREP 0.0.13 — a safer command line, `-i`, `--verify`, progress, 2 threads (pre-release)

**2026-12-11.** Changes in the command-line program only. The stream format
(version 4, frozen), the Pascal unit and the C core are the same as in
0.0.12: streams are byte for byte the same, and programs that link the unit
(PArc) need nothing; `OrepParamsDefault` still sets one thread.

## Fixes

- **A failed run left a partial output.** A damaged or truncated stream, a
  write error, and now also Ctrl+C, SIGTERM and SIGHUP (Windows: Ctrl+C,
  Ctrl+Break, closing the console) delete the output file being written.
- **Output = input** (`orep a a`, also through `./`, hard or symbolic
  links; on Windows by file index) is refused with exit code 2 before
  anything is opened. On Linux 0.0.12 happened to fail with "Bad file
  number" and exit 1, without harm; now it is a clear refusal everywhere.
- **An OREP stream as the input of an encode** (a file or stdin) is refused
  with exit code 2: `--recompress` encodes it anyway.
- A closed stdin, stdout or stderr is reopened on the null device first, so
  that no file the run opens takes that number.

## New

- **`-i <in>`** prints the stream header: block size, window, literal
  alignment, minimum match, flags and the memory a decode needs.
- **`--verify <in>`** decodes and checks the stream, writing nothing
  (`-M` applies).
- **`-v2`** prints a progress line every half second; `-v`/`-v1` is the
  summary line printed before (the default), `-v0` is `-q`.
- **A bad command line says what is wrong** in a first line before the help
  (`orep: unknown option: -zz`, `orep: missing the output name`,
  `orep: -l needs its value attached, as -l64`); still exit code 2.
- **`-t` defaults to 2** (1 on a one-CPU machine): two threads give most
  of the speed (silesia 2.3 s → 1.4 s, versions 1.4 s → 0.7 s; 4 and 8
  threads 1.3 s and 0.7 s). The output is the same with any `-t`.

## Tests

- `tests/orep.sh`: a new section checks output = input (four names), an
  OREP input refused and `--recompress`, `-i`, `--verify` on a good and a
  truncated stream, no output left by a failed `-d`, two modes refused,
  `-v2`, `-t1` = the default, `-q` silent, and SIGINT/SIGTERM deleting the
  output; the rest of the suite (round trips, threads, API, corrupt
  streams, the pinned format 4 streams, edge cases, the spec-oracle fuzz)
  passes.
- The Linux x86, ARM64 (qemu) and Windows x64/x86 (wine) binaries give the
  same stream as the Linux x86_64 one; the macOS binary passes the suite
  in CI.

## License

MIT.
