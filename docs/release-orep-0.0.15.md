# OREP 0.0.15 — faster with threads, and two data-safety fixes (pre-release)

Same stream format (4): 0.0.14 and earlier format-4 decoders read these
streams. The encoded bytes change at `-l512` and above and at `-l32` and
below.

## Fixes

- **A read error on the input was taken for its end.** If the disk or the
  network failed half way, `orep` wrote a valid stream of the part it had
  read and exited with 0. It is now an error (exit 1) and the output is
  deleted. Earlier versions have this problem.
- 32-bit programs: a table of 4 GiB or more (for example `-l16 -w1400m` on
  stdin) ended in an access violation. It is now an out-of-memory error.
- A missing memory barrier could, in theory, make `OrepEncEnd` wait for ever
  on ARM64. Never seen in practice.
- `OrepEncMemory` was a few KB short.

## Faster

- With 4 threads, about 25 % less time than 0.0.14 over three test sets
  (7.2 s against 9.6 s in all), and REP takes 9.4 s for the same work.
  REP is still faster on very repetitive data at `-l32`.
- The program uses 4 threads by default (it was 2), or one per CPU with
  fewer CPUs. The stream is the same with any number of threads.

## Smaller

- `-l512` and above find more of the matches that are just long enough.
- `-l32` with a 96 MB window needs 265 MB instead of 314 MB.

## Unit (`orep.pas`)

- `TOrepParams.Density`: the new default 0 picks the density from `MinLen`.
- New field `TOrepParams.DirectOut` (default 0 = off): call
  `OrepParamsDefault` before setting fields, as always.
- New calls that avoid copies: `OrepEncRoom` / `OrepEncFilled` (input) and,
  with `DirectOut`, `OrepEncPeek` / `OrepEncSkip` (output).
- The unit still defaults to one thread.
