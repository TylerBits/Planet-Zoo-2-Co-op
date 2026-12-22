# PZ2-Coop report receiver (Cloudflare Worker)

Receives in-game issue reports from `version.dll` (`src/proxy_dll/bug_report.cpp`) and forwards them:

- **Private Discord channel** (webhook): description, mod info, scrubbed logs and the chosen screenshots.
  A "What the logs show" section comes from fixed rules in `log_findings.js` (no AI): a "Likely cause" line first,
  then the known-crash match, signature, hardware and last actions. A "Seen before" field counts the same crash
  site and other crash reports within 20 s (KV `sig:` / `moment:` keys), and a "Triage (machine-readable)" JSON block
  carries signature, build, fault, in-flight work, room hash and UTC time.
  Known crashes live in `crash_symbols.js`, keyed by game build stamp then function start (a game patch moves
  offsets, so an unknown build is flagged). Fill it with `python tools/crash_triage.py --seed`; mark a fix with
  `status: 'fixed', fixedIn: '0.6.9'` and a later report shows REGRESSION. `KNOWN_CRASHES` stays only as the fallback
  for logs from mods older than 0.6.9, which carry no build stamp. Deploy after editing either.
- **Public GitHub issue** on `TylerBits/Planet-Zoo-2-Co-op`: title, category, description, mod info only.
  Logs and screenshots never go public.

## Deploy (once)

```sh
cd tools/report_worker
npx wrangler login
npx wrangler secret put GITHUB_TOKEN      # fine-grained PAT: this repo only, Issues: read/write
npx wrangler secret put DISCORD_WEBHOOK   # webhook URL of a private #bug-reports channel
npx wrangler deploy
```

Optional rate limit (5 reports per hour per IP): create a KV namespace and fill in `wrangler.toml`.

Then set `kReportHost` in `src/proxy_dll/bug_report.hpp` to the deployed host
(e.g. `pz2coop-reports.<account>.workers.dev`) and rebuild the DLL.

Labels used: `in-game-report` plus one of `bug`, `crash`, `enhancement`, `desync`, `feedback`, `question`
(GitHub creates missing ones on first use).

## Status sync

Each Discord post links to its GitHub issue, and `sync.js` keeps their status in step every 2 minutes:
Open, In Progress (label `in-progress`), Fixed (closed as completed), Won't Fix (not planned), Duplicate.
Deleting a post deletes its issue and the other way round (permanent; if the GitHub token may not delete,
the issue is closed as not planned). It needs one more secret, the bot token of a bot with Manage Threads in the reports forum:

```sh
npx wrangler secret put DISCORD_BOT_TOKEN
```

## Test

`node tools/report_worker/test.mjs` (mocked fetch, no network; part of `tools/run_all_tests.py`).
