# AI never judges candidates

The AI in TrueHire helps design interviews and write things up. It never rates, scores, ranks, compares or recommends Candidates. Three things drove this: NYC Local Law 144 (bias audits for automated employment decision tools), the EU AI Act's high-risk classification of hiring tools, and the product rule that the hiring manager decides. Every AI output is a Suggestion the manager accepts or rejects through the Review list.

## Consequences

- **No chat about Candidates.** Any answer to "who's strongest?" is a ranking, and a refusal is itself a judgment. This was considered and rejected on purpose, so don't add it back.
- **No AI Weights.** Job description to Kit suggests Categories and Questions. Weights default to 1 and only the manager sets them, because Weights change Rank.
- **Justification text needs a decision first.** The AI can write a Justification only after the manager has chosen Select or Non-Select. It summarizes the manager's own Evidence notes and never proposes the Recommendation value.
- **Redaction is on by default.** Any feature that sends Candidate text to a model redacts it first. That means the Candidate's full, first and last names, the interviewer's name, and any terms the manager adds. The manager sees the exact payload before anything is sent. This applies to every provider, including the CLI ones, because none of them runs locally.
- The Score and Rank stay purely arithmetic over the manager's own Anchors and Weights.
