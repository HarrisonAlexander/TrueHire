# Spec: AI question generation inside the WPF app

## Goal

The hiring manager can use AI to draft behavioral interview Questions without leaving TrueHire and without the app changing its look. Generated Questions are Suggestions. The manager reviews each one, and accepted ones become Authored Questions that can be reused in any Kit.

## Decisions (from the maintainer, 2026-11-28)

- **Keep the exact v1 look.** Stay in the WPF app, use the existing theme (`lib/Theme.ps1`), and add no new visual style. The web companion app was rejected (see `docs/adr/0002-ai-lives-in-the-wpf-app.md`).
- **Where it lives:**
  - A "Generate with AI" action in the Kit editor, per Category, and in the Question Library.
  - Both open a review dialog where the manager edits, accepts or rejects each Suggestion.
  - Accepted Suggestions become Authored Questions: they are listed in the Question Library and Build from Catalog with an "AUTHORED" label and can be reused in any Kit.
  - When launched from a Kit, the dialog can also add the accepted ones to that Kit, as a copy.
- **Engines, chosen in Settings:** the Claude Code CLI, the Codex CLI, an Anthropic API key, an OpenAI API key and an OpenRouter API key.
  - The CLIs are the locally installed, signed-in commands.
  - Keys are DPAPI-encrypted per Windows user.
- **ADR 0001 holds.** The AI never judges Candidates, generation sends no Candidate data, and every AI output goes through review.

## Prior art to reuse (code, not UI)

Copies of the rejected companion app's files are in the prior-art folder outside the repo: `C:\Users\H\AppData\Local\Temp\claude\M--VAULT-X-H-portfolio-starMatch\66741ab0-f034-4ee0-9858-6fcdce98905b\scratchpad\prior-art`. Paths below are relative to it.

- `v2/app/core/Ai.ps1`: PowerShell 5.1 code for all five engines. It finds the CLIs, calls each one, parses streamed output, handles cancel and reports tokens.
- `v2/app/core/Generator.ps1`: the prompt built from the Category, its description, its Catalog Questions as style examples and an optional Requisition title. It asks for JSON, validates it, retries once and uses a 120 s deadline.
- `v2/app/core/Flags.ps1`: the near-duplicate and risky-topic checks, with word-boundary topic lists.
- `v1/lib/Data.ps1`, `v1/views/QuestionLibrary.ps1`, `v1/views/InterviewKits.ps1` and `v1-authored-questions.diff` (that diff against `main`): v1 reading and merging Authored Questions into the Catalog screens with an AUTHORED label. These are reusable almost as-is.
- `v2/docs/authored-questions.md`: the Authored Questions file format. v1 now owns and writes this file.
- The tests under `v2/tests/` show the cases worth covering: the fake engines, a malformed reply, the retry, the timeout and cancel.

## Out of scope

AI for Candidates, Evaluations or Justifications; AI-set Weights; chat; a web UI; exporting Authored Questions in the `.truehire.zip` bundle.

## Tickets

See `issues/`. The dependency graph is: 01 and 02 are independent; 03 needs both; 04 needs 03; 05 needs everything.
