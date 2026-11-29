# 05: Release check

**What to build:** Confirm the feature is done and documented.

**Blocked by:** 01, 02, 03, 04

**Status:** ready-for-agent

- [ ] One live run against the real Anthropic API from inside the WPF app: generate from a Kit's Category, edit one Suggestion, accept it, reject another, add the accepted one to the Kit, and see it in the Question Library; the outcome is recorded in this ticket's Comments
- [ ] Screenshots of the Kit editor, review dialog and Settings confirm the existing look is unchanged apart from the new controls
- [ ] A case-insensitive search of the branch, including file names, finds no trace of the pre-rebrand product name (the maintainer runs it; the name must not be written into the repo)
- [ ] `CLAUDE.md` documents the AI layer (Engines, the background runspace pattern, key storage, ADRs 0001 and 0002) and a "Recent changes" entry; the README mentions AI question generation
- [ ] All tests pass; the exe and MSI still build
