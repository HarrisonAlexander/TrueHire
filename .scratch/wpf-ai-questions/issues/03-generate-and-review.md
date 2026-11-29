# 03: Generate with AI and the review dialog

**What to build:** The question generator end to end, in the app's existing look. "Generate with AI" appears on each Category in the Kit editor and in the Question Library. The manager picks the Category, which is preset when launched from a Kit, and a count from 1 to 10. The Requisition's title is used for context when launched from a Kit. The configured Engine (ticket 01) returns Suggestions, each a Probe and Guide in the Catalog's style. A review dialog lets the manager edit, accept or reject each one. Accepted Suggestions become Authored Questions (ticket 02). When launched from a Kit, the dialog can also add the accepted ones to that Kit.

Port the prompt, JSON validation and retry from `v2/app/core/Generator.ps1` in the prior-art folder (see the spec). No Candidate data is sent (ADR 0001).

**Blocked by:** 01, 02

**Status:** ready-for-agent

- [ ] The prompt includes the Category's name, its description and its existing Catalog Questions as style examples, plus the Requisition title when there is one; Guides follow the Catalog's evidence-seeking pattern ("Did the candidate…? Was there…?")
- [ ] Each Suggestion must have a non-empty Probe and Guide; malformed output triggers exactly one automatic retry, and if that also fails the manager sees a plain-English error
- [ ] A progress state with Cancel is shown while generating; the window stays responsive; the whole generation, retry included, stops at 120 s with a timeout message
- [ ] With no Engine configured, the button explains how to set one up in Settings instead of failing
- [ ] In the review dialog the manager can edit a Suggestion's Probe and Guide, accept it (it becomes an Authored Question) or reject it (it is discarded)
- [ ] From a Kit, accepted Suggestions can be added to that Kit's Category as copies; from the Question Library they are only saved as Authored Questions
- [ ] Headless tests with a fake Engine cover a good reply, a malformed reply fixed on retry, a malformed reply after the retry, a timeout, accepting and rejecting
- [ ] `test/smoke.ps1` still passes
