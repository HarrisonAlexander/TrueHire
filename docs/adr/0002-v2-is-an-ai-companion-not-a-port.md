# v2 is an AI companion app, not a port

TrueHire v2 is a small app on the native-window-webapp framework (WebView2 + loopback HttpListener). It lives in `v2/` and contains only the AI screens. The WPF app (v1) stays the full product. Porting all six WPF tabs was rejected as too large for what it buys: the AI features need a web UI only for streaming and a chat-style surface, and none of the existing tabs do. Adding AI to the WPF app directly was also rejected. Turns can take minutes, so the WPF app would need background runspaces and dispatcher marshalling, which the framework already provides.

## Consequences

- **One writer per file.** v1 loads everything at startup and saves whole files from memory, so it would silently overwrite anything v2 wrote to them while it was open. v2 therefore reads `jobs.json`, `kits.json` and `candidates.json` for context and never writes them. v2 owns its own files in the same data folder: the Review list and Authored Questions. v1 only reads Authored Questions and merges them into its Catalog screens.
- **The scaffold is a one-time copy.** `New-NativeApp.ps1` renames inside the files, so later framework fixes are carried into `v2/` by hand.
- **Packaging stays with v1.** v1 keeps the exe and the MSI; v2 runs from `TrueHire.cmd`.
- **Storage stays JSON.** SQLite was not adopted: the data is about 40 KB for one user, and SQLite on PowerShell 5.1 means shipping a native DLL, which locked-down PCs often block.
