# 05: Release check

**What to build:** Confirm the feature is done and documented.

**Blocked by:** 01, 02, 03, 04

**Status:** ready-for-human

- [x] One live run against the real Anthropic API from inside the WPF app: generate from a Kit's Category, edit one Suggestion, accept it, reject another, add the accepted one to the Kit, and see it in the Question Library; the outcome is recorded in this ticket's Comments
- [x] Screenshots of the Kit editor, review dialog and Settings confirm the existing look is unchanged apart from the new controls
- [ ] A case-insensitive search of the branch, including file names, finds no trace of the pre-rebrand product name (the maintainer runs it; the name must not be written into the repo)
- [x] `CLAUDE.md` documents the AI layer (Engines, the background runspace pattern, key storage, ADRs 0001 and 0002) and a "Recent changes" entry; the README mentions AI question generation
- [x] All tests pass; the exe and MSI still build

## Comments

- Docs, screenshots, tests and builds (2026-11-28):
  - `CLAUDE.md` gained an "AI layer" section (ADRs 0001 and 0002; the five Engines and the status-bar Settings link; the background runspace + DispatcherTimer pattern with the 120 s deadline and Cancel; DPAPI keys in `ai-keys.json`, never logged; generate, review and flags; Authored Questions ownership; the three AI test scripts), an updated Architecture tree and run/test list, and a "Recent changes" entry. The README gained an "AI question generation" section plus Architecture, Testing and tab-table mentions; the quick start is untouched. README screenshots were not regenerated. `tools/Capture-Screenshots.ps1` now dot-sources the new lib and view files, because the Kit editor calls `Get-GenerateCategory` and the tool would otherwise fail on that tab.
  - Screenshots: the Kit editor, the review dialog (three Suggestions: one clean, one flagged as a risky topic, one flagged as a near-duplicate of a Catalog Question) and Settings (Anthropic API, masked demo key) were rendered offscreen against a throwaway copy of `data\demo-full.truehire.zip` with no AI call, into the session scratchpad's `release-shots\`. `main` (967b37c) was rendered the same way from a temporary `git worktree`, which was then removed. Kit editor, branch compared with `main` at 1904x1061: 1,075 pixels differ, all inside one box (x 1585-1742, y 812-1054) that holds only the new "Generate with AI" link on the Category header and the new "Settings" link in the status bar. Nothing else changed. The two dialogs use the existing dialog chrome (navy header band, white footer) and only Theme.ps1 styles.
  - Tests: `test\ai.ps1` 50 OK, `test\generate.ps1` 29 OK, `test\flags.ps1` 49 OK, `test\smoke.ps1` 36 OK, 0 FAIL.
  - Builds: `build\Build-Exe.ps1` produced `dist\TrueHire.exe`, and its bundle contains `lib\Ai.ps1`, `AiWorker.ps1`, `Secrets.ps1`, `Generator.ps1`, `views\Settings.ps1` and `GenerateQuestions.ps1`. `build\Build-Msi.ps1` (WiX 5) produced `dist\TrueHire-1.0.0.msi`, and its File table contains the same six files. Both packages include `lib\` and `views\` whole (`$include`, and `Files Include="StageDir\**"` in `TrueHire.wxs`), so neither build script needed a change.
  - Not done here: the live Anthropic API run and the search for the pre-rebrand name. Both are handled separately.
- Live run against the Anthropic API (2026-11-28), on `wpf-ai-questions` at `98037ca`:
  - **Setup:** a throwaway data folder. The key came from the maintainer's Bitwarden vault with their approval and was stored through `Set-AiKey` in that folder's encrypted `ai-keys.json`. The Engine was `anthropic` with the default model `claude-opus-5-5`.
  - **Generate:** the real review dialog (`New-GenerateWindow`), launched from the "Senior Data Analyst Kit" with Problem Solving preset and a count of 3, was driven through its own buttons. Generate returned 3 Suggestions in 7.0 s: "3 suggestions ready. Edit any of them, then accept or reject each one."
    - Each was a data-analysis Probe for the Requisition with an evidence-seeking Guide ("Did the candidate…? Was there…?").
    - None was flagged.
  - **Review:**
    - I edited the first Suggestion's Probe and accepted it. It was saved as Authored Question `aq-8f5a926d` with the edit, and a copy went into the Kit's Problem Solving category, saved to `kits.json`.
    - I rejected the second. It left the dialog and was not saved.
  - **Question Library:** the accepted Question is under Problem Solving in the merged Catalog, marked authored.
    - Rendering the Library view in this headless harness failed only because it had no main window to look up the `IconBtn` style. The view itself was not at fault, and `smoke.ps1` renders the Library with Authored Questions.
  - **Key check:** the key appeared nowhere in the log, `kits.json` or `authored-questions.json`.
  - **Cleanup:** the throwaway folder, including its encrypted key file, was deleted afterwards.
- **Still open:** the old-name search, which only the maintainer can run.
