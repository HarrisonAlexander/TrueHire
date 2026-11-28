# CLAUDE.md — TrueHire developer guide

Working notes for anyone (human or AI) modifying this codebase. The user-facing
overview lives in [README.md](README.md); this file is the architecture,
invariants, and the hard-won PowerShell + WPF gotchas with reproductions.

## Run & test

```powershell
# Run from source
powershell -ExecutionPolicy Bypass -File .\TrueHire.ps1
#   or double-click TrueHire.exe / Run-TrueHire.cmd

# Headless gate — parses every view/dialog XAML, renders into a host Grid,
# runs Compute-Metrics on seed data, exercises export/import round-trip.
powershell -NoProfile -ExecutionPolicy Bypass -File .\test\smoke.ps1
```

Run `smoke.ps1` after any view or library change. There is no build step for the
scripts and no unit-test framework.

## Architecture

Four layers, dot-sourced into one PowerShell script scope. No MVVM, no data
binding, no charting library — charts are `ArcSegment` + `PathGeometry`.

```
TrueHire.ps1        entry: loads WPF, dot-sources lib + views, registers
                     exception handlers, hydrates data, Show-TrueHireShell
lib/Logging.ps1      daily log + DispatcherUnhandledException capture
lib/Theme.ps1        shared XAML ResourceDictionary; ConvertTo-Window
lib/Data.ps1         JSON I/O, model factories, migration, aggregation, lookups
lib/Helpers.ps1      WPF builders (pills, avatars, charts), Get-CandidateScore,
                     Compute-Metrics
lib/HtmlOutput.ps1   printable HTML (handout, rating sheets)
lib/ReportExcel.ps1  optional ImportExcel-backed Analytics export
lib/Export.ps1       .truehire.zip export/import bundle
views/Shell.ps1      main window + Show-View tab router (clears ContentHost,
                     calls the matching Show-*View)
views/*.ps1          one $Script:XxxXaml here-string + one Show-XxxView per tab
```

Views rebuild from scratch on every tab switch — cheap, and avoids stale-state
bugs. Each tab switch routes through `Show-View 'TabXxx'`.

## Data model invariants

### Single-evaluation model
Despite the name, `candidate.raterEntries` holds **one** evaluation (the hiring
manager's). It stays an array for storage/back-compat but the UI never surfaces
more than the primary entry. `Get-OrCreatePrimaryRaterEntry` collapses any stray
extras to the first; `Get-PrimaryRaterEntry` returns it or `$null`.

### Anchor scale is V4 0..5 (5 = strongest) — the array index IS the stored value
The catalog `data/categories.json → anchors[]` array is ordered so its **0-based
index equals the stored anchor value**: element 0 = "Insufficient evidence",
element 5 = "Very strong evidence IS present". Every renderer (rating buttons,
printable-sheet columns, legends) uses the index `$i` directly (0..5), never `$i+1`.

| Stored `anchor` | Meaning | Score |
|---|---|---|
| -1 | not yet rated (no button selected) | excluded |
| 0 | insufficient evidence for or against skill | excluded |
| 1 | very strong evidence NOT present | 20 |
| 2 | strong evidence NOT present | 40 |
| 3 | some evidence IS present | 60 |
| 4 | strong evidence IS present | 80 |
| 5 | very strong evidence IS present | 100 |

`Get-CandidateScore` (lib/Helpers.ps1): for each **Submitted** `(rater × category)`
pair with `anchor` in 1..5, `score += anchor * 20`; mean; round. `0` (insufficient)
and `-1` (unrated) are excluded as missing data. Returns `$null` when there are no
Submitted ratings.

> **History — the V4 flip.** The scale was inverted from the old 1-based form
> (1 = strongest → 100, 6 = insufficient, 0 = unrated) to this 0..5 form
> (5 = strongest, 0 = insufficient, **-1 = unrated**). The unrated sentinel had to
> move from 0 to -1 because 0 now means "insufficient evidence" (a selectable
> button). Existing on-disk data is migrated exactly once by `_RemapAnchorToV4` /
> `_MigrateCandidate`, guarded by a per-candidate `anchorScheme = 'v4'` marker that
> `New-Candidate` stamps at creation. The remap (`old 1..5 → 6-old`, `6 → 0`,
> `0 → -1`) is **score-preserving**. Consumers that must stay consistent on the
> 0..5 scale: `_BuildRatingRow` (storage + buttons), the rater-list "avg anchor"
> display (now *higher* = stronger evidence), `Get-CandidateAggregatedRatings`,
> `HtmlOutput`'s rating table, and `ReportExcel`'s `_AvgAnchorAcrossCandidate`.
>
> An even earlier version scored 0-based (`(5 - anchor) * 20`, excluding `> 4`),
> which silently dropped the worst real rating as "insufficient" — do not
> reintroduce that.

### Category weights (per-kit)
Each kit category carries a relative `weight` (number, default `1`). The
candidate match score is a **weighted mean** of per-category scores:
`Get-CandidateScore` resolves the candidate's kit via `jobReqId → Get-KitForJob`
(passed in as the second arg, `-Data`) and computes `Σ(weight × catScore) /
Σ(weight)` over the **rated** categories only — a missing/insufficient category
drops out and its weight leaves the denominator (renormalization). A category
absent from the kit, or lacking a `weight`, defaults to `1`, so nothing is ever
silently dropped. If every rated category is weighted `0`, it falls back to an
equal-weighted mean (no divide-by-zero).

`weight` is backfilled to `1` by `_MigrateKit` (score-preserving — with every
weight equal the weighted mean equals the old flat mean under the
single-evaluation model). Weights are authored in the kit editor's "Category
weights" panel (`_BuildCategoryWeightsPanel` in views/InterviewKits.ps1). When
`Get-CandidateScore` is called **without** `-Data`, every weight is `1` (equal
weighting) — so the score is unchanged until a non-uniform weight is set.

### Legacy ratings mirror & delete persistence
`candidate.ratings` (a `{ catId: { anchor, note } }` map) is a **derived mirror**
of the Submitted anchors, kept only so the printable consolidated rating sheet can
draw its checkmark column. Two rules keep deletes from "coming back":

1. **`Sync-CandidateLegacyRatings` rebuilds the map from scratch** (resets to
   empty, then repopulates from `Get-CandidateAggregatedRatings`). It must not
   *merge* — a merge leaves stale categories behind after the evaluation is
   deleted.
2. **`_MigrateCandidate` only promotes genuinely-legacy candidates** — those that
   have no `raterEntries` property at all. A current-shape candidate whose
   evaluation was deleted has an empty `raterEntries` array (property present), so
   it is left alone, and any stale `ratings` map is cleared (self-heal).

> Reverting either rule reintroduces the bug where a deleted evaluation is rebuilt
> from the stale `ratings` map on the next load.

### Per-candidate score scope
The derived score appears **only** on the Candidates list (ring/bar + default
sort) and the Excel export. It was removed from the Dashboard and Analytics
(no "Overall Match" KPI, no avg-by-kit chart, no distribution histogram).
`Compute-Metrics` still returns `OverallMatchPct`/`RankedCandidates` because the
Excel report and `smoke.ps1` consume them — leave them in place.

## v2 (AI companion)

`v2\` is a separate, optional app that holds only the AI screens (generate
Suggestions, review them, accept them as Authored Questions). v1 stays the full
product. v2 is a Windows PowerShell 5.1 local server with an HTML UI in a WebView2
window; it has its own developer notes in `v2\CLAUDE.md` and
`v2\docs\architecture.md`. Terms (Suggestion, Review list, Authored Question) are
defined in `GLOSSARY.md`.

### Rules

- **AI never judges Candidates** ([ADR 0001](docs/adr/0001-ai-never-judges-candidates.md)).
  No ranking, scoring, comparing or recommending people. Every AI output is a
  Suggestion that a person accepts, edits or rejects in the Review list.
- **v2 is a companion, not a port** ([ADR 0002](docs/adr/0002-v2-is-an-ai-companion-not-a-port.md)).
  Don't move v1 features into v2.
- **One writer per file** (ADR 0002). v1 loads its files at startup and saves them
  whole, so a second writer's changes would be lost. Each file has exactly one
  writer:

| File | Lives in | Written by | Read by |
|---|---|---|---|
| `jobs.json`, `kits.json`, `candidates.json` | TrueHire data folder | v1 only | v1, v2 |
| `review-list.json` (pending Suggestions) | TrueHire data folder | v2 only | v2 |
| `authored-questions.json` (accepted Questions) | TrueHire data folder | v2 only | v1, v2 |
| v2 settings, DPAPI secrets, log, instance lock | `v2\data\` | v2 only | v2 |

The TrueHire data folder is v1's (`%APPDATA%\TrueHire` by default; see README
"Where your data lives"). v2 finds it through its *Data folder* setting; empty
means `%APPDATA%\TrueHire`. v2 does not detect portable or exe data folders.
Every v2 write goes through `Write-ThFileAtomic`, which refuses v1's three file
names. Don't bypass it, and never add a v1 write to a v2-owned file.

### How v1 merges Authored Questions

`Load-TrueHireData` reads `authored-questions.json` with `Read-AuthoredQuestions`
(lib/Data.ps1) into `$data.AuthoredQuestions`. It is read-only: a missing,
unreadable, wrong-format or newer-version file is logged (a missing one once per
session) and ignored, and a Question missing a required field is skipped.
`Get-CatalogWithAuthored` returns a **new** catalog object
(`Merge-AuthoredQuestions`) with each Authored Question appended to its Category,
marked `authored = $true` with `authoredId`. A Question whose `category_id` isn't
in the Catalog is skipped. The shipped `data/categories.json` is never changed.
The Question Library and Build from Catalog / Pick from Catalog use the merged
catalog, and each calls `Update-AuthoredQuestions` when it opens to re-read the
file, so Questions accepted in v2 while v1 runs appear without a restart. The
"authored" colour, label and tooltip come from `Get-AuthoredStyle` /
`New-AuthoredBrush` (lib/Helpers.ps1). A Kit that adds an Authored Question keeps its own
copy of the text, so deleting it in v2 never changes a Kit. The file format is in
`v2\docs\authored-questions.md`.

### Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\v2\tests\Run-Tests.ps1
```

Needs Pester 5. Passes under Windows PowerShell 5.1 and PowerShell 7. The suite
starts the real v2 server hidden against temp folders (v2 data, `%APPDATA%`, and a
TrueHire data folder seeded from `v2\tests\fixtures\v1-data`) and drives it over
HTTP. No window opens and no real AI call is made. Run it after any v2 change, and
run `test\smoke.ps1` too after touching the Authored Questions code in lib/Data.ps1.

## PowerShell + WPF gotchas (with reproductions)

These patterns look reasonable but bite under PowerShell 5.1 + WPF.

1. **No `Set-StrictMode -Version Latest`.** `ConvertFrom-Json` objects rely on
   absent properties reading as `$null` rather than throwing. Use `_HasProp` /
   `_SetProp` to probe/extend shapes.

2. **No `.GetNewClosure()` on WPF handlers that write `$Script:` state or call
   script-scope functions.** The closure captures a *copy* of script scope, so
   `$Script:CurrentKitId = ...` writes into the closure and is lost; and helper
   names like `Show-View` / `Save-Kits` can resolve to `$null` at fire time
   ("term not recognized" / "expression after '&' is not valid" on paste).
   *Fix:* `param($sender, $eventArgs)` (restores dynamic scope) and stash
   per-item context on the control's `.Tag`, read back as `$sender.Tag`.
   *Repro:* with `.GetNewClosure()`, clicking a non-default kit rail row silently
   no-ops; pasting into the probe editor throws a dispatcher error.

3. **Modal dialogs are the exception.** Inside a `ShowDialog()` modal, the
   building function's scope is still live on the stack, so plain (non-closure)
   handlers *can* reference its locals (e.g. `$rowState`, `$recompute` in
   `Show-KitBuilder`). Per-row identity still goes on `.Tag` to avoid loop-var
   capture.

4. **Cross-file `$Script:` state does not share**, even with dot-sourcing — each
   file has its own script scope. Cross-file communication goes through exposed
   helpers (`Set-CurrentKitForJob`, `Set-CandidateJobFilter`), not shared
   variables.

5. **Variables are case-insensitive.** `$Cat` and `$cat` are the same variable —
   a local TextBlock named `$cat` will clobber a parameter `$Cat`. Don't shadow
   parameters with short-form locals.

6. **`DatePicker.SelectedDate` is `Nullable<DateTime>`.** Only assign it when you
   have a parseable value; assigning `$null` can silently abort the save handler,
   so a stage change never reaches `Save-Candidates`. See `Show-CandidateDetail`.

7. **`Measure-Object -Property` fails on Hashtable collections**, and a candidate
   may lack `raterEntries` on older shapes. Use `foreach` + a counter.

## Build & packaging

- `build/Build-Exe.ps1` produces `dist/TrueHire.exe`: a tiny .NET WinExe
  (compiled with the framework `csc.exe` from `build/Launcher.cs`) that embeds a
  zip of the runtime tree, extracts it to `%LOCALAPPDATA%\TrueHire\<hash>\`, and
  launches `powershell.exe` against it with `TRUEHIRE_DATA_ROOT=<exeDir>\userdata`.
- `build/Build-Msi.ps1` produces `dist/TrueHire-<version>.msi` (WiX v5,
  `build/TrueHire.wxs`, `Scope="perUserOrMachine"` with the WixUI_Advanced
  scope dialog). It installs the plain script tree plus a non-extracting
  launcher (`build/AppLauncher.cs`) and an `installed.flag` marker. The marker
  makes `TrueHire.ps1` set `$Script:StateDir` to `%APPDATA%\TrueHire` so
  `logs\` and `outputs\` never write into a read-only Program Files folder.
  Keep the `UpgradeCode` fixed; bump `-Version` for each release.
- Rebuild after any source change you want reflected in the `.exe`. `dist/` is
  gitignored; publish the exe as a GitHub Release asset.
- `logs/`, `outputs/`, `userdata/` and `portable.flag` are runtime state and are
  gitignored.

## Diagnostic logging

`_LogRaterSnapshot` (views/Candidates.ps1) writes every candidate's
`raterEntries` count to `logs\truehire-<date>.log` around each evaluation
**submit** and **delete**, tagged `RaterDelete`. It exists to catch any
cross-candidate effect on the rating workflow; it is low-noise (INFO, fires only
on submit/delete) and safe to remove once the workflow is trusted.

## Recent changes

- **v2 AI companion:** added `v2\`, an optional app that generates Suggestions
  for a Category, lists them in a Review list for accept/edit/reject, and writes
  accepted ones to `authored-questions.json`. v1 reads that file and shows the
  Questions in the Question Library and Build from Catalog. See the v2 section
  above for the one-writer rule and ADRs 0001 and 0002.
- **Authored Questions (read-only):** v1 reads v2's
  `<data folder>\authored-questions.json` (`Read-AuthoredQuestions` in
  lib/Data.ps1, loaded into `$Data.AuthoredQuestions`) and never writes it
  (ADR 0002). `Get-CatalogWithAuthored` returns a merged *copy* of the Catalog
  for the Question Library and Build/Pick from Catalog; `$Data.Catalog` stays
  the shipped Catalog, so exports and `data/categories.json` are untouched.
  A bad file or an unknown `category_id` is skipped with a WARN log line. A kit
  question added from one is stored as `source='authored'` + `authoredId`, with
  its own copy of the text and no `catalogIndex`.

- **Category weights:** kit categories now carry a relative `weight` (default 1).
  `Get-CandidateScore` takes an optional `-Data` and computes a weighted mean of
  per-category scores, renormalized across rated categories. Authored in the kit
  editor's "Category weights" panel. Migration backfills `weight=1`
  (score-preserving). Surfaces only where the score already lives (Candidates
  list + Excel).
- **Anchor scale (V4):** flipped the rating scale to **0..5 with 5 = strongest**
  (was 1 = strongest). 0 = insufficient evidence, -1 = unrated. The catalog
  `anchors[]` was reordered so index = stored value, every renderer is now 0-based,
  and `Get-CandidateScore` is `anchor * 20`. Existing data is migrated once via the
  `anchorScheme='v4'` guard; the remap is score-preserving (see the anchor section).
- **Interview Kits:** "Build from Catalog" now lets you expand a category and tick
  the exact probes to add (with select-all per category), instead of only picking
  a count of first-N probes.
- **Dashboard/Analytics:** removed the match-score KPIs/charts (Overall Match KPI,
  avg-match-by-kit chart, match-score distribution histogram). Per-candidate score
  retained on the Candidates list + Excel.
- **Scoring:** fixed the anchor→score off-by-one (now 1-based; see above).
- **Candidate dialog:** widened 900→1060 px so the footer's Delete button isn't
  clipped.
- **Delete persistence:** deleted evaluations no longer reappear on reload
  (`Sync-CandidateLegacyRatings` rebuild + `_MigrateCandidate` guard/heal).
- Added the `_LogRaterSnapshot` diagnostic logging described above.

## Agent skills

### Issue tracker

Issues and specs are local markdown files under `.scratch/<feature-slug>/`. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default roles (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`), recorded as a `Status:` line in each ticket file. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
