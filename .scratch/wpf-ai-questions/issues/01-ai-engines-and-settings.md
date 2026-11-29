# 01: AI Engines and their Settings

**What to build:** The layer v1 uses to call an AI, plus a place in Settings to configure it, in the app's existing look. Port the engine code from `v2/app/core/Ai.ps1` in the prior-art folder (see the spec) into a new `lib/` file. There are five Engines: the Claude Code CLI, the Codex CLI, and API keys for Anthropic, OpenAI and OpenRouter. A turn runs in a background runspace, so the WPF window never freezes. It stops at 120 seconds, can be cancelled, and returns its result to the dispatcher. See ADR 0002.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] Settings gains an "AI" section, styled like the rest of Settings, where the manager picks the Engine and a model where relevant
- [x] The CLI Engines are detected when installed, show as unavailable when not, and need no key
- [x] API keys for Anthropic, OpenAI and OpenRouter are entered in Settings, stored DPAPI-encrypted for the current Windows user outside the JSON data files, and never shown in full again (masked, with Replace and Remove)
- [x] A "Test" button checks the selected Engine and reports success or a plain-English error without freezing the window
- [x] One function runs a turn on any Engine in a background runspace and returns its text, with a 120 s deadline and cancellation
- [x] Headless tests with fake CLIs and a fake HTTP Engine cover success, error, the timeout and cancel; no test makes a real AI call
- [x] `test/smoke.ps1` still passes and still renders Settings

## Comments

- Built in `lib/Ai.ps1` (settings, availability, `Start-AiTurn` / `Stop-AiTurn` / `Wait-AiTurn`), `lib/AiWorker.ps1` (the five Engines, run inside the background runspace), `lib/Secrets.ps1` (DPAPI keys in `ai-keys.json`, beside but outside the data JSON files) and `views/Settings.ps1`.
- v1 had no Settings screen, so Settings is a new modal dialog in the existing dialog chrome, opened from a "Settings" link in the status bar beside "View log". Its AI section uses only Theme.ps1 styles.
- Tests: `test/ai.ps1` (fakes in `test/fixtures/`, no real AI calls); `test/smoke.ps1` also parses and builds the Settings dialog.