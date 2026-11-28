# 02: Generate Suggestions into the Review list

**What to build:** The question generator, end to end. The manager picks a Catalog Category, optionally a Requisition for context, and a count from 1 to 10, then asks for Questions. The AI returns Suggestions, each a Probe and a Guide in the Catalog's style. They are saved to the Review list and shown in the UI. Nothing is added to the Catalog or to any Kit.

This feature sends no Candidate data, so Redaction does not apply (ADR 0001).

The provider defaults to the Anthropic API on first run, and the manager can enter and save its key. The other framework providers stay selectable. The framework's AI call returns free text, so v2 asks for JSON and validates what comes back.

**Blocked by:** 01

**Status:** ready-for-agent

- [x] The manager can choose a Catalog Category, an optional Requisition and a count from 1 to 10, then start generation
- [x] The prompt includes the Category's name, its description and its existing Catalog Questions as style examples, plus the Requisition's title when one is chosen
- [x] Guides follow the Catalog pattern of evidence-seeking questions ("Did the candidate…? Was there…?")
- [x] Each returned item must have a non-empty Probe and Guide; valid items are saved as pending Suggestions tagged with their Category
- [x] Malformed output triggers exactly one automatic retry; if the retry also fails, the manager sees a plain-English error and no partial Suggestions are saved
- [x] A generation (retry included) is stopped after one fixed 120-second deadline on every provider, and the manager sees a timeout error
- [x] The manager can cancel a generation in progress
- [x] The Anthropic API is the first-run provider, and its key can be entered and saved through the framework's encrypted secret store
- [x] The Review list shows pending Suggestions with their Category, Probe and Guide, and they survive a restart
- [x] Pester tests against the framework's fake provider cover a good reply, a malformed reply fixed on retry, a malformed reply after retry, and a timeout
- [x] v1's files remain byte-for-byte unchanged (the ticket 01 guard still passes)
