# The `.osr` v6 format

**Normative.** This describes the v6 container as OSREP writes and reads it
(checked against 1.0.0). OSREP has two frozen formats of its own, and a draft:

| format | magic | written by | spec |
|---|---|---|---|
| v6 | `OSR6` | `-m0`..`-m5`, `-dup`, and `libosrep`'s `osrep_compress*()` with methods 1 to 5 | this file and `payload.md` |
| v7 | `OSR7` | `-m6`, the default of the command line | `format-v7.md` |
| v8 | `OSR8` | `-m7`; **draft** | `format-v8.md` |

Every reader in OSREP reads all of them, except the embeddable `-m6` unit
(`osrep_m6.pas`), which reads v7 and v8 only. v7 takes the header, the seed, the
footer, the CRC and the digests from this file.

**Frozen on 2026-12-24**, as v7 is since 0.0.15. The layout and the meaning of
a v6 archive do not change any more: a change needs a new magic. Every 1.x
release reads v6. The pinned archives in `tests/fixtures/v6/` and
`tests/fixtures/v6-new/` must keep decoding.

Section numbers are stable: the source code refers to them.

## 1. Conventions and scope

- Integers are little-endian and unsigned. `u8`, `u32` and `u64` are 1, 4 and
  8 bytes. `varint` is the LEB128 of `payload.md` §1.
- Offsets count from the first byte of the archive.
- An archive is one file or one stream from start to end: header, seed,
  blocks, optional dup meta, footer. The reader needs a seekable input,
  because the footer is at the end.
- OSREP reads the v6 archives in `tests/fixtures/v6/`, written by Omega SREP
  3.0.0. It does not read or write SREP's containers or the formats v1 to v5.
- "Corrupt" means that a reader must reject the archive (exit code 4 in the
  command line, `OSREP_E_DATA` in the library).

## 2. Layout

```
header        28 bytes                    §2.1
seed          seed_size bytes             §2.6 (0 without a digest)
block 1 .. block N                        §2.2
dup meta      meta_size bytes             §2.8 (only with flags bit 0)
footer        36 bytes                    §2.3
```

There are no bytes between these parts.

### 2.1. Header

```
magic          u32   "OSR6" (bytes 4F 53 52 36)
version        u8    6
flags          u8    bit 0 = the archive has a dup meta; other bits 0
hash_id        u8    the digest, §2.6
hash_size      u8    digest bytes per block; 0 = no digest
max_match      u32   the encoder's block size (see below)
block_count    u32
original_size  u64   sum of the blocks' origsize
header_crc     u32   CRC-32C of the 24 bytes before it
```

- `max_match` is informative. OSREP writes its block size there. Other
  encoders may not (the Omega SREP 3.0.0 fixtures hold other values), so a
  reader must not derive the block size from it.
- With `-dup`, `original_size` is the size of the deduplicated body, not that
  of the input (§2.8).
- An empty input has `block_count` 0 and `original_size` 0.

### 2.2. Block

```
literal_bytes  u32
origsize       u32   bytes this block adds to the output
statsize       u32   bytes of match records; 0 = no records
block_crc      u32   CRC-32C of the payload: everything below
digest         hash_size bytes      §2.6
records        statsize bytes       §2.7
literals       literal_bytes bytes
```

`block_crc` covers exactly the bytes stored in the archive, not the
reconstructed data, so damage is found without decoding.

`origsize` is at most 4 GiB - 1, the largest `u32`, and has no lower limit. A
reader takes any value; it may refuse a block for lack of memory, but not as
corrupt.

`literal_bytes` and `statsize` do not depend on each other. Three cases look
odd and are valid:

- `literal_bytes == origsize` and `statsize == 0`: a stored block;
- `literal_bytes == origsize` and `statsize != 0`: no match writes in this
  block, and its records feed later blocks (§2.7);
- `literal_bytes < origsize` and `statsize == 0`: records of earlier blocks
  write in this one.

`block_start`, used below, is the sum of the `origsize` of the blocks before.

### 2.3. Footer

```
magic          u32   "OSRF" (bytes 4F 53 52 46)
block_count    u32   the same as in the header
stat_size      u64   sum of the blocks' statsize
meta_offset    u64   offset of the dup meta; 0 without one
meta_size      u32   bytes of the dup meta; 0 without one
blocks_crc     u32   CRC-32C of all block_crc values, in order (4 bytes each)
footer_crc     u32   CRC-32C of the 32 bytes before it
```

There is no digest of the whole file. Each block's digest covers its own
data, and `blocks_crc` ties the sequence of blocks to the footer.

**Verifying without decoding** (`osrep --verify`) checks the header, the
footer, the sizes and counts, every `block_crc`, `blocks_crc`, and the dup
meta's magic, version and CRC. It does not read the records, recompute the
digests or walk the dup chunk table, so an archive built wrongly but with
right CRCs passes `--verify` and is rejected by `-d`.

### 2.4. Determinism

The same input, options and seed give the same archive on every platform and
with any number of threads. In particular, the chunk boundaries of `-m1`,
`-m2` and `-dup` do not depend on the CPU: there is one boundary hash and no
CPU detection. Code that uses CPU instructions (CRC-32C with SSE4.2) must
give the same values as the portable code.

### 2.5. CRC-32C parameters

Every CRC in v6 and v7 is a CRC-32C (Castagnoli) with:

- reflected polynomial `0x82F63B78`;
- initial value `0`;
- no final XOR;
- the least significant bit of each byte first.

This is **not** the common CRC-32C, which starts at and ends with an XOR of
`0xFFFFFFFF`: those values do not match. With these parameters a CRC can be
continued over consecutive buffers by passing the previous value as the
initial one. `blocks_crc` starts at 0.

### 2.6. Block digest and seed

The digest covers the `origsize` reconstructed bytes of the block (with
`-dup`, bytes of the deduplicated body). A decoder recomputes it and rejects
a difference.

| `hash_id` | algorithm | `hash_size` | `seed_size` | OSREP |
|---:|---|---:|---:|---|
| 0 | MD5 | 16 | 0 | reserved |
| 1 | none | 0 | 0 | writes (`-hash-`) and reads |
| 2 | SHA-1 | 20 | 0 | reserved |
| 3 | SHA-512 | 64 | 0 | reserved |
| 4 | VHASH-128 | 16 | 32 | writes (default) and reads |
| 5 | SipHash-2-4 | 8 | 16 | reserved |

- `hash_size` 0 means "no digest": there are no digest bytes and no seed, and
  `hash_id` is ignored. OSREP writes `hash_id` 1.
- Any other `hash_size` must be the one in the table for that `hash_id`;
  otherwise the archive is corrupt.
- The seed follows the header. Its size comes from this table; it is not
  stored.
- "Reserved": the number is taken and has these sizes, but an encoder must not
  write it, and a reader does not have to implement it. OSREP does not: `-d`
  and `--verify` stop with "digest type not supported" (exit 4;
  `OSREP_E_UNSUPPORTED` in the library). `-i` still shows the archive.

`hash_id` 4 is **VHASH-128 without a nonce**, from the public VMAC
implementation (Ted Krovetz, Wei Dai), not the complete VMAC: `vmac()` adds a
nonce and gives another tag. The parameters are `VMAC_KEY_LEN` = 256 (the key
is the 32 seed bytes), `VMAC_TAG_LEN` = 128 and `VMAC_NHBYTES` = 4096. The
digest is the two 64-bit words that `vhash` returns, each little-endian. The
length tweak is `(len mod 4096) * 8`. Test vector: `text.bin` (4 MiB, from
`tests/golden/inputs.sh`) with the seed in the fixture `text-m3.osr` gives
`94303bebcecb2d284461e5972eebbaf0`.

The counter of the key derivation is the last byte of the AES input block
alone, as in the public code. It wraps: the NH key takes 257 blocks here, and
the 257th repeats the first. An input under about 4 KiB does not show the
difference; the test vector does.

### 2.7. Match records: Future-LZ

The records of a block are a sequence of varint triples that fills `statsize`
bytes exactly; there is no count and no end marker:

```
skip       varint   advance of the source pointer
length     varint   match length, at least 1
distance   varint   destination - source, at least 1
```

Matches are stored in **source** order, in the block their source starts in
or in an earlier one:

```
running_skip = 0                     (in every block)
for each record:
    running_skip = running_skip + skip
    source       = block_start + running_skip
    destination  = source + distance
```

`skip` is added **before** `source` is computed: a first record with
`skip` = 512 has `source` = `block_start` + 512.

A match copies `length` bytes from `source` to `destination`.

- `distance < length` is valid: the copy is byte by byte, in increasing
  order, and repeats what it has just written.
- The source and the destination must be inside the original data:
  `source < original_size` and `destination + length <= original_size`.
- A match may cross a block boundary, and its destination may be in a later
  block. A decoder therefore keeps the matches that are still pending,
  ordered by destination.
- Each block's literals fill, in order, the bytes of
  `[block_start, block_start + origsize)` that no match covers. They must be
  consumed exactly.
- **Overlapping destinations.** An encoder must not write two matches that
  write the same byte. A reader accepts them, up to the limit in §3, and
  gives each output byte `p`, in increasing order, one value: if any match
  covers `p`, `out[p] = out[p - distance]` with the `distance` of the one with
  the highest `destination` (the last record of the archive among equals);
  otherwise the next literal.
- Without overlaps, `sum(length) + sum(literal_bytes) = original_size` for the
  whole archive. This does not hold for each block when matches cross blocks.
- `sum(skip)` is not a count of literals.

`payload.md` has the decoding steps and a worked example.

### 2.8. Dup meta

With `flags` bit 0, the blocks hold a deduplicated **body**: the distinct
chunks of the input, one after the other in order of first appearance. The
meta tells how to rebuild the input from it. It starts at `meta_offset`, ends
where the footer begins, and is:

```
magic         u32   "DUPR" (bytes 44 55 50 52)
version       u32   1
chunk_count   u64   chunks of the input
unique_count  u64   distinct chunks
entries             chunk_count entries, payload.md §4
meta_crc      u32   CRC-32C of the meta before this field
```

Without the flag, `meta_offset` and `meta_size` are 0.

## 3. Rejection rules

A reader rejects an archive when any of these holds:

- it is too short for its header, seed and footer;
- a magic, the version, or a flag bit other than bit 0 is not as above;
- `header_crc`, a `block_crc`, `blocks_crc`, `footer_crc` or `meta_crc` does
  not match;
- `hash_id` and `hash_size` are not a pair of §2.6;
- `block_count` differs between the header and the footer, or the blocks do
  not fit in the archive;
- a block's payload passes the end of the block area, or there are bytes
  between the last block and the meta or the footer;
- `original_size` or `stat_size` is not the sum of the blocks' values;
- the dup flag and the footer's meta fields do not agree, or the meta does
  not end at the footer;
- `literal_bytes > origsize` in a block;
- a varint is malformed (`payload.md` §1) or passes the end of the records, or a
  record breaks a rule of §2.7;
- literals are missing or left over in a block;
- a digest does not match;
- the dup meta breaks a rule of `payload.md` §4.

A varint that is not minimal (`80 00` for 0) is accepted.

`--verify` checks the subset in §2.3.

**Limits against hostile archives.** The reader checks the declared sizes
before it allocates by them: the `origsize` values must add up to
`original_size`, and the literals plus the match lengths must be enough to
cover it. The match lengths of the whole archive may add up to at most 4 times
`original_size`. Without overlapping destinations they add up to at most once
(§2.7). Without a limit, a record of a few bytes can cost the work of a
whole block. `tests/hostile.sh` and `tests/fuzz_v6.sh` test these limits.

Another `OSR` magic with a higher digit (`OSR9`) means a newer OSREP wrote the
archive, not that it is damaged. To 1.0.x that is also `OSR8` (`format-v8.md`,
a draft).

## 4. What an encoder must do

The match finder is free: the format does not ask for any particular set of
matches, only for a valid archive that decodes to the input.

1. **Blocks.** Split the input (or the dup body) into blocks. `origsize` is a
   `u32`.
2. **Digest.** Compute it over the block's original bytes, with the seed of
   the header.
3. **Records.** Write them in source order. The first `skip` of a block is
   `source - block_start`; the next ones are the difference with the previous
   source. Destinations must not overlap.
4. **Literals.** The bytes that no match covers, in output order.
5. **CRCs, sizes and counts** as in §2.
6. **Determinism.** The same input, options and seed give the same bytes. No
   system randomness.

There is no obligation to reproduce the bytes of any other program.

## 5. What OSREP's encoder does (not part of the format)

- The default block is 8 MiB; at most 2 GiB - 1. All blocks but the last
  have the same size.
- Matches stay inside their block (source and destination).
- `-m0`, `-m1` and `-m2` write no records: every block is stored
  (`literal_bytes == origsize`, `statsize == 0`).
- The seed is 32 bytes derived from `--seed=N` (default 0) with SplitMix64;
  it is the same on every run.

## 6. How the decoder works (not part of the format)

- When every match stays inside its block and none overlap, blocks are decoded
  one by one.
- Otherwise the output is produced in order through a window that keeps only
  the bytes that pending matches still read. Its size depends on the
  distances in the archive.
- With `-dup`, the command line writes a body over 32 MiB to a temporary
  file and rebuilds the input from there; a smaller one stays in memory.
  The file is private to the run and goes to `--temp`.
  The library's in-memory calls keep the body in memory.

## 7. Tests that pin the format

- `tests/v6_read.sh`: the ten fixtures of `tests/fixtures/v6/` (written by
  Omega SREP 3.0.0), and damaged ones.
- `tests/v6_encode.sh`: round trips, and the four archives of
  `tests/fixtures/v6-new/` (written by OSREP).
- `tests/decode_blockwise.sh`: both decoding paths.
- `tests/v6_rules.py`, run by `tests/hostile.sh`: overlapping destinations and
  all-literal blocks with records, against a decoder written from §2.7.
- `tests/big_2gib.sh`: blocks of 4 GiB - 1.

## 8. Decisions made at the freeze

These points were open until 2026-12-24. No archive that OSREP writes was
affected.

1. **Digests 0, 2, 3 and 5** are reserved (§2.6).
2. **All-literal blocks with records** are valid (§2.2). The text called them
   corrupt; the reader always took them.
3. **Overlapping destinations** have one meaning (§2.7). Up to 0.2.0 the reader
   had two: when every match stayed in its block, a match that read its own
   output could miss the bytes that another one wrote over it.
4. **Block size**: up to 4 GiB - 1, with no lower limit (§2.2).
