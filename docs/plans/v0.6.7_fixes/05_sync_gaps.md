# 05 - Sync gaps (`SYNC-01..04`, P1, #20)

| ID | Item | Plan |
|---|---|---|
| SYNC-01 | Host changing Seasonal Aesthetic not applied on Guest (Guest -> Host works) | Find host send hook (maybe echo-suppressed or missing); Tier-1 wire test; live plan per hook |
| SYNC-02 | Career guest education + education boards not updating until teleport | Refresh on career progress / board update; check `pz2coop.careersync.lua` |
| SYNC-03 | Opening Research kicked guest to main menu (not reproducible) | Breadcrumb log only; park until it repeats |
| SYNC-04 | Money off $0.01 after a build | Confirm drift source in `build/reports/20/diag.log`; round ledger to integer cents if float |
Each item is its own commit. Career-only: use the Career plans, not the flat zoo.
