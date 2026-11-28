# The Authored Questions file (format version 1)

Authored Questions are the Questions the manager accepted from the Review list (see `GLOSSARY.md`). v2 writes them;
v1 reads them and offers them alongside the Catalog (ticket 05). One writer per file (ADR 0002): **only v2 writes
this file**. v1 must never write it, and needs nothing else from v2 to read it.

## Where it lives

`<TrueHire data folder>\authored-questions.json`, next to v1's `jobs.json`, `kits.json` and `candidates.json`. The
data folder is v1's: `%APPDATA%\TrueHire` by default (v2's `truehire.data_folder` setting points elsewhere). The file
does not exist until the first Question is accepted.

## Shape

UTF-8 JSON, no BOM. v2 replaces the whole file atomically (temp file + `File.Replace`), so a reader never sees half a
write; read it with `FileShare.ReadWrite` so a read never blocks v2.

```json
{
  "format": "truehire.authored-questions",
  "version": 1,
  "questions": [
    {
      "id": "aq-1a2b3c4d",
      "category_id": "Problem_Solving",
      "category_name": "Problem Solving",
      "probe": "Tell me about a time a fix you made did not hold. What did you do next?",
      "guide": "Did the candidate take ownership and dig for the real cause? Was there blame or a quick patch?",
      "accepted_at": "2026-11-28T14:05:00.0000000Z",
      "suggestion": { "id": "sg-1a2b3c4d", "requisition_title": "Senior Data Analyst", "engine": "anthropic", "...": "..." }
    }
  ]
}
```

| Field | Type | Meaning |
|---|---|---|
| `format` | string | Always `truehire.authored-questions`. Reject the file if it differs. |
| `version` | integer | `1`. A reader that sees a higher version should ignore the file (with a log warning), not guess. |
| `questions` | array | Oldest accepted first. May be empty. |
| `questions[].id` | string | `aq-` + 8 lowercase hex. Unique and stable for the life of the Question. |
| `questions[].category_id` | string | A Catalog Category id (`data\categories.json` -> `categories[].id`). It can name a Category the current Catalog no longer has: skip that Question. |
| `questions[].category_name` | string | The Category's display name when accepted. For display only; group by `category_id`. |
| `questions[].probe` | string | Non-empty, trimmed. The words the interviewer says. |
| `questions[].guide` | string | Non-empty, trimmed. The interviewer-only note on strong and weak evidence. |
| `questions[].accepted_at` | string | ISO 8601 UTC time of acceptance. |
| `questions[].suggestion` | object | The Suggestion as accepted (all its fields, including ones added later such as flags). A record for v2 only: **v1 must not rely on it**, and its shape can change without a version bump. |

Readers should ignore any other field. Fields above are only ever added within version 1, never renamed or removed;
a breaking change gets `version: 2`.

## Lifecycle

- **Accept** (`POST /api/review/<sg-id>/accept`) appends a Question and removes the Suggestion from the Review list.
  The Question's id is derived from the Suggestion's (`sg-1a2b3c4d` -> `aq-1a2b3c4d`), so the move can't duplicate it.
- **Delete** (`POST /api/authored/<aq-id>/delete`) removes it. A Kit that already uses the Question keeps its own copy
  of the text, so deleting never changes a Kit.
- **Edit** of an Authored Question is not supported: delete it and accept a new Suggestion.
