# OSREP 0.0.23 — decode memory limit, -delete, srep's no-name form and spellings (pre-release)

**2026-12-11.** The formats, the archives and the library API are unchanged:
the same input and options give the same `.osr`, byte for byte.

## Fix

- **`-b<N>` without a unit is megabytes, as in srep.** It was bytes:
  `osrep -b32 in` wrote 32-byte blocks (a 1 MB file gave a 2 MB archive)
  where srep's `-b32` is 32 MB, and `-b1` practically never ended. Found
  by Testillo, the server's command-line tester. `-b` with `kb`/`mb`/`gb`
  is unchanged; bytes are written with `b` (`-b65536b`), and a block under
  4 KiB is a command-line error (2). `-mem` and `-M` also take `b`.

## New

- **`-M<N>`: a memory limit for `-d`** (MB, or `kb`/`mb`/`gb`). An archive
  whose decode needs more is refused with exit code 3 and no output. A v7
  (`-m6`) archive is measured before anything is written: the decoder's
  pages kept for later matches, the block buffer and their arrays (on
  versions.tar the estimate is 59.6 MB against a measured peak of 61 MB for
  the whole process). A v6 archive stops when a block or the streaming
  window would pass the limit. srep's `-mem<N>` with `-d` is the same
  limit; without `-d` it is still the encoder's budget. `--verify` checks
  the block CRCs without decoding and needs little memory.
- **No file names, as srep:** with stdin and stdout both a pipe or a file,
  `osrep < in > out` encodes and `osrep -d < in > out` decodes. A terminal
  or a device such as `/dev/null` on either side keeps the old error
  (`missing input file`), so `osrep -d > /dev/null` does not wait for input.
- **`-delete`** deletes the input after success. After an encode the
  archive is decoded first and compared with the input byte for byte; if
  they differ the input is kept and the exit code is 3. After `-d` the
  archive was already checked (block CRCs and digests). It needs named
  files (not `-`).
- **srep's spellings:** `-V`, `--decompress`, `--info`; `-s-` (quiet), `-s`,
  `-s+` and `-s<X.Y>` (= `-v2`). srep's switches for its own memory use and
  timing are accepted and ignored, so a srep command line runs: `-s<N>`
  (its stdin size), `-rem...`, `-ia-`, `-mmap`, `-slp[+|-]`, `-pc[N]`.

## Tests

- `-b1` gives the archive of `-b1mb`, `-b65536b` the one of `-b64kb`, and
  `-b32b` is refused.
- `tests/v6_read.sh`: `-M1kb` refuses a v7 and a v6 archive with exit 3
  and no output, `-M1gb` decodes them, `-mem1kb` with `-d` is the limit,
  `-M` without `-d` is refused; `-V`, `--decompress`, `--info`; the ignored
  switches leave the archive and stderr as without them; `-s` shows the
  progress; no names with redirected stdin/stdout encode and decode;
  `-delete` after an encode and a `-d`, refused with `-`.
- The full suite and the cross builds; the macOS binary from CI.

## Files

`osrep-linux-x86_64`, `osrep-linux-x86`, `osrep-linux-aarch64`,
`osrep-windows-x86_64.exe`, `osrep-windows-x86.exe`, `osrep-macos-arm64`,
`libosrep-linux-x86_64.so`, `libosrep-linux-x86.so`,
`osrep-windows-x86_64.dll`, `osrep-windows-x86.dll`, `osrep.h`,
`osrep-unit-0.0.23.tar.gz`, `SHA256SUMS`.

## License

MIT.
