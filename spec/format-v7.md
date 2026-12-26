# The `.osr` v7 format

**Normative. Frozen in OSREP 0.0.15 (2026-11-16).** v7 is what `-m6` writes,
the long-range method and the default of the command line. `-d`, `--verify`,
`-i`, `libosrep` and the embeddable unit `osrep_m6.pas` read it. `-m7`
writes v8 (`format-v8.md`) and the other methods v6 (`format-v6.md`).

Every later reader must decode the archives in `tests/fixtures/v7/` to the
same bytes: `outputs.sha256` there has the sha256 of each decoded output, and
`manifest.tsv` that of each archive. An incompatible change
takes another version number and another magic. What the encoder chooses (last
sections) may change without touching the format.

## Layout

```
header (28 bytes)              as v6, with magic "OSR7" and version 7
seed (seed_size bytes)         as v6
match table (stat_size bytes)
  match_count      u64
  gap[count]       varint each
  length[count]    varint each
  distance[count]  varint each
  table_crc        u32   CRC-32C of the table before this field
block 1 .. block N
  literal_bytes    u32
  origsize         u32
  statsize         u32   always 0
  block_crc        u32   CRC-32C of digest || literals
  digest           hash_size bytes (over the origsize reconstructed bytes)
  literals         literal_bytes bytes
footer (36 bytes)              as v6; stat_size = the size of the table
```

- Integers and varints are those of v6 (`format-v6.md` §1, `payload.md` §1).
- Header (`format-v6.md` §2.1): `flags` must be 0, since v7 has no dup meta.
  `max_match` holds the encoder's block size and is informative.
- Footer (`format-v6.md` §2.3): `meta_offset` and `meta_size` are 0.
  `blocks_crc` is the CRC-32C of the `block_crc` values, in order.
- The CRC parameters are in `format-v6.md` §2.5, the digests and seeds in
  §2.6. The note there about digests that are not implemented holds for v7
  too.

## The match table

Matches are in destination order and do not overlap in the destination:

```
prev_end = 0
for each i in 0 .. match_count-1:
    dst_i    = prev_end + gap_i
    src_i    = dst_i - distance_i
    prev_end = dst_i + length_i
```

The three columns follow each other, with `match_count` varints each, and end
exactly where `table_crc` starts. Rules:

- `length >= 1` and `distance >= 1`;
- `distance <= dst`: the source is not before the start of the data;
- `dst + length <= original_size`;
- `distance < length` is valid: the copy is byte by byte and repeats what it
  has just written.

A match may cross block boundaries, and its source may be in any earlier
block or in the same one.

## Blocks

Block `k` covers `[block_start, block_start + origsize)` of the output, where
`block_start` is the sum of the `origsize` before it. Its literals are the
bytes of that range that no match covers, in order. The decoder goes through
the block: inside a match it copies from `src + (pos - dst)`; outside, it
takes literals. `literal_bytes` must be consumed exactly.

## Rejection rules

Those of v6 that apply (header, footer, CRCs, counts, sizes, digests), and:

- `flags != 0`;
- a table under 12 bytes or that does not fit before the footer;
- `table_crc` does not match;
- `match_count` over `(stat_size - 12) / 3`, the most that fit;
- a malformed varint (`payload.md` §1), or bytes between the last
  column and `table_crc`;
- a match that breaks a rule above;
- a block with `statsize != 0`, or with more literals than `origsize`;
- literals missing or left over.

A varint that is not minimal (`80 00`) is accepted, up to 10 bytes.

`--verify` checks the table completely (CRC, columns and match rules), every
block CRC, the sizes and the footer. It does not rebuild the data, so it does
not check that the literals fit the matches, nor the digests.

A decoder should check that the blocks' `origsize` add up to `original_size`
before it allocates anything sized by `original_size`: a header with a valid
CRC can hold a false size. The literals plus the match lengths must also be
exactly `original_size`. OSREP checks both first.

## Decoder memory (not part of the format)

The decoder knows every match before the first block. Of the data already
written it keeps only the pages (4 KiB; larger for outputs over 16 GiB) that
a match still has to read: page `k` is kept until the output has passed the
last byte that a match copies from it. The current block is decoded in its
own buffer. The table is not kept: it is read from the archive through one
64 KiB cursor per column. So the memory is:

- about 24 bytes per page of the output;
- one block;
- the live pages, which **depend on the data**: an input with many distant
  repeats needs many of them.

Measured:

- 2026-11-16, the code of 0.0.15
  (`tools/scoreboard/v7-decoder-ram-2026-11-16.log`): peak RSS of 12-62 MB
  with `-l512` and 25-70 MB with `-l32 --align=1` on the scoreboard corpora
  (up to 584 MB).
- 2026-12-24, 0.1.0: 2.2 GB for a 4.5 GB input made of concatenated files
  with its second half reordered, so that most repeats are far apart.

The archive has to be readable by position; the output does not, so it can
be a pipe. `-M<N>` (`cli.md`) refuses an archive that needs more memory than
the limit. The embeddable unit decodes into the caller's buffer, reads the
sources from there and keeps no pages.

## What the `-m6` encoder chooses (not part of the format)

- **Minimum match** `-l` (default 512; values under 32 mean 512). The window
  that is hashed is `-l / 2` bytes. One window is indexed every `-l / 2`
  bytes, or every `-c` bytes if `-c` is over 1.
- **Match lengths are multiples of `--align`** (default 16). The bytes after
  a removed match keep their position modulo 16, which some backends model
  (LZMA's `pb`, x86 code). For a plain LZ77 behind (`zpaq -m1`) or no backend
  use `--align=1`.
- **Block size** `-b` (default 8 MiB). It does not change the matches.
- **Memory.** The input is read by position, not held whole: through a buffer
  of 8 MiB with `-l512` and more, 32 MiB from `-l128` and 64 MiB below that
  (larger with a very long `-l`).
  An input no larger than the buffer is held in memory. To this add the index
  (14 to 28 bytes per indexed window), the match list (24 bytes per match)
  and the hashes in progress of each thread.
- **Two passes.** The finder reads the input, and then the blocks are read
  again for their literals, so the input must be seekable. The command line
  first copies stdin to memory, or to a temporary file over 32 MiB.

## Why v7 is laid out this way (informative, measured 2026-11-15/16)

- **A separate table, in destination order.** In v6 the records sit between
  the digest and the literals of each block, in source order. Both cost with
  a backend behind. With `xz -9` over `-m6 -l512` of the zpaq-std history
  tar, with the same matches: v6 gives 5,426,756 bytes; the separate table in
  columns, 5,407,576 (-0.35 %); with lengths that are multiples of 16,
  5,401,136. REP with a 1 GB dictionary gave 5,417,412.
- **Varints instead of fixed widths.** With `-l64` the table of that input
  takes 513,687 bytes in varints and 1,127,367 in fixed widths. After
  `zpaq -m1` the total is 7,903,216 against 7,999,138, and after xz the table
  alone is 314,044 against 319,552.
- **One table instead of segments**
  (`tools/scoreboard/v7-table-ram-2026-11-16.log`). A segment for every
  16 MiB of output changed the final size by -0.05 to +0.12 %, and for every
  64 MiB by -0.07 to +0.14 %. The match list is not what limits the encoder's
  memory (the index is 20 to 40 times larger), and the decoder needs to know
  the later matches to drop pages.

## Tests that pin the format

- `tests/v7_longrange.sh`: round trips, the native code against the Pascal
  reference, and the six frozen archives of `tests/fixtures/v7/`.
- `tests/fuzz_v7.sh`: mutates archives with knowledge of their structure,
  with the CRCs made right again, on a build with range checks.
- `tests/osrep_m6.sh`: the embeddable unit against the command line.
