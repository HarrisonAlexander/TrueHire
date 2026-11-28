# 05: v1 shows Authored Questions in its Catalog

**What to build:** In the v1 WPF app, Authored Questions appear wherever the Catalog does: in the Question Library and in Build from Catalog, under their Category and labeled as the manager's own. The manager adds one to a Kit exactly like a shipped Question, and the Kit gets its own copy of the text. v1 only reads the Authored Questions file and never writes it (ADR 0002). Authored Questions stay out of v1's export bundle in v2.0.

**Blocked by:** 03

**Status:** ready-for-agent

- [ ] The Question Library lists Authored Questions under their Category with a visible "authored" label, and they are searchable
- [ ] Build from Catalog lets the manager tick Authored Questions alongside shipped ones, and the Kit stores its own copy
- [ ] The shipped Catalog is never modified
- [ ] A missing, empty or corrupt Authored Questions file is ignored with a log warning; v1 starts and works normally
- [ ] An Authored Question whose Category isn't in the Catalog is skipped with a log warning
- [ ] v1 never writes the Authored Questions file
- [ ] The smoke test gains checks for: the merge with a sample file, a missing file, a corrupt file, and an unchanged shipped Catalog
- [ ] The existing smoke test still passes in full
