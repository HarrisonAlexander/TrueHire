# TrueHire v2 (AI companion)

Native-window Windows web app: Windows PowerShell 5.1 local server + HTML/CSS/JS UI in its own WebView2 window,
scaffolded once from the native-window-webapp framework. Read `docs/architecture.md` before changing anything; recipes
for routes, events, actions, settings, secrets and UI scripts are there. Read the repo-root `GLOSSARY.md` and
`docs/adr/` too.

- **One writer per file (ADR 0002).** v1 owns `jobs.json`, `kits.json`, `candidates.json`. v2 reads them and never
  writes them. Every v2 file write goes through `Write-ThFileAtomic`, which refuses those names. Don't bypass it.
- **AI never judges Candidates (ADR 0001).** No ranking, scoring, comparing or recommending; every AI output is a
  Suggestion through the Review list.
- v2's own files (settings, secrets, lock, log) stay in `v2\data\`, never in the TrueHire data folder.
- Everything must run under **Windows PowerShell 5.1** (`powershell.exe`), not PS7: no `??`, ternaries or `&&`.
  Keep `.ps1` files ASCII; `.cmd` files CRLF.
- `$ThState` holds data only, never scriptblocks. New functions go in `app\core\` or `app\routes\` so every runspace loads them.
- The UI has a strict CSP: no inline script or `on*=` handlers. New UI code = a new `.js` file using the `th` object (`ui\app.js`).
- Never send secret plaintext to the UI.
- Run the tests after changes: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1`
  (they drive the real server over HTTP; no window opens; `%APPDATA%` is pointed at a temp folder).
