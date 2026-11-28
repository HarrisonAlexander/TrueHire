# 01: A v2 shell that reads TrueHire data

**What to build:** A new TrueHire v2 app, scaffolded once from the native-window-webapp framework (name TrueHire, prefix Th) into a v2 folder in this repo and owned from then on (see ADR 0002). It opens in its own window and shows two things read from existing data: the 13 Categories from the shipped Catalog, and the Requisitions from v1's data folder. The data folder defaults to v1's default location in the user's roaming app data, and a setting can point it elsewhere. There is no auto-detection of portable or exe data folders. v2's own framework files (settings, secrets, instance lock) stay in v2's own data folder and are never shared with v1.

This ticket also sets up v2's test harness and the guard that enforces the one-writer-per-file rule from the start.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] v2 launches from its launcher and shows the 13 Catalog Categories (name and description)
- [ ] v2 lists the Requisitions found in the configured TrueHire data folder, and shows an empty state when there are none or the folder doesn't exist
- [ ] A setting changes the TrueHire data folder, and the lists reflect it without a restart
- [ ] v2 never writes v1's Requisition, Kit or Candidate files
- [ ] A Pester harness starts v2 hidden against a temporary TrueHire data folder seeded with sample v1 files, and drives it over HTTP
- [ ] A test proves v1's Requisition, Kit and Candidate files are byte-for-byte unchanged after v2 has run and served requests
- [ ] The scaffold carries no reference to the old product name or art; the template's demo routes and screens that v2 doesn't need are removed
- [ ] The framework's own test suite still passes inside v2
