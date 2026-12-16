# Open work

State on 2026-12-13. `main` was last changed by Georgios on 2026-12-11 (encrypted and Google Drive backups,
voice messages). No PRs were open. Check `git log` and the latest release before starting.

## Verify first

- The last release on `main` (2026-12-11) has not been checked by Claude since the handoff. Run analyze and the
  full test suite once, and look at the `latest` release workflow run.
- Before installing any build on his phone/PC: back up, check the schema version (15 on 2026-12-16: notes got
  an `archived` column), update both devices together. A schema-14 build can't open a schema-15 database.

## Known gaps

- **Sync address changes with the Wi-Fi network.** The phone syncs to the PC's local address, which differs at
  home and on campus. Tailscale (or another fixed address) on both devices would fix it. Not set up yet.
- **Enable Banking consent** lasts about 180 days per bank; the app shows a reconnect banner. Bank keys live only
  on the PC (Windows Credential Manager) and are never synced.
- **Laptop Mastra agent** (`server/agent`) needs updating on the PC for the timer/alarm/reminder actions.
- **AirPods**: Android only. Not done: hearing aid, transparency customisation, head gestures, spatial audio,
  heart rate, volume ducking, Windows battery over BLE.
- **Wallet**: the In/Out card counts future-dated entries. Agent Undo only lasts the session.
- **Finance defaults** used where he did not answer: full transaction sync to the phone, manual balances for
  non-PSD2 accounts, bank data from link date, budget alerts at 80/100 %, 6-hourly laptop sync.

## Unfinished branch: finance part 3 (private bundle)

`ember-private/finance/part3-wip.bundle` holds branch `finance-part3` (2026-12-08), an earlier parallel version
of finance phases 4-8. Most of it was superseded by PR 12 on `main`. Files that only exist on that branch:
`lib/apps/wallet/rules_page.dart` (category rules), `lib/core/finance/analysis.dart`,
`lib/core/finance/recurring.dart`, `lib/mcp/*` (stand-alone MCP server), `docs/MCP.md` and tests
(`analysis_test`, `mcp_test`, `transfers_test`). To look at it:

```sh
git fetch ../ember-private/finance/part3-wip.bundle finance-part3:wip/finance-part3
git diff main...wip/finance-part3 --stat
```

Port pieces into a new branch only if they add something `main` lacks; don't merge the branch as a whole.

## Product roadmap

See [docs/ROADMAP.md](../ROADMAP.md): drafts in all editors, one error banner style, pull to refresh, notes
archive, Android home screen widgets, share sheet, accessibility pass, faster start-up.

## Decisions not to revisit unless he asks

- Space cover pages / grouped approval panel (PR 19) were dropped.
- Per-app "ask the AI" buttons were removed on purpose.
- The private repo `Private--app` is not maintained; work only here.
