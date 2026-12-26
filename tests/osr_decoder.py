#!/usr/bin/env python3
"""Independent decoder of the .osr v7 and v8 formats, written from spec/
(format-v6.md, format-v7.md, format-v8.md, payload.md) and from the public
description of VMAC for the digest, not from the source.

    osr_decoder.py IN OUT        decode
    osr_decoder.py --verify IN   the checks of --verify only

Exit codes: 0 good, 4 corrupt, 5 valid but not supported by this reader.
Slow and simple on purpose: it holds everything in memory.
"""
import struct
import sys

M64 = (1 << 64) - 1


class Corrupt(Exception):
    pass


class Unsupported(Exception):
    pass


def need(cond, msg):
    if not cond:
        raise Corrupt(msg)


# CRC-32C, initial value 0 and no final XOR (format-v6 2.5)

def _crc_table():
    t = []
    for i in range(256):
        for _ in range(8):
            i = (i >> 1) ^ (0x82F63B78 if i & 1 else 0)
        t.append(i)
    return t


CRC_T = _crc_table()


def crc32c(data, c=0):
    t = CRC_T
    for b in data:
        c = t[(c ^ b) & 255] ^ (c >> 8)
    return c


# VHASH-128 without a nonce (format-v6 2.6)

def _sbox():
    s, p, q = [0] * 256, 1, 1
    while True:
        p = (p ^ (p << 1) ^ (0x11B if p & 128 else 0)) & 255
        q = (q ^ (q << 1)) & 255
        q = (q ^ (q << 2)) & 255
        q = (q ^ (q << 4)) & 255
        if q & 128:
            q ^= 9
        r = q * 0x101
        s[p] = ((r ^ r >> 7 ^ r >> 6 ^ r >> 5 ^ r >> 4) & 255) ^ 0x63
        if p == 1:
            break
    s[0] = 0x63
    return s


SBOX = _sbox()


class AES256:
    def __init__(self, key):
        w, rcon = [list(key[i:i + 4]) for i in range(0, 32, 4)], 1
        for i in range(8, 60):
            t = w[-1]
            if i % 8 == 0:
                t = [SBOX[x] for x in t[1:] + t[:1]]
                t[0] ^= rcon
                rcon <<= 1
            elif i % 8 == 4:
                t = [SBOX[x] for x in t]
            w.append([a ^ b for a, b in zip(w[i - 8], t)])
        self.rk = [sum(w[i:i + 4], []) for i in range(0, 60, 4)]

    def encrypt(self, block):
        s = [a ^ b for a, b in zip(block, self.rk[0])]
        for r in range(1, 15):
            s = [SBOX[s[(i + 4 * (i % 4)) % 16]] for i in range(16)]
            if r < 14:
                o = []
                for c in range(0, 16, 4):
                    a = s[c:c + 4]
                    x = a[0] ^ a[1] ^ a[2] ^ a[3]
                    for i in range(4):
                        y = a[i] ^ a[(i + 1) % 4]
                        o.append(a[i] ^ x ^ (y << 1 ^ (0x11B if y & 128 else 0)))
                s = o
            s = [a ^ b for a, b in zip(s, self.rk[r])]
        return bytes(s)


class VHash:
    NH = 4096
    P127 = (1 << 127) - 1
    P64 = (1 << 64) - 257

    def __init__(self, key):
        aes = AES256(key)

        def words(tag, n):
            i = 0
            while n is None or i < n:
                # the counter of the public vmac.c is the last byte alone, so
                # the 257th block of the NH key is the first one again
                yield struct.unpack('>QQ', aes.encrypt(
                    bytes([tag]) + bytes(14) + bytes([i & 255])))
                i += 1
        self.nh = [x for p in words(0x80, 257) for x in p]
        mask = 0x1FFFFFFF1FFFFFFF
        self.poly = [(a & mask) << 64 | (b & mask) for a, b in words(0xC0, 2)]
        self.l3, gen = [], words(0xE0, None)
        while len(self.l3) < 2:
            a, b = next(gen)
            if a < self.P64 and b < self.P64:
                self.l3.append((a, b))

    def digest(self, data):
        out = []
        n = len(data)
        for t in range(2):
            k, acc = self.nh[2 * t:], self.poly[t]
            for at in range(0, n, self.NH):
                part = bytes(data[at:at + self.NH])
                part += bytes(-len(part) % 16)
                m = struct.unpack('<%dQ' % (len(part) // 8), part)
                h = sum(((a + x) & M64) * ((b + y) & M64) for a, b, x, y in
                        zip(m[::2], m[1::2], k[::2], k[1::2]))
                h &= (1 << 126) - 1
                acc = acc + h if at == 0 else (acc * self.poly[t] + h) % self.P127
            acc = (acc + ((n % self.NH * 8) << 64)) % self.P127
            hi, lo = divmod(acc, (1 << 64) - (1 << 32))
            k1, k2 = self.l3[t]
            out.append((hi + k1) % self.P64 * ((lo + k2) % self.P64) % self.P64)
        return struct.pack('<QQ', *out)


# Containers

DIGESTS = {0: (16, 0), 1: (0, 0), 2: (20, 0), 3: (64, 0), 4: (16, 32), 5: (8, 16)}
MAX_EXT = 64 << 10
LIMITS = 1            # section type
MAX_BLOCK = 256 << 20


def varint(b, p, end):
    """payload.md 1: a value over 64 bits or past `end` is corrupt. OSREP also
    refuses more than 10 bytes, even if the rest are padding; the text does
    not say it (2026-12-24)."""
    v = shift = 0
    while True:
        need(p < end, 'varint cut short')
        need(shift < 70, 'varint over 10 bytes')
        c = b[p]
        p += 1
        v |= (c & 127) << shift
        need(v <= M64, 'varint over 64 bits')
        shift += 7
        if c < 128:
            return v, p


def column(b, p, end, n):
    out = []
    for _ in range(n):
        v, p = varint(b, p, end)
        out.append(v)
    return out, p


class Archive:
    """Reads all but the contents of the blocks; raises on every rule that
    --verify checks."""

    def __init__(self, a):
        self.a = a
        need(len(a) >= 28 + 36, 'short')
        magic, self.version, flags, hash_id, self.hash_size, _, blocks, \
            self.size, hcrc = struct.unpack('<4sBBBBIIQI', a[:28])
        need((magic, self.version) in ((b'OSR7', 7), (b'OSR8', 8)), 'magic')
        need(crc32c(a[:24]) == hcrc, 'header crc')
        need(flags == 0, 'flags')
        if self.hash_size:
            need(hash_id in DIGESTS and DIGESTS[hash_id][0] == self.hash_size,
                 'digest size')
            if hash_id != 4:
                raise Unsupported('digest type')
        p = 28 + (DIGESTS[hash_id][1] if self.hash_size else 0)
        foot = len(a) - 36
        need(p <= foot, 'short')
        self.seed = a[28:p]
        magic, fblocks, stat, moff, msize, bcrc, fcrc = \
            struct.unpack('<4sIQQIII', a[foot:])
        need(magic == b'OSRF', 'footer magic')
        need(crc32c(a[foot:foot + 32]) == fcrc, 'footer crc')
        need(fblocks == blocks, 'block count')
        need(moff == 0 and msize == 0, 'meta')
        need(stat >= 12, 'table size')
        self.sections = []
        self.limits = None      # v7
        if self.version == 8:
            p = self.extensions(p, foot - stat)
        need(p + stat <= foot, 'table size')
        self.table(p, p + stat)
        self.read_blocks(p + stat, foot, blocks, bcrc)

    def extensions(self, p, end):
        a = self.a
        need(p + 8 <= end, 'extension area')
        n, = struct.unpack_from('<I', a, p)
        need(n <= MAX_EXT and p + 8 + n <= end, 'extension area')
        q = p + 4 + n
        need(crc32c(a[p:q]) == struct.unpack_from('<I', a, q)[0],
             'extension crc')
        p += 4
        while p < q:
            need(p + 8 <= q, 'section')
            kind, flags, size = struct.unpack_from('<HHI', a, p)
            p += 8
            need(size <= q - p, 'section')
            if flags & ~1 or (flags and kind != LIMITS):
                raise Unsupported('section %d: a newer OSREP wrote this' % kind)
            if not self.sections:
                need((kind, flags, size) == (LIMITS, 1, 16), 'limits')
                self.limits = struct.unpack_from('<IIQ', a, p)
                need(self.limits[0] <= MAX_BLOCK, 'max_origsize')
            else:
                need(kind != LIMITS, 'second limits')
            self.sections.append((kind, flags, a[p:p + size]))
            p += size
        need(self.sections, 'no limits')
        return q + 4

    def table(self, p, end):
        a = self.a
        end -= 4
        need(crc32c(a[p:end]) == struct.unpack_from('<I', a, end)[0],
             'table crc')
        n, = struct.unpack_from('<Q', a, p)
        need(n <= (end - p - 8) // 3, 'match count')
        gap, p = column(a, p + 8, end, n)
        length, p = column(a, p, end, n)
        dist, p = column(a, p, end, n)
        need(p == end, 'bytes after the table')
        self.matches, at = [], 0
        for g, l, d in zip(gap, length, dist):
            dst = at + g
            at = dst + l
            need(l >= 1 and 1 <= d <= dst and at <= self.size, 'match')
            need(self.limits is None or d <= self.limits[2], 'max_distance')
            self.matches.append((dst, l, d))

    def read_blocks(self, p, end, count, blocks_crc):
        a, self.blocks, seq, total = self.a, [], 0, 0
        for _ in range(count):
            need(p + 16 + self.hash_size <= end, 'block')
            lit, orig, patch, crc = struct.unpack_from('<IIII', a, p)
            p += 16
            need(lit <= orig, 'literals over origsize')
            if self.version == 7:
                need(patch == 0, 'statsize')
            need(patch <= 2 * (orig - lit) + 10, 'patch_bytes')
            need(self.limits is None or orig <= self.limits[0] and
                 patch <= self.limits[1], 'over the limits')
            q = p + self.hash_size + patch + lit
            need(q <= end, 'block')
            need(crc32c(a[p:q]) == crc, 'block crc')
            seq = crc32c(struct.pack('<I', crc), seq)
            self.blocks.append((orig, p, p + self.hash_size,
                                p + self.hash_size + patch, q))
            total += orig
            p = q
        need(p == end, 'bytes after the blocks')
        need(seq == blocks_crc, 'blocks crc')
        need(total == self.size, 'original_size')


def read_patches(a, p, end):
    """The columns; the values stay as bytes because their widths depend on
    the matches."""
    if p == end:
        return [], b''
    n, p = varint(a, p, end)
    need(n <= (end - p) // 2, 'patch count')
    skips, p = column(a, p, end, n)
    return skips, a[p:end]


def decode(a):
    ar = Archive(a)
    need(sum(q - l for _, _, _, l, q in ar.blocks) +
         sum(m[1] for m in ar.matches) == ar.size, 'literals and matches')
    vhash = VHash(ar.seed) if ar.hash_size else None
    out, mi = bytearray(), 0
    for orig, p_dig, p_pat, lp, lend in ar.blocks:
        start = len(out)
        end = start + orig
        skips, values = read_patches(a, p_pat, lp)
        pi = vp = 0
        left = skips[0] if skips else None     # matched bytes to the next patch
        while len(out) < end:
            pos = len(out)
            while mi < len(ar.matches) and sum(ar.matches[mi][:2]) <= pos:
                mi += 1
            dst, length, dist = ar.matches[mi] if mi < len(ar.matches) \
                else (ar.size, 0, 0)
            if pos < dst:
                n = min(dst, end) - pos
                need(n <= lend - lp, 'literals missing')
                out += a[lp:lp + n]
                lp += n
                continue
            stop = min(dst + length, end)
            while pos < stop:
                n = stop - pos if left is None else min(stop - pos, left)
                copy(out, dist, n)
                pos += n
                if left is None:
                    continue
                left -= n
                if left or pos == stop:
                    continue
                w = min(4, stop - pos, dist)
                need(vp + w <= len(values), 'values missing')
                v = int.from_bytes(out[pos - dist:pos - dist + w], 'little') + \
                    int.from_bytes(values[vp:vp + w], 'little')
                out += (v & ((1 << 8 * w) - 1)).to_bytes(w, 'little')
                vp += w
                pos += w
                pi += 1
                left = skips[pi] if pi < len(skips) else None
        need(left is None, 'patch past the matches')
        need(vp == len(values), 'values left over')
        need(lp == lend, 'literals left over')
        if vhash:
            need(vhash.digest(out[start:]) == a[p_dig:p_pat], 'digest')
    need(len(out) == ar.size, 'size')
    return bytes(out)


def copy(out, dist, n):
    """Byte by byte in meaning: with dist < n it repeats its own output."""
    while n:
        k = min(n, dist)
        at = len(out) - dist
        out += out[at:at + k]
        n -= k


def main(argv):
    try:
        if len(argv) == 3 and argv[1] == '--verify':
            with open(argv[2], 'rb') as f:
                Archive(f.read())
        elif len(argv) == 3:
            with open(argv[1], 'rb') as f:
                data = decode(f.read())
            with open(argv[2], 'wb') as f:
                f.write(data)
        else:
            sys.exit(__doc__)
    except Corrupt as e:
        print('corrupt:', e, file=sys.stderr)
        return 4
    except Unsupported as e:
        print('unsupported:', e, file=sys.stderr)
        return 5
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
