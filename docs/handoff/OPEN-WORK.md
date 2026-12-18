# Open work

State on 2026-12-18. `main` was last changed by Claude (PRs 54-60, see HISTORY), all merged with his OK. Check
`git log` and the latest release before starting.

## Verify first

- The December 17-18 changes were tested with widget tests and CI builds only, not on his phone: voice rounds,
  Share to Ember (pick Ember in another app's share menu) and the Today widget (and tapping its rows) are the
  ones to try on a real device first.
- Before installing any build on his phone/PC: back up, check the schema version (14 on 2026-12-10), update both
  devices together.

## Known gaps

- **Sync address changes with the Wi-Fi network.** The phone syncs to the PC's local address, which differs at
  home and on campus. Tailscale (or another fixed address) on both devices would fix it. Not set up yet.
- **Enable Banking consent** lasts about 180 days per bank; the app shows a reconnect banner. Bank keys live only
  on the PC (Windows Credential Manager) and are never synced.
- **Laptop Mastra agent** (`server/agent`) needs updating on the PC for the timer/alarm/reminder actions.
- **AirPods**: Android only. Not done: hearing aid, transparency customisation, head gestures, spatial audio,
  heart rate, volume ducking, Windows battery over BLE.
- **Wallet**: agent Undo only lasts the session. (The In/Out card already leaves out future-dated entries.)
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

See [docs/ROADMAP.md](../ROADMAP.md). Several of its items turned out to be done already when checked (drafts in
the event and space editors, one error banner, pull to refresh, search opening an event's day): check the code
before starting one. Open: notes checklist reordering and archive, more widgets, sharing images and files, chart
labels for screen readers, faster start-up.

## Decisions not to revisit unless he asks

- Space cover pages / grouped approval panel (PR 19) were dropped.
- Per-app "ask the AI" buttons were removed on purpose.
- The private repo `Private--app` is not maintained; work only here.
