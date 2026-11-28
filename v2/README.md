# TrueHire v2: the AI companion

TrueHire v2 is a small companion app to the TrueHire desktop app (v1, the WPF app in the repo root). It holds only the
AI screens. v1 stays the full product. See [`../docs/adr/0002-v2-is-an-ai-companion-not-a-port.md`](../docs/adr/0002-v2-is-an-ai-companion-not-a-port.md)
and [`../docs/adr/0001-ai-never-judges-candidates.md`](../docs/adr/0001-ai-never-judges-candidates.md).

It runs on the native-window-webapp framework: Windows PowerShell 5.1 serves an HTML/CSS/JS UI on a random loopback
port, shown in its own WebView2 window. It was scaffolded once with `New-NativeApp.ps1` (name TrueHire, prefix `Th`) and
is owned here from then on; framework fixes are carried over by hand.

## Run

```powershell
.\v2\TrueHire.cmd                    # its own window
.\v2\TrueHire.cmd -Window Browser    # the default browser instead
```

Requirements: Windows 10/11, Windows PowerShell 5.1 and the WebView2 runtime. Pester 5 only for the tests.

## What it shows today

- **Catalog**: the 13 Categories in the shipped Catalog (`..\data\categories.json`).
- **Requisitions**: the Requisitions in the TrueHire data folder, read from v1's `jobs.json`.

## Where data lives

| What | Where | Written by |
|---|---|---|
| TrueHire data (`jobs.json`, `kits.json`, `candidates.json`) | Settings > TrueHire > Data folder; empty = `%APPDATA%\TrueHire` (v1's default) | v1 only. v2 reads them and never writes them. |
| v2's own settings, secrets (DPAPI), log, instance lock | `v2\data\` | v2 only |

There is no auto-detection of v1's portable (`userdata\`) or exe data folders: set the Data folder setting to point at one.

**One writer per file.** v1 loads its files at startup and saves them whole, so it would overwrite anything another
program wrote. v2's file writer (`Write-ThFileAtomic`) refuses any file named `jobs.json`, `kits.json` or
`candidates.json`, and a test checks those files are byte-for-byte unchanged after v2 has run.

## Test

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File v2\tests\Run-Tests.ps1
```

The tests start the real server hidden, with a temporary v2 data folder, a temporary `%APPDATA%`, and a temporary
TrueHire data folder seeded from `tests\fixtures\v1-data`, and drive it over HTTP. No window opens. `TrueHireData.Tests.ps1`
covers the v2 features; the rest is the framework's own suite (its demo actions live in `tests\fixtures\actions` and are
loaded only by the tests).
