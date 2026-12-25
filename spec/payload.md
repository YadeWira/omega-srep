# v6 payload: match records and dup entries

**Normative.** The byte-level encoding of what the v6 container
(`format-v6.md`) carries: the varints, a block's records and the entries of
the dup meta. v7 (`format-v7.md`) and v8 use the varints of §1 and have
their own match table.

## 1. Varint

An unsigned LEB128 integer of up to 64 bits: 7 bits per byte, the least
significant group first; the high bit is set in every byte but the last.

```
0      -> 00
127    -> 7F
128    -> 80 01
300    -> AC 02
```

- A varint has at most 10 bytes, and the tenth is `00` or `01`; anything else
  is corrupt. So is a value that does not fit in 64 bits.
- A varint that passes the end of its area (the block's `statsize` bytes, the
  meta, a column of the v7 and v8 tables, or the v8 patches) is corrupt.
- Encoders write the shortest form (v8 has one exception, its padding).
  Readers also accept longer ones, up to those 10 bytes (`80 00` = 0).

## 2. Block payload

```
digest     hash_size bytes      absent if hash_size is 0
records    statsize bytes       triples: skip, length, distance
literals   literal_bytes bytes
```

The three parts follow each other with no padding. The records end exactly at
`statsize`; a triple cut short is corrupt. Values are raw: no base length is
subtracted and nothing is rounded or scaled.

The meaning of `skip`, `length` and `distance` (Future-LZ: source order,
`source = block_start + sum of skips`, `destination = source + distance`) is
in `format-v6.md` §2.7.

## 3. Decoding a block

For a block that covers `[block_start, block_end)`:

1. Read its records and add the matches to the pending ones.
2. Order the pending matches by destination.
3. Go through the output positions of the block in order. Where a match
   covers the position, copy from `source + (position - destination)`;
   otherwise take the next literal.
4. The literals must be used up exactly at `block_end`.
5. Check the digest over the block's bytes.
6. Drop the matches that end at or before `block_end`; keep the others for
   the next block.

**Example.** The fixture `text-m3.osr` has one block with `origsize`
4,194,304, 1,024 literals and one record, `(skip 512, length 4193280,
distance 69)`:

- `source` = 0 + 512 = 512 and `destination` = 512 + 69 = 581;
- 581 literals fill positions 0 to 580;
- the match writes 4,193,280 bytes from position 581. It reads from 512, 69
  bytes behind, so it repeats what it writes;
- the last 443 literals fill the rest: 581 + 4,193,280 + 443 = 4,194,304.

## 4. Dup entries

The dup meta (`format-v6.md` §2.8) has `chunk_count` entries, in input order:

```
new chunk:   tag u8 = 0, length u32       the next `length` bytes of the body
reference:   tag u8 = 1, index varint     a copy of an earlier new chunk
```

New chunks are numbered from 0 in the order they appear. The input is the
concatenation of the chunks.

A decoder rejects the archive when:

- the tag is not 0 or 1, or an entry is cut short;
- a reference points to a chunk that has not appeared yet;
- the number of new chunks is not `unique_count`;
- there are bytes between the last entry and `meta_crc`;
- the lengths of the new chunks do not add up to the size of the body, which
  is the header's `original_size`;
- the size of the rebuilt input does not fit in 64 bits.

The size of the rebuilt input is not stored: it is the sum over the entries.
`osrep -i` computes it as `restored_size`. It is not bounded by the archive's
size, because a reference of a few bytes can stand for a whole chunk.

How the input is cut into chunks is the encoder's choice. OSREP's chunkers
are described in `cli.md` (`-m1`, `-m2`, `-dup`).
