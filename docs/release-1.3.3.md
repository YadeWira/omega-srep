# OSREP 1.3.3

**2027-01-01.** A fix for programs that compile the Pascal units themselves. The
archives of every method are byte for byte those of 1.3.2, and the programs and
libraries of this release behave as those of 1.3.2 did.

## Fixed

- **`-m3`, `-m4` and `-m5` in a pure Pascal build with run-time checks.** With
  `-dOSREP_NO_NATIVE` and `-Cr` (range checks) or `-Co` (overflow checks), compressing
  almost any data stopped with "Range check error". The hashes wrap on purpose, and
  the checks were not off around them. No wrong archive was written, and decoding
  was not affected. Builds with the C objects, such as the binaries of earlier
  releases, never had it. Reported by loly.

Both suites of the units now also run the Pascal code with the checks on.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86, from XP SP3 on. **macOS
support is theoretical:** this release has no macOS binary.
