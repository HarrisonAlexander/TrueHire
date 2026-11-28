# 03: Accept, edit and reject Suggestions, and delete Authored Questions

**What to build:** The manager works through the Review list. They can edit a Suggestion's Probe and Guide, then accept it, which makes it an Authored Question, or reject it, which deletes it. An Authored Questions view lists everything accepted, grouped by Category, and lets the manager delete any of them. Deleting never affects a Kit that already uses the Question, because Kits hold their own copy of each Question's text.

This ticket fixes the Authored Questions file format that v1 will read in ticket 05. The file is owned and written only by v2 (ADR 0002).

**Blocked by:** 02

**Status:** ready-for-agent

- [x] The manager can edit a pending Suggestion's Probe and Guide, and the edit is saved
- [x] Accepting removes the Suggestion from the Review list and adds it as an Authored Question with its Category, Probe, Guide and the date it was accepted
- [x] Rejecting deletes the Suggestion permanently
- [x] An Authored Questions view lists them grouped by Category, and the manager can delete one
- [x] The Authored Questions file format is written down in the v2 docs: a versioned, stable shape that v1 can read without knowing anything else about v2
- [x] Writes use the framework's lock and atomic file replace, so parallel requests can't corrupt the Review list or Authored Questions
- [x] Editing an Authored Question after acceptance is not built
- [x] Pester tests cover edit, accept, reject, delete and persistence across a restart
- [x] v1's files remain byte-for-byte unchanged
