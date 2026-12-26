# OSREP 1.3.0

**2026-12-25.** The format v8, which `-m7` writes, is **frozen**. Every 1.x
version from this one on reads it, as v6 and v7, and `-m7` is no longer
experimental.

- **The `-m7` archives of 1.2.0 are v8** and are read as they are. For the same
  input and options 1.3.0 writes the same bytes as 1.2.0, with every method.
- **The `-m7` archives of 1.1.0, 1.1.1 and 1.1.2 are no longer read** (exit 4).
  They were a draft without the limits that v8 declares. If you have any,
  restore them with OSREP 1.2.0 and compress again. The message says so.

What changed in the format before freezing it:

- **The limits are mandatory.** An archive of 108 bytes without them could make a
  reader allocate 600 MB; with them, a block has 256 MiB at most and the
  reader knows it before it starts.
- The extension area has 64 KiB at most (16 MiB before), so a damaged or
  hostile archive cannot fill it with millions of sections.
- The specification says the largest patch area, 536,870,922 bytes.

`spec/format-v8.md` is the specification, and `tests/fixtures/v8/` has archives
that every later version must read.

The functions of the C library and of the Pascal units are the same.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86, from XP SP3 on. **macOS
support is theoretical:** this release has no macOS binary.
