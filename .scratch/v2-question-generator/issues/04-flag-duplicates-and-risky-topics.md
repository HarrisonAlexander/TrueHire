# 04: Flag near-duplicates and risky topics

**What to build:** Each Suggestion in the Review list carries visible flags so the manager can judge it before accepting. A Suggestion is flagged as a near-duplicate when its Probe closely matches an existing Catalog Question or Authored Question. It is flagged as a risky topic when its Probe touches age, family, health, religion or nationality, or other protected characteristics. Flags warn and never block: the manager can still accept a flagged Suggestion.

**Blocked by:** 02

**Status:** ready-for-agent

- [x] Flags are computed when Suggestions are created and shown in the Review list with a short reason, such as the matching Question or the topic hit
- [x] Near-duplicate checks compare against both the Catalog and the Authored Questions
- [x] Risky-topic checks cover at least age, family or marital status, pregnancy, health or disability, religion, nationality or national origin, and race
- [x] A flagged Suggestion can still be edited, accepted or rejected (flags never block and are saved and shown; verified over HTTP in tests\Flags.Tests.ps1 after merging ticket 03)
- [x] Both checks are deterministic and run locally; they make no extra AI call
- [x] Pester tests cover an exact duplicate, a reworded near-duplicate, a clearly distinct Question, each risky topic, and a clean Question with no flags
