# The Authored Questions file (format version 1)

Authored Questions are the Questions the manager accepted from AI Suggestions (see `GLOSSARY.md`). TrueHire offers
them alongside the Catalog in the Question Library, Build from Catalog and Pick from Catalog, labeled **AUTHORED**.
TrueHire is the only program that writes this file (ADR 0002).

## Where it lives

`<TrueHire data folder>\authored-questions.json`, next to `jobs.json`, `kits.json` and `candidates.json`. The data
folder is `%APPDATA%\TrueHire` by default, `<exe folder>\userdata` for the portable exe, or `TRUEHIRE_DATA_ROOT` when
set. The file does not exist until the first Question is accepted.

## Shape

UTF-8 JSON, no BOM.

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
| `format` | string | Always `truehire.authored-questions`. A file with any other value is ignored. |
| `version` | integer | `1`. A file with a higher version is ignored (with a log warning), not guessed at. |
| `questions` | array | Oldest accepted first. May be empty. |
| `questions[].id` | string | `aq-` + 8 lowercase hex. Unique and stable for the life of the Question. |
| `questions[].category_id` | string | A Catalog Category id (`data\categories.json` -> `categories[].id`). If the Catalog no longer has that Category, the Question is skipped with a log warning. |
| `questions[].category_name` | string | The Category's display name when accepted. For display only; group by `category_id`. |
| `questions[].probe` | string | Non-empty, trimmed. The words the interviewer says. |
| `questions[].guide` | string | Non-empty, trimmed. The interviewer-only note on strong and weak evidence. |
| `questions[].accepted_at` | string | ISO 8601 UTC time of acceptance. |
| `questions[].suggestion` | object | Optional. The Suggestion as accepted (all its fields, including ones added later such as flags). A record only: nothing reads it back, and its shape can change without a version bump. |

Readers ignore any other field. Fields above are only ever added within version 1, never renamed or removed; a
breaking change gets `version: 2`.

## Code

The file itself is handled in `lib\Data.ps1`:

- `Read-AuthoredQuestions` reads the file. A missing file is the normal state until the first Question is accepted:
  it yields no Questions and one INFO line in the log. An empty, corrupt, wrong-format or newer-version file yields
  no Questions and a WARN line; the app always starts. A Question missing a required field is skipped.
- `Add-AuthoredQuestion` and `Remove-AuthoredQuestion` change `$Data.AuthoredQuestions` and save.
- `Save-AuthoredQuestions` replaces the whole file atomically (temp file, then `File.Replace`), so a crash never
  leaves half a file. If the existing file can't be read as this format, it is first copied to
  `authored-questions.json.corrupt-<timestamp>`, so nothing is silently lost. On failure it logs and throws; the
  calling view tells the manager.
- `Get-CatalogWithAuthored` merges the Questions into an in-memory copy of the Catalog for the Catalog screens.
  `data\categories.json` and `$Data.Catalog` are never modified, and the `.truehire.zip` export does not include
  Authored Questions.

Copying a Question into a Kit lives with the Kit editor in `views\InterviewKits.ps1`: `New-AuthoredKitQuestion`
builds the kit-question and `Add-AuthoredQuestionToKit` appends it to the right Kit Category. The Question Library
(`views\QuestionLibrary.ps1`) and the AI review dialog (`views\GenerateQuestions.ps1`) call the functions above.

## Lifecycle

- **Accept** (the AI review dialog) calls `Add-AuthoredQuestion`. If the Suggestion has an id `sg-1a2b3c4d`, the
  Question's id is `aq-1a2b3c4d`, so accepting the same Suggestion twice can't duplicate it.
- **Add to a Kit** (Build from Catalog, Pick from Catalog, or `Add-AuthoredQuestionToKit`) stores a copy of the
  text in the Kit as a kit-question with `source = "authored"` and `authoredId` set to the Question's id, for
  provenance only.
- **Delete** (the X on the Question's card in the Question Library) calls `Remove-AuthoredQuestion`. A Kit that
  already uses the Question keeps its own copy, so deleting never changes a Kit.
- **Edit** of an Authored Question is not supported: delete it and accept a new Suggestion.
