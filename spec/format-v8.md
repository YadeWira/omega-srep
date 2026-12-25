# The `.osr` v8 format

**DRAFT, not frozen.** `-m7` writes it since 1.1.0. Until this line changes, a
later version may change the format and not read the archives with the magic
"OSR8" that exist today. `tests/fixtures/v8/` has archives of the present
draft.

v8 is v7 (`format-v7.md`) plus two things:

- **Patches.** A match may cover bytes that are not equal to its source; the
  difference is stored in the block.
- **Extensions.** A place for later additions, so that they do not need
  another format.

Everything not said here is as in v7. A v8 archive with no extensions and no
patches differs from the v7 one only in the magic, the version, `header_crc`
and the 8 bytes of an empty extension area.

## Layout

```
header (28 bytes)              as v7, with magic "OSR8" and version 8
seed (seed_size bytes)         as v7
extension area
  ext_size         u32   bytes of the sections, 0 if there are none
  sections         ext_size bytes
  ext_crc          u32   CRC-32C of ext_size || sections
match table (stat_size bytes)  as v7
block 1 .. block N
  literal_bytes    u32
  origsize         u32
  patch_bytes      u32   0 if there is no patch area
  block_crc        u32   CRC-32C of digest || patches || literals
  digest           hash_size bytes (over the origsize reconstructed bytes)
  patches          patch_bytes bytes
  literals         literal_bytes bytes
footer (36 bytes)              as v7
```

## Extension sections

Each section is:

```
type    u16
flags   u16   bit 0 = critical; the others are reserved, an encoder writes 0
size    u32
data    size bytes
```

They follow each other and end exactly at `ext_size`. No type is defined yet.

- A reader that does not know the type of a **critical** section must refuse
  the archive, and so must one that finds a reserved flag set. The archive is
  not damaged: a newer OSREP wrote it, and the message should say so (exit
  code 4; `OSREP_E_VERSION` in `libosrep`, `OSREP_M6_E_VERSION` in the unit).
- A reader ignores the other sections that it does not know.
- `ext_size` is 16 MiB (16,777,216) at most.

The CRC of the area comes first, then the sections in order; the first
problem decides the error.

## Patches

The output is produced in increasing order, as in v7. At the position of a
patch the decoder takes `w` bytes from the source of the match, adds the value
and writes the result; everything copied later reads the patched bytes. The
patch area is:

```
patch_count      varint
skip[count]      varint each
value[count]     1 to 4 bytes each, together
```

A patch position is counted over the bytes of the block that matches cover,
in order, without the literals. `skip` is the number of those bytes, copied
without a change, between the end of the previous patch (or the start of the
block) and this one. The patch starts at the next matched byte, and its match
is the one that covers that byte: there must be such a byte in the block.

Each patch covers `w` bytes, the least of:

- 4;
- the bytes left of its match in this block, that first one included;
- the distance of its match.

So `w` is 1 or more. The value takes `w` bytes and is a little-endian number.
The `w` bytes of the output are those of the source, read as a little-endian
number, plus the value, modulo 2^(8w).

**Example.** One literal `a`, one match of length 6 and distance 1, and the
patches (skip 0, value 1), (skip 0, value 1), (skip 3, value 2). Each has
`w` = 1. The output is `abcccce`.

After the last patch the rest of the block has none. The skips are varints
(`payload.md` §1). The columns must be consumed exactly.

**Padding.** `patch_count` may be written with more bytes than it needs, up to
the 10 of a varint, and a block without patches may have an area that is only
a `patch_count` of 0. An encoder uses this to choose where the literals start
in the archive. OSREP writes 0 to 3 bytes more, so that the position of the
first literal of a block, modulo 4, is the one it has in the input.

## Rejection rules

Those of v7, with `patch_bytes` in place of the rule `statsize = 0`, and:

- an extension area that does not fit before the match table, over 16 MiB, or
  with a wrong `ext_crc`;
- a section that does not fit in the area;
- a critical section of an unknown type, or a reserved flag;
- `patch_bytes` over `2 * (origsize - literal_bytes) + 10`, which is enough
  for any patches with minimal varints. Compute it in 64 bits: with large
  blocks it passes the u32. `patch_bytes` itself has to fit in the u32; an
  encoder uses smaller blocks, or literals, where it would not;
- a `patch_count` that does not fit in `patch_bytes` (each patch takes 2 bytes
  or more);
- a skip that leaves no matched byte in the block for its patch;
- value bytes missing or left over.

`--verify` checks the extension area, the table, every block CRC, the bound of
`patch_bytes`, the sizes and the footer. As in v7, it does not rebuild the
data, and it does not read the patches.

## Decoder memory (not part of the format)

As in v7, plus the patch area of one block: the largest `patch_bytes`, which
may be `2 * origsize + 10` in a hostile archive. A decoder that writes in
place, like the embeddable unit, needs that area too.

As in v7, a valid archive of a few hundred bytes can need gigabytes, for a
large block or for the pages between two distant repeats, and write any
amount. A reader may refuse an archive for its memory or its output size
(`-M` does, before it writes anything). Use such a limit on archives that are
not trusted.

## Why it is laid out this way (informative, measured 2026-12-24)

Final sizes with `xz -9`:

- **4-byte little-endian sums.** The addresses that change between two builds
  of a program tend to change by the same amount, so the values repeat and
  the backend compresses them. On seven releases of zpaq-std, with the
  prototype: raw bytes 10,150,608; byte differences 9,348,040; 4-byte sums
  9,084,644.
- **Patches in each block, not in one table.** They cost +0.2 to +0.5 % with
  8 MiB blocks and less with larger ones, and the decoder holds those of one
  block only.
- **Padding.** The backends use the position of 16 and 32-bit data. Five
  sampler disk images (222 MB): 140,130,736 without it, 139,338,212 with it,
  139,344,516 with `-m6`.
