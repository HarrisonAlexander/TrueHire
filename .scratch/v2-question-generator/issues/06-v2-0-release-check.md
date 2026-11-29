# 06: The v2.0 release check

**What to build:** Confirm v2.0 is done and documented. Run the whole flow once against the real Anthropic API: generate, review, accept, then see the result in v1 and add it to a Kit. Check that the old product name is nowhere on the branch, and bring the developer docs up to date.

**Blocked by:** 03, 04, 05

**Status:** resolved

- [x] One manual run against the real Anthropic API: generate Suggestions for a Category, edit one, accept it, reject another, and see the accepted one in v1's Build from Catalog and add it to a Kit; the outcome is recorded in this ticket's Comments
- [x] A case-insensitive search of the branch, including file names, finds no trace of the pre-rebrand product name (the maintainer has it; it must not be written into the repo, even as a search term)
- [x] The developer docs gain the v2 rules: one writer per file, AI never judges Candidates (linking ADRs 0001 and 0002), where v2 and its data live, and how to run v2's tests
- [x] The README mentions v2 as an optional AI companion without changing v1's quick start
- [x] The v2 Pester suite and v1's smoke test both pass
- [x] The glossary, ADRs and agent docs are committed

## Comments

### 2026-11-28: live run against the Anthropic API (passed)

Run on `v2-webapp-ai` at `891a577` against temporary copies of the sample v1 data (`v2/tests/fixtures/v1-data`), never the real data folder. The key came from the maintainer's Bitwarden vault, with their approval, and was stored only in a throwaway v2 secret store.

- **Generate:** Problem Solving, Requisition "Senior Data Analyst", 3 Questions, engine `anthropic` (model `claude-sonnet-5-5`). The run took 4.6 s with no retry and returned 3 valid Suggestions, each a Probe plus an evidence-seeking Guide ("Did the candidate…? Was there…?"). None was flagged.
- **Review:** I edited the first Suggestion's Probe (200) and accepted it as `aq-4d275cb1` with the edit kept (200). I rejected the second (200). One Suggestion was left in the Review list.
- **v1 files:** `jobs.json`, `kits.json` and `candidates.json` were byte-for-byte unchanged after v2 ran.
- **v1:** loaded under Windows PowerShell 5.1 with `TRUEHIRE_DATA_ROOT` set to the same temp folder. Re-reading Authored Questions the way Build from Catalog does when it opens put `aq-4d275cb1` under Problem Solving. `Apply-KitBuilderSelection` added it to "Senior Data Analyst kit", reporting "Added 1 questions", and `kits.json` now holds its own copy (`source='authored'`, `authoredId='aq-4d275cb1'`).
- `authored-questions.json` and the shipped `data/categories.json` were unchanged by v1.
- **Caveat:** the v1 step ran headless, calling the same functions the Build from Catalog dialog calls. Nobody clicked through the WPF window.

What's left is the old-name search. Only the maintainer can run it, because the name must not be written into the repo.

### 2026-11-28: old-name search

The maintainer ran the case-insensitive search of the branch, including file names, and found no trace of the pre-rebrand product name. Ticket closed.
