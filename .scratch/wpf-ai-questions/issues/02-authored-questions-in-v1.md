# 02: Authored Questions in v1

**What to build:** v1 owns an Authored Questions file and shows its entries wherever the Catalog appears. Salvage the read, merge and label code from the prior-art folder (`v1/` and `v1-authored-questions.diff`; see the spec) and keep the file format from its `v2/docs/authored-questions.md`. v1 is now the only writer of the file (ADR 0002). The shipped Catalog is never modified.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] `authored-questions.json` in the data folder holds Authored Questions in a versioned format documented in the repo; v1 reads and writes it, saving atomically
- [x] A function adds an Authored Question (Category, Probe, Guide, accepted date) for ticket 03 to call
- [x] The Question Library lists Authored Questions under their Category with an "AUTHORED" label; they are searchable, and the manager can delete one there
- [x] Build from Catalog and Pick from Catalog offer Authored Questions alongside shipped ones, and a Kit stores its own copy (deleting an Authored Question never changes a Kit)
- [x] A missing, empty or corrupt file is ignored with a log warning, and v1 starts normally; an Authored Question whose Category isn't in the Catalog is skipped with a warning
- [x] `data/categories.json` is never modified
- [x] `test/smoke.ps1` gains checks for add, delete, merge, missing file, corrupt file and an unchanged Catalog, and still passes in full
