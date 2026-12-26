# Pinned archives of format v8

**Frozen** with the format (`spec/format-v8.md`, OSREP 1.3.0): every later
reader must decode them to the same bytes. `tests/v8_near.sh` checks it. Do not
make them again; new cases may be added.

`outputs.sha256` has the sha256 of what each archive decodes to.
`manifest.tsv` is `sha256 <TAB> id <TAB> input <TAB> args`. Written by the 1.2.0
encoder with `--seed=7`, except `tiny-m7-section`: it is `tiny-m7-l32` with
one more extension section, not critical and of an unknown type (`v8_fixtures.py
section`), which a reader ignores. The inputs come from `tests/gen_corpus.sh` and
`inputs.py`. `nversions` has patches; with 5,000-byte blocks its matches and
their patches cross blocks.
