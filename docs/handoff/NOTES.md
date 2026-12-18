# Technical notes per area

Converted from the Claude project's memory (public-safe parts only).

## Sync and data safety

- Sync without cloud: triggers add `gid`/`modified`/`srv` to synced tables, tombstones for deletes, LWW engine,
  HTTP server on the laptop (port 8787). One device is Server (the PC), the phone is Client.
- Import "Merge" = `mergeBackup()` in `lib/core/backup.dart`: matches by gid via `SyncEngine.apply` (role
  temporarily `import` so rows sync onward). The old "Add to" mode overwrote by local id and lost data (fixed).
- `safetyBackup()` writes `hub-DATE-{merge|replace|first-sync}-HHMMSS.json` before merges, replaces and first sync.
- Device-only settings are never overwritten by imports (`backup.dart` `deviceSetting()`), sync keys never imported;
  `settings.reload()` after import.
- The Windows app hides in the tray and ignores a normal close: back up the DB before force-closing it, and start
  it detached.
- `SyncService.failures` shows a dot on the Home avatar after 3 failed syncs.

## Finance hub

- Enable Banking (PSD2) in restricted mode, free for own non-commercial use, accounts linked in its Control Panel.
  App key = RSA PEM + Application ID, RS256 JWT (`kid`=app id, `iss` enablebanking.com, `aud`
  api.enablebanking.com, max 24 h). Redirect: `https://kapnistos.github.io/Personal-apk/eb-callback`
  (GitHub Pages bounce in `docs/eb-callback.html` to the `ember://` link on Android) and
  `https://localhost:8789/eb-callback` on Windows. Patterns ported from noskillish/bankmcp (MIT, credited).
- Trading 212: read-only API key:secret, Invest + Stocks ISA; rate limits (summary 1/5 s, positions 1/s,
  history 20/min, pages of 50).
- Secrets only on the finance sync device (Windows Credential Manager / secure storage), never synced.
- Own-account transfers are left out of totals (`lib/core/finance/own_transfers.dart`, `entries.transfer_mark`,
  setting `money.ownTransfers`, Wallet > ... > Transfers between my accounts).
- Hide amounts = global `hideMoneyAmounts` in `format.dart`; chart formatters must check it.
- See [docs/FINANCE.md](../FINANCE.md).

## Research

- Research Organizer (private repo `research-organizer-app`, a web app + Android WebView + Electron) was ported
  into `lib/apps/research/`, tables in `lib/core/db/research_tables.dart` (`research_items` with gid `ro-<id>`).
  Migration from the old app = its Export, then Ember Import. Files sync via `/files` endpoints
  (`research_file_sync.dart`), stored under `appDocs/research_files`.
- The old app's built-in research defaults are personal and must never be copied into this repo. Tests use the
  made-up fixture `test/fixtures/ro_sample_locked.json`.

## Shell, menu and AI

- Side menu = raw key `shell.menu` (`lib/shell/menu_layout.dart`), bottom bar = `shell.tabs`; one editor
  `lib/shell/menu_editor_page.dart`. Long-press in the drawer is for chat actions (pin/rename/copy/export/delete).
- AI on/off = raw key `ai.enabled`. Agent activity log `ai.activity`, blocked areas `ai.blocked`.
- Reminders from chat: "remind me in X" = timer, "remind me at T" = task with reminder, "wake me" = alarm; never
  an event.
- Hector's Mastra agent: `server/agent`, served behind `/agent` on the sync server (127.0.0.1:8791); demo DB only
  with `EMBER_DEMO` / `-Pdemo`.
- Glass bars: `lib/core/glass.dart`; Ember sheet from the mascot: `lib/shell/ember_sheet.dart`.
- Voice (`lib/apps/ai/voice_service.dart`, Kotlin `VoicePlugin`, channel `app.hub.personal/voice`): Android's
  recognizer listens in rounds and ends by itself (errors 5, 6, 7, 8, 11 = round ended). The chat keeps each
  round's words and starts the next while the mic is held or locked; only other errors are shown. Callbacks
  from a replaced recognizer are dropped natively. The voice clock ticks `_voiceLine`, not `setState`.
- Chat sending: "No connection" (`AiClient.noConnection`) starts a quiet wait (`AiClient.canReach` DNS check after
  5/15/30/60 s and on resume) that resends the question; the check count carries across automatic resends.
  The tab's chat keeps unsent text in `draft.chat`.
- Share to Ember: Kotlin `ShareReceiverActivity` (translucent trampoline, own task affinity) hands SEND text to
  `MainActivity` so a share never starts a second engine on the same database; `ShareInPlugin` +
  `lib/shell/share_in.dart` (channel `app.hub.personal/share`, `takeShared`).
- Today widget: `lib/shell/today_widget.dart` works out the lines; Kotlin `WidgetPlugin` stores them in
  SharedPreferences `ember_widget` and `TodayWidgetProvider` draws them (rows open `event`/`wallet`/`todo` through
  `Reminders.instance.onOpen`). With the app lock on it shows nothing personal; hidden amounts stay hidden.

## Other apps

- Clock (`lib/apps/clock`): alarms per device (`clock.alarms`), insistent alarm channel, snooze 9 min.
- Convert (`lib/apps/convert`): ECB rates.
- AirPods (`lib/apps/airpods`, Kotlin `AirPodsLink/AirPodsPlugin/AirPodsService`, channels `ember/airpods`):
  own code written from the LibrePods protocol docs, no GPL code copied. Only one app can hold the channel.
- App lock: `lib/core/lock/` (`AppLock.instance`, `confirmOwner(context)`), PIN hashed per device, not synced.
- Diagnostics are local only (`lib/core/diagnostics.dart`); no third-party analytics by design.
- Icons: `assets/icon`, regenerate with `dart run flutter_launcher_icons`.

## Build environment gotchas

- In cloud containers Flutter had to be downloaded from storage.googleapis.com (flutter_linux_3.47.9-stable).
- Buienradar, Enable Banking, Trading 212 and ECB were unreachable from the cloud containers, so those parts were
  tested with sample data only. On his PC they are reachable.
- CI cancels older runs on a new push. Never commit a keystore.
- CI runs `flutter analyze` with warnings fatal (an unused import in a test fails the build): analyze after the
  last edit, tests included.
- Every PR adds its CHANGELOG section under the same heading, so parallel PRs conflict there after each merge:
  merge `main` into the next branch and keep both sections.
