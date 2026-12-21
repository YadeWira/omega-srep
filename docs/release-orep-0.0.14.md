# OREP 0.0.14 — the two-thread default now works on Linux (pre-release)

## Fix

- On Linux the `orep` program ran **one** encoder thread by default.
  0.0.13 announced two, but Free Pascal 3.2.2 reports one CPU there, so
  the default never changed. `orep` now counts the CPUs itself (Linux and
  macOS). On silesia.tar (203 MB) the default goes from 1.8 s to 0.9 s,
  as `-t2` did.

Streams are the same bytes with any number of threads, so nothing changes
in the output. The format (4), the `orep.pas` unit's behaviour and the C
core are unchanged; the unit still defaults to one thread.

## Tests

- The suite now counts the threads of a running `orep` (default, `-t2`,
  `-t1`); the old check only compared outputs, which cannot see this.
