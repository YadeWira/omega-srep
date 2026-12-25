# inputs.py CORPUS_DIR: the inputs of these fixtures that gen_corpus.sh does
# not make: nversions.bin, 64 KiB of random.bin three times with 40 changes
# in 32-bit numbers in each copy, and empty.bin
import sys

d = sys.argv[1]
r = open(d + '/random.bin', 'rb').read()[:65536]
out = bytearray(r)
for v in range(1, 3):
    b = bytearray(r)
    for k in range(40):
        p = ((k * 7919 + v * 104729) % (len(b) - 8)) & ~3
        x = int.from_bytes(b[p:p + 4], 'little') + 4096 * v
        b[p:p + 4] = (x & 0xffffffff).to_bytes(4, 'little')
    out += b
open(d + '/nversions.bin', 'wb').write(out)
open(d + '/empty.bin', 'wb').close()
