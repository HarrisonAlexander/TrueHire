# 06: The v2.0 release check

**What to build:** Confirm v2.0 is done and documented. Run the whole flow once against the real Anthropic API: generate, review, accept, then see the result in v1 and add it to a Kit. Check that the old product name is nowhere on the branch, and bring the developer docs up to date.

**Blocked by:** 03, 04, 05

**Status:** ready-for-agent

- [ ] One manual run against the real Anthropic API: generate Suggestions for a Category, edit one, accept it, reject another, and see the accepted one in v1's Build from Catalog and add it to a Kit; the outcome is recorded in this ticket's Comments
- [ ] A case-insensitive search of the branch, including file names, finds no trace of the pre-rebrand product name (the maintainer has it; it must not be written into the repo, even as a search term)
- [x] The developer docs gain the v2 rules: one writer per file, AI never judges Candidates (linking ADRs 0001 and 0002), where v2 and its data live, and how to run v2's tests
- [x] The README mentions v2 as an optional AI companion without changing v1's quick start
- [x] The v2 Pester suite and v1's smoke test both pass
- [x] The glossary, ADRs and agent docs are committed
