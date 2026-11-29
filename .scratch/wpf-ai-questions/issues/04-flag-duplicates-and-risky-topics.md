# 04: Flag near-duplicates and risky topics

**What to build:** Each Suggestion in the review dialog shows warning flags so the manager can judge it before accepting. It is flagged as a near-duplicate when its Probe closely matches a Catalog Question or Authored Question. It is flagged as a risky topic when its Probe touches a protected characteristic. Flags warn and never block. Port `v2/app/core/Flags.ps1` in the prior-art folder (see the spec), which has word-boundary topic lists and tests for false positives.

**Blocked by:** 03

**Status:** ready-for-agent

- [ ] Flags are computed when Suggestions arrive and shown in the review dialog with a short reason, such as the matching Question or the topic hit, styled with the existing theme
- [ ] The near-duplicate check compares against both the Catalog and the Authored Questions
- [ ] The risky-topic check covers at least age, family or marital status, pregnancy, health or disability, religion, nationality or national origin, and race, without flagging ordinary phrases ("the health of the codebase", "a race against the deadline", "older systems")
- [ ] A flagged Suggestion can still be edited, accepted or rejected
- [ ] Both checks are deterministic and run locally, with no extra AI call
- [ ] Tests cover an exact duplicate, a reworded near-duplicate, a distinct Question, each risky topic, the false-positive phrases, and a clean Question
