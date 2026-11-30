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

# AI layer (Engines, keys, background turns, Settings dialog) against fakes only
powershell -NoProfile -ExecutionPolicy Bypass -File .\test\ai.ps1

# Generate with AI (prompt, reply checks, retry, deadline, cancel, review dialog) against fakes only
powershell -NoProfile -ExecutionPolicy Bypass -File .\test\generate.ps1

# Suggestion flags (near-duplicates, risky topics, false positives) against fakes only
powershell -NoProfile -ExecutionPolicy Bypass -File .\test\flags.ps1
```

Run `smoke.ps1` after any view or library change, and the three AI scripts after
any change to `lib/Ai*.ps1`, `lib/Secrets.ps1`, `lib/Generator.ps1`,
`views/Settings.ps1` or `views/GenerateQuestions.ps1`. Each prints `OK`/`FAIL`
per check and exits 1 on any failure. None of them makes a real AI call (see
"AI layer" below). There is no build step for the scripts and no unit-test
framework.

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
lib/Secrets.ps1      AI API keys: DPAPI (CurrentUser) in <data>\ai-keys.json
lib/Ai.ps1           AI settings, Engine status, Start-/Stop-/Wait-AiTurn
                     (background runspace + DispatcherTimer), Start-UiPoll
lib/AiWorker.ps1     the five Engines; self-contained, its TEXT runs inside
                     each turn's runspace
lib/Generator.ps1    Generate with AI: prompt, reply validation, one retry,
                     one 120 s deadline (turns run via lib/Ai.ps1), and the
                     Suggestion flags (near-duplicate, risky topic)
views/Shell.ps1      main window + Show-View tab router (clears ContentHost,
                     calls the matching Show-*View); status-bar Settings link
views/Settings.ps1   Settings dialog (AI section: Engine, model, keys, Test)
views/GenerateQuestions.ps1  the Generate with AI review dialog
views/*.ps1          one $Script:XxxXaml here-string + one Show-XxxView per tab
```

`TrueHire.ps1` dot-sources `Secrets` → `Ai` → `Generator` after the other libs,
and `Settings` / `GenerateQuestions` after the tab views. `tools/Capture-Screenshots.ps1`
keeps its own copy of that list — update both.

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

### Authored Questions
The manager's own Questions live in `<data folder>\authored-questions.json`
(format: [docs/authored-questions.md](docs/authored-questions.md)), loaded into
`$Data.AuthoredQuestions`. They are **never** written into the Catalog:
`Get-CatalogWithAuthored` merges them into an in-memory copy for the Question
Library and Build/Pick from Catalog, so `$Data.Catalog`, exports and
`data/categories.json` stay the shipped Catalog. Change them only through
`Add-AuthoredQuestion` / `Remove-AuthoredQuestion` (atomic save). A Kit stores
its own copy (`source='authored'`, `authoredId` for provenance only), so
deleting one never changes a Kit. A bad file is a WARN and is ignored.

### Per-candidate score scope
The derived score appears **only** on the Candidates list (ring/bar + default
sort) and the Excel export. It was removed from the Dashboard and Analytics
(no "Overall Match" KPI, no avg-by-kit chart, no distribution histogram).
`Compute-Metrics` still returns `OverallMatchPct`/`RankedCandidates` because the
Excel report and `smoke.ps1` consume them — leave them in place.

## AI layer

AI drafts interview Questions and nothing else. Two ADRs bound it; read them
before changing anything here:

- [ADR 0001](docs/adr/0001-ai-never-judges-candidates.md) — the AI never rates,
  scores, ranks, compares or recommends Candidates. Generation sends **no**
  Candidate data, and every AI output is a Suggestion that passes through the
  review dialog before it is kept. No chat, no AI-set Weights.
- [ADR 0002](docs/adr/0002-ai-lives-in-the-wpf-app.md) — the AI lives inside
  this WPF app with its existing look (the web companion app was rejected).
  Turns run off the UI thread, and this app is the only writer of every data
  file, `authored-questions.json` included.

### Engines
Five Engines, all defined in one place, `Get-AiEngineDef` (lib/AiWorker.ps1) —
add or change per-Engine behavior there, not with `switch` statements elsewhere:

| Name | Kind | How it is reached |
|---|---|---|
| `claude_code` | cli | the locally installed, signed-in Claude Code CLI (`claude -p`, stream-json, no tools, no MCP, no saved session) |
| `codex` | cli | the locally installed, signed-in Codex CLI (`codex exec --json`, read-only sandbox, shell disabled) |
| `anthropic` | api | Anthropic Messages API with a saved key |
| `openai` | api | OpenAI Chat Completions with a saved key |
| `openrouter` | api | OpenRouter Chat Completions with a saved key |

They are configured in the **Settings** dialog (views/Settings.ps1), opened from
the "Settings" link in the status bar next to "View log". The chosen Engine and
per-Engine models live in `settings.json → ai` (`Get-AiConfig` / `Set-AiConfig`,
persisted on Save). `Get-AiEngineStatus` is fast: it finds CLIs
(`Find-AiCli`: saved path, PATH, npm shims, known locations, and the global npm
folder of every fnm-installed Node, newest first, since fnm puts CLIs on PATH
only inside its own shells) and checks for a saved key, but never starts a CLI or touches the network. The **Test** button
runs a `-Mode test` turn (CLI sign-in status / an authenticated API call) in the
background. With no usable Engine, "Generate with AI" explains how to set one up
and offers to open Settings (`Get-GenerateEngineProblem`).

### Background turns: runspace + DispatcherTimer
A turn can take up to two minutes, so it never runs on the UI thread:

1. `New-AiTurnRequest` resolves everything **on the UI thread** — Engine, model,
   CLI path, and the API key (decrypted only here, held in memory only).
2. `Start-AiTurn` opens a fresh runspace, loads the **text** of
   lib/AiWorker.ps1 into it, and runs `Invoke-AiWorker` with `BeginInvoke`. It
   returns a job at once. AiWorker.ps1 must stay self-contained: no other
   TrueHire function exists in that runspace.
3. With `-OnComplete`, `Start-UiPoll` starts a `DispatcherTimer` on the calling
   thread that polls `Get-AiTurnResult` (150 ms) and calls
   `OnComplete($Result, $Context)` exactly once, **on the UI thread**, so the
   handler can touch controls directly. State rides on the timer's `.Tag` and
   per-call data on `-Context` — no `.GetNewClosure()` (gotcha 2).
4. Every turn stops at **120 s** (`$Script:AiDefaultTimeoutSec`) and can be
   cancelled (`Stop-AiTurn`: kills the CLI process tree or aborts the HTTP
   request). Either way OnComplete still fires once, with `Status = 'timeout'`
   or `'cancelled'`. A stopped runspace is disposed off the UI thread by
   `_AiReleaseJob` (a tiny compiled thread-pool helper), so Cancel never blocks.

Result shape: `{ Status = ok|error|timeout|cancelled; Text; Error; Model; Usage; Engine }`.
`Error` is plain English. `Wait-AiTurn` is the blocking form for tests.

### Key storage
API keys live in `<data folder>\ai-keys.json` (lib/Secrets.ps1), **beside but
never inside** the data JSON files, so they are not in `settings.json` and not in
`.truehire.zip` exports. Each value is DPAPI-encrypted for the current Windows
user (`ProtectedData`, scope `CurrentUser`, app-specific entropy — changing the
entropy orphans every saved key). A copied data folder reads as "no key" for
another user or PC. Plaintext leaves Secrets.ps1 only through `Get-AiKey`,
called by `New-AiTurnRequest`; the UI shows `Get-AiKeyMasked` (dots + last 4)
with Replace / Remove and never the full key again. **Never log a key, put one
in an error message, or write it to any other file.** `$Script:AiTestBaseUrl` is
a test-only seam that honors loopback URLs only, so a decrypted key can only go
to the real provider or a fake on this PC.

### Generate → review → flags
1. **Launch.** "Generate with AI" on each Catalog Category header in the Kit
   editor (Category fixed, the Requisition title sent for context, Kit id
   passed) or in the Question Library (any Category, no Kit). Custom
   kit-local Categories get no button.
2. **Generate** (lib/Generator.ps1). `New-QuestionGenerationPrompt` sends the
   Category name, description, its Catalog Questions as style examples, the
   Requisition title if any, the count (1–10), and the manager's optional
   "Steer the AI" note (`-Guidance`: trimmed, capped at
   `$Script:GuidanceMaxLength` = 500 chars, placed before the fixed rules so it
   can't override them; sent only, never saved) — nothing about Candidates.
   `ConvertFrom-SuggestionReply` requires JSON with a non-empty probe and guide
   per item; a malformed reply gets **exactly one** retry. The whole
   generation, retry included, shares **one** 120 s deadline
   (`Step-QuestionGeneration` drives it through the same `Start-UiPoll`).
3. **Flags.** `Add-SuggestionFlags` runs once when the Suggestions arrive:
   near-duplicate (content-word Dice similarity ≥ `$Script:DuplicateThreshold`
   against every Catalog **and** Authored Question) and risky topic
   (word-boundary regexes for protected characteristics; everyday words like
   "health" or "race" only hit in phrases about the person). Deterministic,
   local, no AI call. Flags **warn and never block**.
4. **Review** (views/GenerateQuestions.ps1). Each Suggestion is a card with
   editable Probe and Guide, its flag lines, and Accept / Reject. Accept →
   `Add-AuthoredQuestion` (the edited text; id `aq-` + the Suggestion's 8 hex,
   so a double accept can't duplicate). From a Kit with "Also add accepted
   questions to this kit" ticked, a copy also goes into that Kit Category.
   Reject discards; nothing is saved.

### Authored Questions ownership
This app is the **only** writer of `authored-questions.json` (ADR 0002); see
"Authored Questions" under Data model invariants and
[docs/authored-questions.md](docs/authored-questions.md) for the format. The
generator never writes it; only an Accept in the review dialog (or a delete in
the Question Library) does.

### Tests
`test/ai.ps1` (Engines, keys, turns, Settings dialog), `test/generate.ps1`
(prompt, reply checks, retry, deadline, cancel, review dialog) and
`test/flags.ps1` (duplicates, every risky topic, false-positive phrases) run
against fakes in `test/fixtures/`: `fake-claude.ps1` / `fake-codex.ps1` stand in
for the CLIs (via the saved CLI path) and `FakeProvider.ps1` is a loopback HTTP
stand-in for the three APIs (via `$Script:AiTestBaseUrl`). Each uses a throwaway
`TRUEHIRE_DATA_ROOT`. **No test may make a real AI call.**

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

8. **A PowerShell 7 window can leak its modules into the app.** Launched from pwsh
   through `cmd` (e.g. `Run-TrueHire.cmd`, or any launcher that passes the
   environment on), Windows PowerShell inherits pwsh's `PSModulePath`, and the
   first `Expand-Archive` autoloads pwsh's `Microsoft.PowerShell.Archive`, which
   fails with "Cannot find an overload for ExtractToDirectory", so every Import
   fails. `TrueHire.ps1` resets the path with `Get-WindowsPowerShellModulePath`
   (lib/Export.ps1) before any module loads; keep that line ahead of the boot.

9. **Dialogs are fixed-size.** `ConvertTo-Window` turns the default
   `ResizeMode` (CanResize) into `NoResize`. A tiling window manager (GlazeWM)
   tiles every resizable window to fill the screen, so a resizable dialog opened
   huge; a fixed-size one floats at its designed size. A window that sets its
   own `ResizeMode` (the shell's `CanMinimize`) keeps it.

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

- **AI question generation:** "Generate with AI" in the Kit editor (per Catalog
  Category) and the Question Library drafts Questions with one of five Engines
  (Claude Code CLI, Codex CLI, Anthropic / OpenAI / OpenRouter API key), chosen
  in the new Settings dialog (status-bar link). Turns run in a background
  runspace with a 120 s deadline and Cancel; keys are DPAPI-encrypted in
  `ai-keys.json`. Suggestions carry near-duplicate and risky-topic flags and
  are edited, accepted or rejected in a review dialog; accepted ones become
  Authored Questions (`authored-questions.json`, owned by this app) and can be
  copied into the Kit. New: lib/Secrets.ps1, lib/Ai.ps1, lib/AiWorker.ps1,
  lib/Generator.ps1, views/Settings.ps1, views/GenerateQuestions.ps1, ADRs 0001
  and 0002, and test/ai.ps1, test/generate.ps1, test/flags.ps1. The existing
  look is unchanged apart from the new controls. See "AI layer" above.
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
