# 02: Authored Questions in v1

**What to build:** v1 owns an Authored Questions file and shows its entries wherever the Catalog appears. Salvage the read, merge and label code from `archive/v2-webapp-ai` (`lib/Data.ps1`, `views/QuestionLibrary.ps1`, `views/InterviewKits.ps1`) and keep the file format from `v2/docs/authored-questions.md` on that tag. v1 is now the only writer of the file (ADR 0002). The shipped Catalog is never modified.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] `authored-questions.json` in the data folder holds Authored Questions in a versioned format documented in the repo; v1 reads and writes it, saving atomically
- [ ] A function adds an Authored Question (Category, Probe, Guide, accepted date) for ticket 03 to call
- [ ] The Question Library lists Authored Questions under their Category with an "AUTHORED" label; they are searchable, and the manager can delete one there
- [ ] Build from Catalog and Pick from Catalog offer Authored Questions alongside shipped ones, and a Kit stores its own copy (deleting an Authored Question never changes a Kit)
- [ ] A missing, empty or corrupt file is ignored with a log warning, and v1 starts normally; an Authored Question whose Category isn't in the Catalog is skipped with a warning
- [ ] `data/categories.json` is never modified
- [ ] `test/smoke.ps1` gains checks for add, delete, merge, missing file, corrupt file and an unchanged Catalog, and still passes in full
