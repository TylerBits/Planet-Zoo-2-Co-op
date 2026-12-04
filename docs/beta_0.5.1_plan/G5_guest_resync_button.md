# G5 Guest Resync button (GOAL)
Files: `src/ovl_ui/CoopMenu.js`, `pz2coop.ui.lua`, `pz2coop.bridge.lua`, `managers.pz2coopmanager.lua`. Reuse the join-time snapshot sender. Do before C5 speed multiplier work.

/goal Add a Resync button to the guest co-op menu that requests a full snapshot (build, vehicles incl. speed multiplier, time, ledger) from the host, throttled to once per 5 s. Done when `node tools/test_ui_js.mjs` passes with a new button test, a new autotest check shows guest state reconverging after forced drift, and the offline suite is green.
