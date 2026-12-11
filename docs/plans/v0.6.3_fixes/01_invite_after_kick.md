# 01 — Invite button after a kick (`UI-04`)

**Symptom:** After the Host kicks a friend, the Steam Invite option does not come back.
**Note:** the v0.6.3 release does **not** contain the `UI-04` fix. Fix `d671a39` (after the release) clears `tInvited` / `invitedNow` once the invited player joins, so the button returns after they leave. That fix is offline-tested only, and the kick path has no test.
**Evidence:** host log `steam: event {"event":"peer_disconnected",...,"reason":"kicked"}`, then no invite state change.
**Code anchors:** `src/ovl_ui/CoopMenu.js` (grep `invitedNow`), `src/ovl_mod/pz2coop.bridge.lua` (grep `tInvited`). Kick and ban flow: grep `kicked` in both files.
**Tier-1 test first:** `tools/test_ui_js.mjs` case: invite, then join, then kick. The Invite button is shown for that friend. Ban: the Invite button stays hidden while the friend is banned.
**Fix direction:** if the test fails, clear the invite state on `peer_disconnected` for any reason except a ban.
**Live plans:** UI JS is offline-sufficient (rule 10); the real kick + invite needs 2-PC.
**Done:** test green; `UI-04` stays in `PENDING_2PC.md` with "kick path tested offline".
