# The `.osr` v8 format

**Normative. Frozen in OSREP 1.3.0 (2026-12-25).** v8 is what `-m7` writes.
`-d`, `--verify`, `-i`, `libosrep` and the embeddable unit `osrep_m6.pas` read
it.

Every later reader must decode the archives in `tests/fixtures/v8/` to the
same bytes: `outputs.sha256` there has the sha256 of each decoded output, and
`manifest.tsv` that of each archive. An incompatible change
takes a critical extension section, or another version number and another
magic. What the encoder chooses may change without touching the format.

OSREP 1.2.0 already wrote this format: its `-m7` archives are v8. OSREP 1.1.0 to
1.1.2 wrote a draft with the same magic and an empty extension area (`ext_size` =
0). **A draft is not v8 and a reader refuses it.** OSREP 1.1.x and 1.2.0 read
the drafts.

v8 is v7 (`format-v7.md`) plus three things:

- **Patches.** A match may cover bytes that are not equal to its source; the
  difference is stored in the block.
- **Limits.** The archive declares, before the data, how large its blocks and
  patch areas are and how far its matches reach.
- **Extensions.** A place for later additions, so that they do not need
  another format.

Everything not said here is as in v7. A v8 archive with no patch areas
(`patch_bytes` = 0 in every block) and no extensions but the limits differs from the v7 one only in the magic, the
version, `header_crc` and the 32 bytes of the extension area.

## Layout

```
header (28 bytes)              as v7, with magic "OSR8" and version 8
seed (seed_size bytes)         as v7
extension area
  ext_size         u32   bytes of the sections, 24 to 65,536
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

They follow each other and end exactly at `ext_size`. Type 1, the limits, is
the only one defined; it is always there, and always the first.

- A reader that does not know the type of a **critical** section must refuse
  the archive, and so must one that finds a reserved flag set. The archive is
  not damaged: a newer OSREP wrote it, and the message should say so (exit
  code 4; `OSREP_E_VERSION` in `libosrep`, `OSREP_M6_E_VERSION` in the unit).
- A reader ignores the other sections that it does not know.
- `ext_size` is 65,536 at most. A reader checks that before it reads the area.
  With the limits it is 24 at least, but that is not a check of its own: a
  shorter area breaks one of the rules below, and that one gives the error.

The CRC of the area comes first, then the sections in order; the first
problem decides the error. In each section: that it fits in the area, then the
reserved flags and the critical types, then the rules of the limits. So a
critical section of a newer OSREP is "needs a newer OSREP" also before the
limits, and a reserved flag also on them. The order between this area and the
other parts of the archive is not fixed.

### Section 1: the limits

`type` is 1, `flags` is 1 (critical) and `size` is 16. With no digest, it starts
at byte 32 of the archive.

```
max_origsize      u32   no block has a larger origsize; 268,435,456 at most
max_patch_bytes   u32   no block has a larger patch_bytes
max_distance      u64   no match has a larger distance
```

So **a block has 256 MiB at most**, and its patch area 536,870,922 bytes at
most (`2 * 268,435,456 + 10`, see the rejection rules).

They are bounds: an encoder may declare more than what the archive needs. OSREP
writes the exact `max_origsize` and `max_distance`, and a `max_patch_bytes` up
to 3 bytes over the largest one, for the padding. With no blocks the three are 0.

A reader knows from them, without going through the archive, the memory for a
block and its patches, and, if it keeps the last `max_distance` bytes of the
output, the size of that window. `original_size` is a bound for `max_origsize`
and `max_distance` too, and `2 * max_origsize + 10` for `max_patch_bytes`: a
reader takes the smaller, and does not refuse an archive that declares more.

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

- an extension area that does not fit before the match table, over 65,536
  bytes, or with a wrong `ext_crc`;
- a section that does not fit in the area;
- an extension area that is empty or does not start with the limits, a section
  of type 1 that is not critical or has another `size`, or a second one;
- `max_origsize` over 268,435,456;
- a block with an `origsize` or a `patch_bytes`, or a match with a distance, over
  the declared ones;
- a critical section of an unknown type, or a reserved flag;
- `patch_bytes` over `2 * (origsize - literal_bytes) + 10`, which is enough
  for any patches with minimal varints;
- a `patch_count` that does not fit in `patch_bytes` (each patch takes 2 bytes
  or more);
- a skip that leaves no matched byte in the block for its patch;
- value bytes missing or left over.

`--verify` checks the extension area with the limits, the table, every block
CRC, the bound of `patch_bytes`, the sizes and the footer. As in v7, it does not rebuild the
data, and it does not read the patches.

## Decoder memory (not part of the format)

As in v7, plus the patch area of one block, up to `max_patch_bytes`. A decoder that
writes in place, like the embeddable unit, needs that area too.

As in v7, a valid archive of a few hundred bytes can need gigabytes, for
the pages between two distant repeats, and write any amount. A reader may refuse an archive for its memory or its output size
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
