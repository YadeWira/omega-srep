# An input where the newest repeat and the longest one start at different
# places, for tests/v7_longrange.sh.  Up to 1.0.0, -m6 --for=xz compared the
# source of one with the destination of the other: with -Co it stopped with
# "Arithmetic overflow", and without it a near repeat could pass for a far one.
import random, sys
R = random.Random(5187)
b = bytearray(R.randbytes(1024))
for _ in range(20):
    P = R.randbytes(R.choice([40, 48, 60]))
    per, tl = R.randint(3, 16), R.randint(18, 40)
    F = P + R.randbytes(R.choice([90, 100, 150, 300])) + (R.randbytes(per) * 20)[:tl]
    pre = b''.join(R.randbytes(9) + P[k:k + 20] for k in range(0, len(P), 14))
    b += R.randbytes(R.randint(0, 16)) + F + R.randbytes(20000) + pre
    b += R.randbytes(R.randint(1, 16)) + P + R.randbytes(R.randint(20, 60)) + F + R.randbytes(20)
open(sys.argv[1], 'wb').write(b)
