# OSREP 0.0.20 — output = input refused, srep's one-dash long options (pre-release)

**2026-12-04.** Command-line fixes, reported by ytool. The formats, the
archives and the library API are unchanged from 0.0.19: the same input and
options give the same `.osr`, byte for byte.

## Fixes

- **An output that is the input file is refused.** `osrep -dup z.bin z.bin`
  (also `-m1` and `-m2`, which read the whole input before they create the
  output) exited with code 0 and replaced `z.bin` with its archive: the data
  could be restored with `-d`, but the original file was gone. With `-m0`,
  `-m3` to `-m6` and `-d`, the run failed without touching the file, with a
  misleading message (`Unable to create file "./z.bin": Bad file number`).
  Now any of them stops before reading or writing, with exit code 2 and
  `the output is the input file itself: <name>` (`-d`: `the output is the
  archive itself`). The check compares the files, not the names (device and
  inode on Unix, volume and file index on Windows), so `./z.bin`, a hard
  link, a symbolic link and, on Windows, another case are caught too.
- **`-temp=DIR`** with one dash was read as `-t` and gave `invalid -t
  thread count: -temp=DIR`. `-tN`, `-bN`, `-lN`, `-cN` and `-aN` now take
  the number only when a digit follows the letter; anything else is an
  unknown option.
- **`-m3 -m6`** said `only one mode can be selected`; it now says `only one
  method (-m0..-m6) can be given`. A method with `-d`, `--verify` or `-i`
  still says `only one mode`.

## Changes

- `-align=`, `-seed=` and `-temp=` are accepted with one dash as well as
  two, like srep 4.00, so the two command lines can be written the same
  way. The help says so.

What ytool passes today (`-t<N>`, `--temp=<dir>`, `--seed=0x<16 hex>`,
`-d - -`, `<input> -`) works as before.

## Tests

- `tests/v6_read.sh`: the input as the output with every method and four
  names for it (the path, `./`, a hard link, a symbolic link): exit code 2,
  the input and both links left as they were; `-d` with the archive as the
  output; one-dash and two-dash long options give the same archive; the new
  messages and exit codes.
- Windows x64 and x86 (wine): the same refusals, also with another case
  (`Z.BIN`); one-dash options give the same archive.
- The full suite and the cross builds; the macOS binary from CI.

## Files

`osrep-linux-x86_64`, `osrep-linux-x86`, `osrep-linux-aarch64`,
`osrep-windows-x86_64.exe`, `osrep-windows-x86.exe`, `osrep-macos-arm64`,
`libosrep-linux-x86_64.so`, `libosrep-linux-x86.so`,
`osrep-windows-x86_64.dll`, `osrep-windows-x86.dll`, `osrep.h`,
`osrep-unit-0.0.20.tar.gz`, `SHA256SUMS`.

## License

MIT.
