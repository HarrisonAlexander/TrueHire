# AI lives inside the WPF app, with its current look

AI question generation is built into the existing WPF app (v1). It uses the same window, the same theme and the same screens, plus a "Generate with AI" button and a review dialog. A separate web companion app (WebView2 plus a loopback server, from the native-window-webapp framework) was built and then rejected. Its dark web UI was a drastic change from the app the manager knows, and running two apps made the AI feel bolted on. That branch was deleted. Its engine, generator and flag code were reused here, but not its UI.

## Consequences

- **AI calls run off the UI thread.** A turn can take up to two minutes, so it runs in a background runspace. Results come back to the dispatcher, and the window never freezes. Every turn can be cancelled and stops at 120 seconds.
- **One app writes every file.** v1 is the only writer of `authored-questions.json`, just as it is of `jobs.json`, `kits.json` and `candidates.json`. That removes the one-writer-per-file problem the companion app had to guard against.
- **Engines are configurable in Settings:** a locally installed, signed-in Claude Code or Codex CLI, or an API key for Anthropic, OpenAI or OpenRouter. API keys are stored DPAPI-encrypted for the current Windows user and are never shown in full again.
- **ADR 0001 still applies.** The AI only drafts Questions, and every one passes through the review dialog before it is kept.
- **Packaging is unchanged.** The new code ships in the same exe and MSI.
