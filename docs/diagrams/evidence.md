# Architecture evidence

**Commit:** `391ee3a` (2026-11-11, branch `main`)
**Repository:** TrueHire (TrueHire, PowerShell + WPF)
**Flow drawn:** launcher → TrueHire.ps1 boot → JSON data through the data layer → WPF shell and views → HTML handouts, Excel report, `.truehire.zip` bundles
**Files:** architecture.html · architecture.png · architecture.svg

## Nodes

| ID | Node | Accent | Citation | What proves it |
|---|---|---|---|---|
| N1 | Launchers | | `Run-TrueHire.cmd:14` `build/Launcher.cs:70` | The .cmd runs `powershell.exe -File TrueHire.ps1`; the compiled EXE launcher starts `powershell.exe` against the extracted script |
| N2 | Boot | | `TrueHire.ps1:44-57` | Entry script dot-sources every lib and view file |
| N3 | Seed data | | `lib/Data.ps1:53-57` | Seed map from user files to `sample-*.json` / `default-settings.json` in `data/` |
| N4 | User data store | | `lib/Data.ps1:30-36` | `$Script:UserDataDir` is `TRUEHIRE_DATA_ROOT`, `userdata\` (portable.flag) or `%APPDATA%\TrueHire` |
| N5 | Data layer | yes | `lib/Data.ps1:636` | `Load-TrueHireData` returns the single hashtable every view works on; `Save-*` live in the same file |
| N6 | Shell + views | yes | `views/Shell.ps1:209` `views/Shell.ps1:200-205` | `Show-TrueHireShell` builds the window; the tab switch routes to the six `Show-*View` functions |
| N7 | HTML handouts | | `lib/HtmlOutput.ps1:283` | Handout HTML written with `Set-Content`; rating sheet at line 470 |
| N8 | Excel report | | `lib/ReportExcel.ps1:225` | `Export-Excel` writes the multi-sheet analytics workbook (ImportExcel module) |
| N9 | Export bundles | | `lib/Export.ps1:247` | `Compress-Archive` writes the `.truehire.zip` full-export bundle |

## Arrows

| ID | From → To | Carries | Citation | What proves it |
|---|---|---|---|---|
| A1 | N1 → N2 | run script | `Run-TrueHire.cmd:14` `build/Launcher.cs:70` | Both launchers start `powershell.exe` on TrueHire.ps1 |
| A2 | N2 → N5 | load data | `TrueHire.ps1:65` | `$Data = Load-TrueHireData` |
| A3 | N3 → N4 | first-run copy | `lib/Data.ps1:62` | `Copy-Item` of each seed file when the user file does not exist yet (drawn dashed: first run only) |
| A4 | N3 → N5 | catalog | `lib/Data.ps1:645` | `Read-JsonFile $Script:CategoriesPath`, which points at the seed dir (`lib/Data.ps1:44`), never copied to the user store |
| A5 | N4 → N5 | JSON read | `lib/Data.ps1:77` | `Read-JsonFile`: `Get-Content … \| ConvertFrom-Json` |
| A6 | N5 → N4 | JSON write | `lib/Data.ps1:120` | `Write-JsonFile`: `ConvertTo-Json -InputObject … -Depth 12` |
| A7 | N2 → N6 | data hashtable | `TrueHire.ps1:84` | `Show-TrueHireShell -Data $Data` |
| A8 | N6 → N5 | save-* calls | `views/Candidates.ps1:267` `views/InterviewKits.ps1:449` `views/JobReqs.ps1:346` | Views call `Save-Candidates` / `Save-Kits` / `Save-Jobs` (32 call sites in 3 views) |
| A9 | N6 → N7 | handout / sheet | `views/Candidates.ps1:1084` `views/Candidates.ps1:1111` | Candidate view calls `New-InterviewHandoutHtml` and `New-RatingSheetHtml`, then `Open-TrueHireOutput` |
| A10 | N6 → N8 | analytics xlsx | `views/Analytics.ps1:649` | `Export-AnalyticsReport -Data … -Filters …` |
| A11 | N6 ↔ N9 | export / import | `views/JobReqs.ps1:462` `views/JobReqs.ps1:368` | `Write-FullExportBundle` (export) and `Read-FullExportBundle` (import); per-job-req bundles at lines 401 and 751 |

## Grouped into one node

- **N1 Launchers**: `Run-TrueHire.cmd` and `build/Launcher.cs` (the TrueHire.exe wrapper). Both do one thing: start PowerShell on TrueHire.ps1.
- **N5 Data layer**: load, migration (`_MigrateCandidate`, `_MigrateKit`, `_MigrateSettings`), CRUD and `Save-*` in `lib/Data.ps1`.
- **N6 Shell + views**: `views/Shell.ps1` plus Dashboard, JobReqs, InterviewKits, QuestionLibrary, Candidates, Analytics; with `lib/Theme.ps1` (XAML window helpers) and `lib/Helpers.ps1` (`Compute-Metrics`, `Get-CandidateScore`, chart and pill builders), which only the views call.
- **N7 HTML handouts**: interview handout (candidate and interviewer copies) and rating sheet (blank and filled).
- **N9 Export bundles**: full export and per-job-req export, both directions.

## Checked and left out

| ID | Relationship | Citation | Why left out |
|---|---|---|---|
| X1 | Every node → Logging | `TrueHire.ps1:44` | Cross-cutting: boot, data layer and views all call `Write-TrueHireLog`. Drawing it would add an arrow to every node without saying anything about the flow |
| X2 | Build-Exe → TrueHire.exe | `build/Build-Exe.ps1:69` | Build time, not run time: `csc.exe` compiles Launcher.cs with the zipped app embedded |
| X3 | Make-DemoData → demo bundle | `tools/Make-DemoData.ps1:17` | Offline tooling that produces `data/demo-full.truehire.zip`; not part of the app's input → output path |
| X4 | Smoke test → lib | `test/smoke.ps1:19` | Test harness dot-sources the data layer; not runtime |
| X5 | Launcher → bundled ImportExcel | `Run-TrueHire.cmd:13` | Prepends `.\Modules` to `PSModulePath` so N8 works offline. Shown as the N8 sublabel instead of an arrow |

## Verification

Run 2026-11-11 against `391ee3a`:

- `verify_citations.py` (repo-architecture-diagram 1.0.0): **33 citations, 0 broken.** 4 classed as call, 2 as dependency, 27 as REVIEW. Every REVIEW line is a PowerShell command call without parentheses (`Save-Candidates $data`), a dot-source (`. (Join-Path …)`), a function definition, or a `.cmd` line, which the 1.0.0 classifier does not recognise; each is explained in "What proves it" above.
- `self_check.py` (diagram-design 2.6.153): `OK docs\diagrams\architecture.html`.
- `verify_geometry.py` (diagram-design 2.6.153): 1 file checked, 0 findings (connector rules 1-6).
- Exports: `export_svg.py` → architecture.svg (parses as XML); `export_png.py` at scale 2 → architecture.png (2560×1442), reviewed visually.
