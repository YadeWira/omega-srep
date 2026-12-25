# Archives of the v8 draft

Written by the 1.2.0 encoder (`-m7`, `--seed=7`). `draft-1.1/` has the same ones
written by 1.1.0, whose draft had no limits: OSREP still reads them. **The format is a draft**
(`spec/format-v8.md`): if it changes before it is frozen, these are made
again. `tests/v8_near.sh` checks that they still decode.

`manifest.tsv` is `sha256 <TAB> id <TAB> input <TAB> args`. The inputs come
from `tests/gen_corpus.sh` and `inputs.py`. `nversions` has patches; with
5,000-byte blocks its matches and their patches cross blocks.
