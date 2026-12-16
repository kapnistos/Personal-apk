# Ember: notes for Claude Code

Ember (called Hub until December 2026) is Georgios's personal "super app" in the spirit of WeChat: one Flutter
app for Android, Windows and iPhone with weather, calendar, lists (to-do, notes, shopping), wallet and finance hub,
mail, news, spaces (University, Lab research, Job), research organizer, clock, convert, AirPods control and an AI
chat/agent. This repo (`kapnistos/Personal-apk`, public) is the only maintained repo.

More detail lives in `docs/handoff/`: [project history](docs/handoff/HISTORY.md),
[open work](docs/handoff/OPEN-WORK.md), [technical notes](docs/handoff/NOTES.md) and
[how this handoff works](docs/handoff/README.md). Private notes (devices, paths, addresses) are NOT in this repo;
if `../CLAUDE.local.md` exists (unzipped from the private bundle into the parent folder) Claude Code loads it
automatically.

## Who you are working with

- Georgios does not write code. Claude writes, tests, commits, pushes and releases everything. Explain results in
  plain language, no jargon, short.
- Keep building on your own once a task is clear; don't ask for check-ins on small steps. Ask before anything that
  can't be undone (merging to `main`, which ships a release; touching data on his phone or PC).
- Merging a PR to `main` needs his own OK in the chat, not just green CI.
- Sometimes he wants to install builds himself: when he says so, tell him the build is ready instead of
  installing it.

## Hard rules

1. **Never lose sync or bank connections on his phone or laptop.** Never change the database schema, sync code or
   secret storage in a way that drops the phone-laptop link, Enable Banking / Trading 212 keys or data. Schema
   changes only add tables/columns, with a migration in `onUpgrade` and a test in `test/migration_test.dart`.
   Back up his data (Settings > Import and export, or the DB file) before installing a build with a new schema;
   update laptop and phone together (an old build can't open a newer schema).
2. **No personal data in this public repo**: no real names of contacts, addresses, IPs, bank details, salaries,
   PC paths, research data or keys. Demo data and screenshots use made-up data (demo name "Alex").
3. **Never commit secrets**: keystores, `*.jks`, passwords, API keys, sync keys. Signing uses GitHub secrets.
4. **Research data**: never open, read, list, upload or summarise his real research test data (Research Tests
   folders, research folders on his PC, the app's IndexedDB/backups). Use sample data only. Papers are the only
   exception.
5. **Pull first**: Hector (GitHub `hectoragofi`) also contributes, and Georgios pushes to `main` himself. Always
   `git pull` / fetch before new work and merge their changes; Hector's PRs come from his fork
   (`git fetch origin pull/N/head`).
6. The subscription path for AI (hand-off to the Claude app, or `claude -p` with his own Claude plan) must always
   stay available next to own API keys.

## Design rules

- Must not look AI-made. Calm, hand-crafted, flat, no shadows, hairline cards. Revolut-style for money screens.
- Colours: warm paper `#faf9f5`, ink `#29261b`, terracotta `#c96442`, dark `#262624`. Fonts: Inter for UI and
  headings (`display` const in `lib/core/theme.dart`); Source Serif 4 was dropped for headings in Dec 2026.
- User-facing name is **Ember**: use `appName` from `lib/core/brand.dart`. Deliberately still "hub" internally
  (do not rename): app id `app.hub.personal`, Dart package `hub`, DB file `hub.sqlite`, backup marker
  `'app':'Hub'`, sync handshake `"hub"`, Windows CompanyName/ProductName (data folder), notification AUMID
  `Hub.App`, safety copies `hub-*`.
- No per-app "ask the AI" buttons (he removed them); he talks to the AI only from the main chat.
- Side menu (`shell.menu`) and bottom bar (`shell.tabs`) are chosen independently; one never changes the other.
- Muse-style redesign ideas: inspiration only, no Muse name/logo/mascot copying.

## Build, test, release

- Flutter 3.47.9 (pinned in `.github/workflows/build.yml`). See [docs/BUILDING.md](docs/BUILDING.md).
- `flutter pub get`, `dart run build_runner build -d` after editing `lib/core/db/database.dart`,
  `flutter analyze`, `flutter test` (full suite ~11 min, ~1000 tests: run it in the background and re-run only
  failing tests while fixing). Screenshots: `flutter test screenshots --update-goldens`.
- Format only the files you touched: `dart format -l 120 <files>`.
- Flutter may not be installed on his PC. If it isn't, either install it (ask first) or rely on CI: push a
  branch, open a PR, and the `build.yml` checks run analyze + tests.
- **Release** = push/merge to `main`. CI builds `Ember.apk` (signed with the permanent key from repo secrets),
  `Ember-windows.zip` and unsigned `Ember.ipa`, moves the `latest` tag to the commit and replaces the files on
  the [latest release](https://github.com/kapnistos/Personal-apk/releases/tag/latest). The release job runs on
  push events only (not `workflow_dispatch`). `keep-key.yml` keeps the cached fallback key alive.
- Work on a branch and open a PR; merge only with his OK.

## Code map (short)

- `lib/main.dart` start-up; `lib/shell/` navigation, Home (chat-first), side menu, settings, search.
- `lib/apps/<app>/` one folder per mini-app; `lib/apps/registry.dart` lists them.
- `lib/core/db/` drift database (`database.dart`, schema 15), finance tables, research tables.
- `lib/core/sync/` sync schema (triggers: gid/modified/srv), engine (LWW merge), HTTP server/client (port 8787).
- `lib/core/finance/` Enable Banking, Trading 212, FX, categorize, transfers, forecast, MCP server.
- `lib/core/backup.dart` import/export, merge by gid, safety copies; `backup_crypto.dart`, `drive_backup.dart`.
- `server/` laptop setup (`setup-server.ps1`) and `server/agent` (Hector's Mastra agent, port 8791 behind `/agent`).
- Docs: [ARCHITECTURE](docs/ARCHITECTURE.md), [FEATURES](docs/FEATURES.md), [FINANCE](docs/FINANCE.md),
  [SELF_HOSTING](docs/SELF_HOSTING.md), [PRIVACY](docs/PRIVACY.md), [ROADMAP](docs/ROADMAP.md),
  [CHANGELOG](CHANGELOG.md). Update FEATURES/CHANGELOG when adding features.

## Gotchas

- Dates: use `addDays`, `daysBetween`, `dateOnly` from `core/format.dart`, never `Duration(days: n)` (DST).
- Use `WatchBuilder` instead of `StreamBuilder(stream: db.watchX())` in build methods.
- UI-memory settings must use `setRaw(..., quiet: true)`; a loud write redraws the whole app.
- Widget tests: inside `t.runAsync`, a drift write that notifies streams makes the next write hang. Use raw
  `customStatement` and one `notifyUpdates` at the end.
- Imports never overwrite device settings (`sync*`, `shell.*`, `look.*`, `clock.*`, `lock.*`, `themeMode`).
- Every bug fix gets a test that fails without the fix.
