# The `.osr` v8 format

**DRAFT, not frozen.** Until this line changes, archives with the magic
"OSR8" may become unreadable with the next commit. `-m7` writes it.

v8 is v7 (`format-v7.md`) plus two things:

- **Patches.** A match may cover bytes that are not equal to its source; the
  difference is stored in the block.
- **Extensions.** A place for later additions, so that they do not need
  another format.

Everything not said here is as in v7. A v8 archive with no extensions and no
patches differs from the v7 one only in the magic, the version and the 8
bytes of an empty extension area.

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
  patch_bytes      u32   0 if the block has no patches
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
flags   u16   bit 0 = critical; the others are 0
size    u32
data    size bytes
```

They follow each other and end exactly at `ext_size`. No type is defined yet.

- A reader that does not know the type of a **critical** section must refuse
  the archive, and say that a newer OSREP wrote it.
- A reader ignores the other sections that it does not know.
- `ext_size` is 16 MiB (16,777,216) at most.

## Patches

The part of a match that lies in a block is copied from its source as in v7,
and then the patches change it. `patches` is:

```
patch_count      varint   1 or more
skip[count]      varint each
value[count]     1 to 4 bytes each, together
```

A patch position is counted over the bytes of the block that matches cover,
in order, without the literals. `skip` is the number of those bytes, copied
without a change, between the end of the previous patch (or the start of the
block) and this one.

Each patch covers `w` bytes, the least of:

- 4;
- the bytes left of that match in this block;
- the distance of the match.

Its value takes `w` bytes and is a little-endian number. The `w` bytes of the
output are those of the source, read as a little-endian number, plus the
value, modulo 2^(8w). They are written before anything after them is copied,
so a match whose source overlaps its destination copies patched bytes.

After the last patch the rest of the block has none. The skips are varints as
in v7. The columns must be consumed exactly.

## Rejection rules

Those of v7, with `patch_bytes` in place of the rule `statsize = 0`, and:

- an extension area that does not fit before the match table, over 16 MiB, or
  with a wrong `ext_crc`;
- a section that does not fit in the area, or with a flag other than bit 0;
- an unknown critical section;
- `patch_bytes` over `2 * (origsize - literal_bytes) + 10`, the most that a
  block needs with minimal varints;
- `patch_count` of 0, or that does not fit in `patch_bytes`;
- a skip that goes past the last matched byte of the block;
- value bytes missing or left over.

`--verify` checks the extension area, the table, every block CRC, the bound of
`patch_bytes`, the sizes and the footer. As in v7, it does not rebuild the
data.

## Why it is laid out this way (informative, measured 2026-12-24)

Final sizes with `xz -9`, prototype, 13 data sets:

- **4-byte little-endian sums.** The addresses that change between two builds
  of a program tend to change by the same amount, so the values repeat and
  the backend compresses them. On seven releases of zpaq-std: raw bytes
  10,150,608; byte differences 9,348,040; 4-byte sums 9,084,644.
- **Patches in each block, not in one table.** They cost +0.2 to +0.5 % with
  8 MiB blocks and less with larger ones, and the decoder does not hold them.
