# OSREP 0.2.1 — Windows XP, progress and cancellation for embedders (pre-release)

**2026-12-24.** The last trial release planned before 1.0.0. Archives are byte
for byte those of 0.2.0.

## Fixes

- **Windows XP:** the x86 program and the units did not start there; they
  asked for a system function that arrived with Windows Vista. No message was
  shown.
- **Overlapping matches in a v6 archive** now have one meaning. The decoder had
  two ways to restore them, and they could give different bytes when a match
  read its own output. OSREP never writes such archives.
- `osrep_encoder.pas` in a Unix program without `cthreads`: `-m3` to `-m5` stay
  on the calling thread, as `-m6` did, instead of ending the program.

## New for programs that embed OSREP

- **Progress and cancellation:** `OsrepSetHooks` and `OsrepClearHooks`, in
  `osrep_format.pas`. They are called on the calling thread only. A cancelled
  call returns `OSREP_M6_E_CANCELLED` (7).
- **`-dOSREP_NO_THREADS`** for static Linux executables, where the threads of
  Free Pascal 3.2.2 end in an access violation.

Asked for by the loly project.

## Also

- **The v6 format is frozen**, as v7 is. Every 1.x release will read both.

## Platforms

Linux x86_64, x86 and ARM64; Windows x64 and x86. **macOS support is
theoretical:** this release was not tested on a Mac and has no macOS binary.
