# 01: AI Engines and their Settings

**What to build:** The layer v1 uses to call an AI, plus a place in Settings to configure it, in the app's existing look. Port the engine code from `archive/v2-webapp-ai:v2/app/core/Ai.ps1` into a new `lib/` file. There are five Engines: the Claude Code CLI, the Codex CLI, and API keys for Anthropic, OpenAI and OpenRouter. A turn runs in a background runspace, so the WPF window never freezes. It stops at 120 seconds, can be cancelled, and returns its result to the dispatcher. See ADR 0002.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] Settings gains an "AI" section, styled like the rest of Settings, where the manager picks the Engine and a model where relevant
- [ ] The CLI Engines are detected when installed, show as unavailable when not, and need no key
- [ ] API keys for Anthropic, OpenAI and OpenRouter are entered in Settings, stored DPAPI-encrypted for the current Windows user outside the JSON data files, and never shown in full again (masked, with Replace and Remove)
- [ ] A "Test" button checks the selected Engine and reports success or a plain-English error without freezing the window
- [ ] One function runs a turn on any Engine in a background runspace and returns its text, with a 120 s deadline and cancellation
- [ ] Headless tests with fake CLIs and a fake HTTP Engine cover success, error, the timeout and cancel; no test makes a real AI call
- [ ] `test/smoke.ps1` still passes and still renders Settings
