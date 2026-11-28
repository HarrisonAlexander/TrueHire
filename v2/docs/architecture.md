# Native Windows Web App Framework: architecture

Everything runs under **Windows PowerShell 5.1** (present on every Windows 10/11; no PS7, no Node). The UI is plain
HTML/CSS/JS with no build step. Derived from Knucklehead (`M:\VAULT-X\Projects\knuckleHead`, see its
`docs\architecture.md` and ADR-0001 / ADR-0006 for why this stack and why WebView2 over Edge app mode).

## Layout

```
TrueHire.cmd                launcher: unblocks app\ on first run from a zip, starts the server hidden
                             (conhost --headless, -ExecutionPolicy RemoteSigned). Extra args pass through.
build\Build-TrueHire.ps1    portable folder (+ -Zip) in dist\
build\New-AppIcon.ps1        draws app\ui\icon.ico (letters + colour, 16-256 px)
app\
  Start-TrueHire.ps1        entry: $ThState, single-instance lock, listener, token, window, server loop.
                             Params: -Window App|Browser|None, -DataDir, -HeartbeatSec, -ReadyFile (+ test injections)
  core\                      the framework; change rarely
    TrueHire.psm1           module loader: core\*.ps1, then routes\*.ps1, then actions\*.ps1 (each self-registers)
    Server.ps1               listener, request runspace pool, Start-ThBackground, reaping, heartbeat stop, log, scratch
    Http.ps1                 security checks, Register-ThRoute, Send-ThJson / Read-ThJsonBody, static UI files + CSP
    Events.ps1               Add-ThEvent, SSE writer with Last-Event-ID replay
    Window.ps1               Open-ThWindow / Close-ThWindow, WebView2 runtime detection, browser fallback
    Settings.ps1             Register-ThSetting (declare here), Get-ThSetting, Set-ThSettings, schema for the UI
    Secrets.ps1              Get-/Set-/Remove-ThSecret (DPAPI), Get-ThSecretList (masked)
    Jobs.ps1                 Register-ThAction, jobs: background run, process streaming, approve/deny, cancel
    Ai.ps1                   AI engines: detection/sign-in status, API keys, Invoke-ThAiTurn (CLI agents + SSE providers)
    Chat.ps1                 the chat conversation: Start-/Stop-ThChatTurn, Clear-ThChat
  routes\*.ps1               HTTP API, one file per area
    TrueHireData.ps1         TrueHire (v1) data, read-only: Catalog, Requisitions, data folder setting, v1-file write guard
    ReviewList.ps1           the Review list file (review-list.json in the TrueHire data folder): read, append
    ReviewActions.ps1        edit, accept and reject Suggestions
    AuthoredQuestions.ps1    the Authored Questions file (authored-questions.json; format in docs\authored-questions.md)
    Generator.ps1            the question generator: prompt, reply validation + one retry, timeout watchdog, cancel
    Flags.ps1                Suggestion flags: near-duplicate (Catalog + Authored Questions) and risky topic
  actions\*.ps1              one file per action the UI can run (none yet; the framework's demo actions live in
                             tests\fixtures\actions, loaded only with Start-TrueHire.ps1 -TestActionsDir)
  window\Show-ThWindow.ps1   the window host (WinForms + WebView2); lib\ = WebView2 SDK assemblies + loaders
  ui\                        index.html, app.css (tokens), theme.js, app.js (th core), tabs.js, ai.js, truehire.js,
                             generator.js, review.js (Review list buttons), authored.js, settings.js, icon.ico
data\                        runtime (git-ignored): settings.json, secrets.json, truehire.log, truehire.lock,
                             webview-<port>\ (WebView2 profile, deleted on exit), t\ (scratch, emptied at launch; t\tmp = %TEMP%)
tests\                       Pester 5 under 5.1: TestHelpers.ps1 + *.Tests.ps1
```

## TrueHire data (core\TrueHireData.ps1)

- The `truehire.data_folder` setting is the TrueHire (v1) data folder; empty means `%APPDATA%\TrueHire`. It is read on
  every request, so a change applies without a restart. Portable and exe data folders are not auto-detected.
- `Read-ThJsonFile` opens files read-only with `FileShare.ReadWrite` and never writes them back.
- `Assert-ThNotV1File`, called by `Write-ThFileAtomic`, refuses `jobs.json`, `kits.json` and `candidates.json`: v1 is
  their only writer (ADR 0002). v2's own files (Review list, Authored Questions) must go through `Write-ThFileAtomic`.
- The Catalog is read from `..\data\categories.json` (the repo's shipped Catalog), so v2 runs from inside the repo.
- There is no chat screen. The framework's `/api/chat` routes stay only because the AI tests drive them. Don't add a
  chat about Candidates (ADR 0001).

## Question generator and Review list (core\Generator.ps1, core\ReviewList.ps1)

- The manager picks a Catalog Category, an optional Requisition and a count (1-10); `POST /api/generate` starts one
  generation (409 while one runs). The prompt carries the Category's name, description and Catalog Questions as style
  examples, plus the Requisition's title. No Candidate data is sent, so Redaction does not apply (ADR 0001).
- The engine is the default (`ai.engine`, first-run default `anthropic`); other engines stay selectable in Settings.
- The reply is free text: the prompt asks for `{"questions":[{"probe","guide"}]}` and `ConvertFrom-ThSuggestionReply`
  validates it (fences and prose around the JSON are tolerated; every item needs a non-empty probe and guide; extra
  items are cut to the count). A malformed reply gets exactly one retry; a second failure saves nothing.
- The whole generation, retry included, has one fixed 120-second deadline on every engine (not a setting).
  `Watch-ThGeneration` stops it by aborting the running turn's handle the same way `POST /api/generate/cancel` does.
  Tests shorten it with the test-only `Start-TrueHire.ps1 -GenerateTimeoutSec`.
- Valid Suggestions are appended in one locked write to `<TrueHire data folder>\review-list.json` (v2-owned, ADR 0002):
  `{ version: 1, suggestions: [{ id, kind: 'question', status: 'pending', category_id, category_name, probe, guide,
  requisition_id, requisition_title, engine, model, created_at, flags }] }`. Every entry in the file is pending.

## Suggestion flags (core\Flags.ps1)

- `flags` is computed once, when a Suggestion is created (`Invoke-ThGeneration`), and shown in the Review list with its
  `reason`. Flags warn and never block: a flagged Suggestion can still be edited, accepted or rejected. Older entries
  without `flags` show none.
- Both checks are deterministic and local; they make no AI call.
- Near-duplicate (`{ kind: 'duplicate', source: 'catalog'|'authored', category_id, category_name, match, score, reason }`):
  the Probe against every Catalog Question and every Authored Question in any Category (`Get-ThComparisonQuestions`),
  by a Dice coefficient over content words (stop words and interview framing dropped, light stemming). The best match
  at or above 0.6 is flagged.
- Risky topic (`{ kind: 'risky', topic, hit, reason }`): one flag per protected topic whose word list the Probe hits:
  age, family or marital status, pregnancy, health or disability, religion, nationality or national origin, race, sex
  or gender, sexual orientation.
- Authored Questions come from `Read-ThAuthoredQuestions` (core\AuthoredQuestions.ps1, format in`
  `docs\authored-questions.md`) via `Read-ThAuthoredQuestionsForFlags`; a missing or unreadable file counts as none.

## Working the Review list and Authored Questions (core\ReviewActions.ps1, core\AuthoredQuestions.ps1)

- Edit saves a pending Suggestion's Probe and Guide (trimmed, non-empty) in place, adding `edited_at`. Accept appends an
  Authored Question to `<TrueHire data folder>\authored-questions.json` and removes the Suggestion; reject deletes it.
  Suggestions are modified in place, never rebuilt, so fields added later (ticket 04's flags) survive both.
- Each change is one read-modify-write under `$ThState.Lock` through `Write-ThFileAtomic`. Accept writes Authored
  Questions first, with an id derived from the Suggestion's, so a crash between the two writes can't duplicate it.
- The Authored Questions file is the contract v1 reads (ADR 0002): see `docs\authored-questions.md`. Editing an
  Authored Question is not built; deleting never touches a Kit, which holds its own copy of the text.
- UI: `review.js` adds Edit / Accept / Reject to each Review list item through the `th.reviewItem(li, suggestion)` hook
  that `generator.js` calls; `authored.js` is the Authored Questions tab, grouped by Category in Catalog order.

## Runtime model

- **One process.** The main runspace runs the accept loop (`Invoke-ThServerLoop`). Each HTTP request runs
  `Invoke-ThRequest` in a runspace pool (max 48; an SSE connection holds its runspace for its lifetime). Long work goes
  to `Start-ThBackground -Command <function> -Parameters @{..} -Key <id>`: its own runspace, reaped by the loop, errors
  logged.
- **Shared state** is `$ThState`, a synchronized hashtable visible in every runspace. **Data only**: scriptblocks are
  bound to the runspace that created them, which is why routes, actions and settings re-register in every runspace
  through the module loader. Nested records shared across runspaces should be `[hashtable]::Synchronized(@{})`.
  Use `[Threading.Monitor]::Enter($ThState.Lock)` around read-modify-write of files.
- **Security** (`Test-ThRequestAllowed`): source must be loopback; Host must be exactly `127.0.0.1:<port>`; token via the
  `th<port>` HttpOnly SameSite=Strict cookie (set by `/?t=<token>`) or the `X-TH-Token` header; non-GET requires the
  header (a cross-origin page can't send it without a CORS preflight we never answer). The page gets the token from
  `GET /api/bootstrap`. CSP `default-src 'self'` → **no inline `<script>` or `on*=` attributes**; ship JS as files.
- **Lifetime**: the window host *and* the page call `GET /api/heartbeat` every 3 s (the host does it so a minimized
  window, whose timers Chromium throttles, can't time out). After `-HeartbeatSec` (15) of silence the server stops,
  stops the window host and deletes the WebView2 profile. `POST /api/quit` stops it at once.
- **Portable**: nothing is written outside the app folder. `%TEMP%`/`%TMP%` are pointed at `data\t\tmp` so child
  processes and `Add-Type` compiles inherit it.

## Event stream

`GET /api/events` (SSE). Each event: `id: <n>` / `event: <type>` / `data: {"type", "data", "time"}`; ids are the index
in `$ThState.Events`, so reconnects resume with `Last-Event-ID` and a page reload replays everything (the log lives
for the launch; trim it if your app emits a lot).

| type | data | emitted by |
|---|---|---|
| `job_started` | `id, action, label, command, confirm` | `New-ThJob` |
| `job_confirm` | `id` (waiting for Approve / Deny) | `Invoke-ThJob` |
| `job_decided` | `id, decision (approved/denied/cancelled)` | `Invoke-ThJob` |
| `job_output` | `id, line` | `Write-ThJobOutput` |
| `job_done` | `id, status (ok/failed/error/denied/cancelled), exit_code, message` | `Invoke-ThJob` |
| `settings_changed` | `values` | `POST /api/settings` |
| `chat_user` | `text, engine, label` | `Start-ThChatTurn` |
| `chat_text` | `text` (a delta; append) | `Invoke-ThChatTurn` |
| `chat_done` | `status (ok/error/cancelled), engine, label, model, usage {input_tokens, output_tokens, cost_usd}, error` | `Invoke-ThChatTurn` |
| `chat_cleared` | `{}` | `Clear-ThChat` |
| `generate_started` | `category_id, category_name, requisition_id, count, engine, label` | `Start-ThGeneration` |
| `generate_retry` | `problem` (the first reply was malformed) | `Invoke-ThGeneration` |
| `generate_done` | `status (ok/error/timeout/cancelled), added, error` | `Invoke-ThGeneration` |
| `review_changed` | `{}` (the Review list file changed) | `Invoke-ThGeneration`, edit / accept / reject |
| `authored_changed` | `{}` (the Authored Questions file changed) | accept, delete |

## HTTP API

| | |
|---|---|
| `GET /?t=<token>` | sets the cookie, 302 to `/` |
| `GET /api/heartbeat` | keep-alive |
| `GET /api/bootstrap` | `{ token, title, version, window }` |
| `GET /api/events` | SSE |
| `POST /api/quit` | stop the app |
| `GET /api/settings` | `{ values, schema }` |
| `POST /api/settings {section:{name:value}}` | 200 `{ values, schema }`; 400 unknown setting or wrong type |
| `GET /api/secrets` | `{ secrets: [{name, masked}] }` |
| `POST /api/secrets/<name> {value}` / `POST /api/secrets/<name>/delete` | 200 list; 400 / 404 |
| `GET /api/actions` | `{ actions: [{name, label, description, confirm, parameters}] }` |
| `POST /api/jobs {action, arguments}` | 202 job; 400 unknown action / bad argument |
| `GET /api/jobs` | `{ jobs: [...] }` |
| `POST /api/jobs/<id>/approve` \| `deny` \| `cancel` | 200; 409 wrong state; 404 unknown |
| `GET /api/catalog` | `{ categories: [{id, name, description}] }`; 500 when the Catalog can't be read |
| `GET /api/requisitions` | `{ data_folder, folder_exists, requisitions: [{id, req_number, title, status, department, location, openings, target_hire_date}], error }` |
| `GET /api/review` | `{ data_folder, suggestions: [...review-list.json entries], error }` |
| `POST /api/generate {category_id, requisition_id?, count, engine?}` | 202 `{ category_id, category_name, requisition_id, count, engine, label }`; 400 bad input / no engine; 409 one is running |
| `POST /api/review/<sg-id> {probe, guide}` | 200 `{ suggestion }`; 400 empty text; 404 not in the Review list |
| `POST /api/review/<sg-id>/accept {probe?, guide?}` | 200 `{ question }` (the Authored Question); 400 empty text; 404 |
| `POST /api/review/<sg-id>/reject` | 200; 404 |
| `GET /api/authored` | `{ data_folder, questions, groups: [{category_id, category_name, questions}], error }` |
| `POST /api/authored/<aq-id>/delete` | 200; 404 |
| `GET /api/generate` | `{ busy }` |
| `POST /api/generate/cancel` | 200; 409 nothing running |
| `GET /api/ai[?refresh=1]` | `{ setting, engine (resolved default or null), engines: [{engine, label, kind agent\|provider, available, status, status_label, detail, path, model}], busy }` |
| `GET /api/ai/keys` | `{ providers: [{provider, label, has_key, masked}] }` |
| `POST /api/ai/keys/<anthropic\|openai\|openrouter> {key}` / `.../delete` | 200 keys view; 400 empty key |
| `POST /api/ai/keys/<provider>/test {key?}` | `{ ok, status, error }` (saved key when none given) |
| `GET /api/chat` | `{ busy, messages: [{role, content}] }` |
| `POST /api/chat {text, engine?}` | 202 `{ engine, label }`; 400 empty / no engine available; 409 a reply is running |
| `POST /api/chat/stop` \| `clear` | 200; 409 nothing to stop / reply still running |
| `GET /<file>` | static file from `app\ui` |

## Recipes

**API route** — new file `app\routes\<area>.ps1` (first match wins; files load in name order; security already ran):
```powershell
Register-ThRoute POST '^/api/notes/(\w+)$' {
    param($Http)
    $body = Read-ThJsonBody $Http              # parsed JSON (pscustomobject)
    $id = $Http.Match[1]
    Send-ThJson $Http 200 @{ id = $id; ok = $true }
}
```

**Push something to the UI** — from any runspace: `Add-ThEvent 'note_saved' @{ id = $id }`; in a UI script:
`th.on('note_saved', d => ...)`. The UI subscribes to every type that has a handler when the stream connects.

**Long work** — return 202 from the route and do the work in `Start-ThBackground -Command 'Invoke-MyThing' -Parameters
@{ Id = $id } -Key $id`; report progress with events. The function must live in the module (core\ or routes\) so the
background runspace has it.

**Action (run a command with streamed output)** — new file `app\actions\<name>.ps1`:
```powershell
Register-ThAction -Name flush-dns -Label 'Flush DNS cache' -Confirm `
    -Parameters @(@{ name = 'verbose'; label = 'Verbose'; type = 'string'; default = 'no' }) `
    -Plan { param($A) @{ FilePath = 'ipconfig.exe'; ArgumentList = @('/flushdns') } }   # or @{ Script = '...' }
```
`-Run { param($Job, $A) Write-ThJobOutput $Job 'line'; 0 }` runs in-process instead (check `$Job.cancel_requested`).
The action appears in the UI with a form for its parameters.

**Setting** — add `Register-ThSetting -Section x -Name y -Default <bool|number|string> [-Allowed a, b]` to the
declared block in `core\Settings.ps1` (or any routes\/actions\ file). Read with `Get-ThSetting x y`. It appears in the
Settings dialog automatically.

**Call an AI engine from your code** — anywhere in a background runspace (a job's `-Run`, a `Start-ThBackground`
function):
```powershell
$engine = Resolve-ThAiEngine ''          # '' = the default (Settings > AI > engine; auto = first available)
$r = Invoke-ThAiTurn -Engine $engine -Messages @(@{ role = 'user'; content = 'Summarise: ...' }) `
    -OnText { param($d) Add-ThEvent 'my_text' @{ text = $d } }       # optional streaming
$r.text; $r.model; $r.usage.output_tokens
```
How each engine runs (all from `core\Ai.ps1`):
- **Claude Code**: `claude -p --output-format stream-json --verbose --include-partial-messages --no-session-persistence
  --strict-mcp-config --tools ""` (+ `--append-system-prompt`, `--model`), prompt on stdin, cwd = a scratch folder.
  No tools and no MCP servers, so it can only answer; nothing is saved under `~\.claude\projects`. Your own
  `~\.claude` settings and hooks still load (Knucklehead adds `--restricted` to ignore them).
- **Codex**: `codex exec --ephemeral --json --skip-git-repo-check --ignore-user-config -c sandbox_mode="read-only"
  -c approval_policy="never" --disable shell_tool --disable unified_exec` (+ `-m`), prompt on stdin. Answers only.
  It sends whole messages, not deltas, so its replies appear at once.
- **Anthropic / OpenAI / OpenRouter**: streamed HTTP (`Invoke-ThSseRequest`), key from the Secret `<provider>_api_key`,
  model from `ai.<provider>_model`. OpenRouter reports the cost; Claude Code reports `total_cost_usd`.
- Agents keep no conversation: each turn's prompt carries the history ("Conversation so far: ..."), so you can switch
  engines mid-chat. Detection mirrors Knucklehead: PATH (real `.exe` preferred, npm shims parsed), then the usual install
  folders, or `ai.claude_path` / `ai.codex_path`. Sign-in is `claude auth status` / `codex login status`, cached until
  "Re-check engines" or a path change.
- Tool use (letting the model call your app's functions with approval) is the big step up: Knucklehead's
  `core\ProviderBrain.ps1` (API tool loop) and `gateway\mcp-stdio.ps1` (your tools as an MCP server for Claude Code/Codex).

**Secret** — `Set-ThSecret 'api_key' $value` / `Get-ThSecret 'api_key'`. Never send plaintext to the UI.

**UI feature** — new `app\ui\<feature>.js` (+ `.css`), linked in `index.html` after `app.js`. Use `th.get`, `th.api`,
`th.on`, `th.el`, `th.toast`, and `th.ready.then(boot => ...)` for anything that needs the token. Colours come from the
tokens in `app.css` (define both themes). Append streamed text with `el.append(text)`, never `textContent +=`.

## PowerShell 5.1 rules of thumb

- No `??`, `?:`, `&&`/`||` pipeline chains, `-Parallel`, or `ForEach-Object -Parallel`. Test with `powershell.exe`, not `pwsh`.
- Keep `.ps1` files ASCII (5.1 reads BOM-less files as ANSI). `.cmd` files must be CRLF (`.gitattributes`).
- Run child PowerShell with `-File` (not `-Command`: stderr comes back as CLIXML) and `-NonInteractive`.
- `ConvertTo-Json -Depth 10`; wrap single-item arrays with `@(...)` before serialising.
- Return arrays from functions with `, $array` to stop unrolling; and remember a caller that pipes it gets the whole
  array as one object - wrap the call in `( )` first.
- With `$ErrorActionPreference = 'Stop'`, `2>&1` on a native command turns stderr into a terminating error.

## Tests

The seam is the real server driven over HTTP (`tests\TestHelpers.ps1`): `Start-ThTTestServer` launches
`Start-TrueHire.ps1 -Window None -ReadyFile ...` hidden with a temp data folder and returns `{ Base; Token; Port; ... }`;
`Invoke-ThTApi`, `Read-ThTEvents -Until {...}`, `Start-ThTJob`, `Wait-ThTJobEvent`. AI tests never touch a real account: `tests\fixtures\fake-claude.ps1` / `fake-codex.ps1` are set as `ai.claude_path` /
`ai.codex_path` (a `.ps1` CLI runs under Windows PowerShell), and `fixtures\FakeProvider.ps1` serves the three provider
APIs locally for a server started with `-AiBaseUrl`. Window tests pass stub programs
via `-WebView2Version`, `-WindowHostPath`, `-BrowserPath`, so no window ever opens. Helpers are named `Verb-ThT*` so
they can't shadow app functions.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1 -Path tests\Jobs.Tests.ps1
```

## Bigger features: where to look in Knucklehead

The template keeps the generic core. When an app needs more, copy the pattern from `M:\VAULT-X\Projects\knuckleHead\app`:

| Need | Knucklehead file(s) |
|---|---|
| Portable passphrase vault (PBKDF2 → KEK, AES-CBC + HMAC, data key, re-wrap on passphrase change) | `core\Vault.ps1`, `routes\vault.ps1`, `ui\settings.js` (unlock dialog) |
| Encrypting files at rest with that key (append-only encrypted records, encrypted output folders) | `core\SessionStore.ps1` |
| Persistent sessions/projects on disk (folder per session, transcript, reopen) | `core\Sessions.ps1`, `routes\sessions.ps1`, `ui\sessions.js` |
| Running something **elevated** (UAC `runas`) and still streaming/cancelling it (flag files + tailed log) | `core\Collections.ps1` (`Invoke-KhElevatedRun`), `elevated\*.ps1` |
| Classifying commands into risk tiers / hard stops before running them | `core\Safety.ps1`, `core\Gateway.ps1` |
| Calling an LLM API with streaming (SSE client), tool loop, cost tracking and caps | `core\Sse.ps1`, `core\ProviderBrain.ps1`, `brains\Anthropic.ps1`, `core\CostGuard.ps1` |
| Driving Claude Code / Codex CLIs as the engine, exposing your tools over MCP (stdio server in PS 5.1) | `core\Agents.ps1`, `brains\ClaudeCode.ps1`, `gateway\mcp-stdio.ps1` |
| Self-update of a bundled dependency with hash + signature checks | `core\Tss.ps1` (ADR-0004/0005) |
| Redacting PII from exported reports | `core\Report.ps1` |
| File upload by drag-and-drop | `routes\collections.ps1` (`/api/uploads`), `ui\collections.js` |

## Known limits

- `TrueHire.cmd` flashes a console for ~150-400 ms on double-click (inherent to `.cmd`). Don't add a `.vbs`
  launcher: VBScript is being removed from Windows and Smart App Control blocks downloaded scripts.
- If the server is killed hard, `data\webview-<port>\` stays behind until deleted by hand.
- Secrets use DPAPI: they don't travel with the folder to another user or PC (by design). Use the Knucklehead vault
  pattern if they must.
- The chat lives in memory: it survives a page reload (event replay) but not a restart. Persist
  `$ThState.Chat.Messages` if you need that (Knucklehead's `core\Sessions.ps1` for encrypted sessions).
- Codex loads your `~\.agents` skills into every prompt (~27k input tokens per message here); with a ChatGPT sign-in
  that costs nothing per token, but it is slower.
- The event log grows for the life of the launch. Fine for a desktop tool; cap it for chatty apps.
