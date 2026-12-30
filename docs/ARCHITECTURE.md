# Architecture

## Code layout

```
lib/
  main.dart               App start: database, settings, notifications, routes from notifications
  core/
    db/database.dart      drift tables, migrations and queries (one file, generated part in database.g.dart)
    db/my_recurring.dart  The owner's starting list of recurring payments (empty in the public copy)
    sync/                 Sync schema (triggers), engine (merge) and service (HTTP client and server)
    reminders.dart        Local notifications for tasks, events and applications
    settings.dart         Settings stored in the database, plus free-form "raw" keys
    theme.dart            Colours (Palette), typography and component themes
    format.dart           Dates (DST-safe), money, repeats
    widgets.dart          Shared widgets: Section, ContentWidth, EmptyState, AppGlyph, undo snackbars
  shell/
    shell.dart            Bottom navigation (phone) or navigation rail (desktop)
    home_page.dart        Greeting and the dashboard host
    dashboard.dart        Home widgets: layout model, editing, gallery and every widget
    shortcuts.dart        App shortcut catalogue and launcher
  apps/
    registry.dart         The mini-apps on the home screen
    <app>/                One folder per mini-app (weather, calendar, todo, notes, wallet, shopping,
                          spaces, news, mail, claude)
test/                     Unit, widget and migration tests
screenshots/              Golden tests that render the README screenshots from demo data
server/                   Windows laptop setup script for sync and Proton Mail Bridge
```

## Data

All data is in one SQLite database (`hub.sqlite` in the app's documents folder), accessed through
[drift](https://drift.simonbinder.eu/). The schema version is in `AppDatabase.schemaVersion`; every
version step has a migration in `onUpgrade`, and `test/migration_test.dart` upgrades a real database from an
older version (`test/fixtures/`) to make sure updates keep data.

Main tables:

| Area | Tables |
| --- | --- |
| Notes, tasks | `notes`, `todos` |
| Calendar | `calendars`, `events` |
| Wallet | `entries`, `subscriptions`, `budgets`, `accounts`, `savings_goals`, `savings_moves`, `holdings` |
| Spaces | `spaces`, `space_items`, `work_days` |
| Other | `applications`, `shopping_items`, `cities`, `mailbox_accounts`, `settings` |

`deleted_items` holds a copy of every deleted row for 30 days. Triggers fill it (`lib/core/db/deleted_tables.dart`), so
deletes by sync and raw SQL are in it too. They name every column and are made again after each upgrade. The table is
not synced and not in backups. A test that drops a column has to drop these triggers first.

Settings that do not need their own column (home layout, news sources, shop rules, selected weather place)
are JSON strings under "raw" keys in `settings`, for example `home.layout`, `news.sources`,
`shopping.cheapest`, `weather.city`.

## Sync

Sync works without any cloud service:

1. **Triggers** (`lib/core/sync/sync_schema.dart`) add three hidden columns to every synced table:
   `gid` (a global id shared by all devices), `modified` (when a person last edited the row) and `srv`
   (when this database last changed it). Deletes leave a tombstone.
2. **The engine** (`sync_engine.dart`) sends rows changed since the last sync and applies incoming rows when
   they are newer. Foreign keys travel as gids, so ids can differ per device.
3. **The service** (`sync_service.dart`) is a small HTTP server on port 8787 on the device you choose as
   server, and a client on the others. A shared sync key authorises requests. The intended network is
   Tailscale, so nothing is exposed to the internet.

A phone finds the computer by itself (`sync_addresses.dart`): the address that worked last, then the others the computer
told about, then, on Wi-Fi, one look at the 253 neighbours on the same network. It looks by itself at most once in six
hours per network and only while Ember is in front; "Find my computer" looks when asked. Every address first proves that
it knows the sync key, and one that nobody chose also that it is the computer itself; the top of that file says why this
is safe. Android 17 needs `ACCESS_LOCAL_NETWORK` for this only from target API 37 on. Ember targets 36, so it must not ask
for it yet; raising the target means declaring it and asking before the first look.

What a phone and the computer send each other is encrypted with the sync key (`sync_seal.dart`: HKDF-SHA256 and
ChaCha20-Poly1305, new keys for every session, a request is taken once). Everything with the sync key on it goes through
`SyncService.own`; a new call to the computer has to as well. Versions up to 1.1.0 can't encrypt: the two then sync as
before and the sync page says so. After one encrypted answer a device never goes back with that key. The top of the file
says why it is safe and what it does not cover, `test/sync_seal_test.dart` attacks it.

Hearing about changes at once (`sync_live.dart`): after a sync a client keeps one `POST /wait` open, which the computer
answers as soon as it has something newer, with yes or no only. The rows still travel through /sync, and the two-minute
timer stays, so nothing depends on it. Bodies of /sync are compressed (`sync_zip.dart`) once the other side has said it
can read that. Versions up to 1.2 do neither and sync as before.

Rows that every install creates (the starter calendars, spaces and bank cards) get fixed gids so two
devices merge them instead of duplicating.

Two devices can also make the same row on their own, such as a recurring payment both booked. `syncUniqueKeys` says what
makes such rows the same; the engine joins them under the lowest of the two gids and keeps the newest edit.

## Apps Ember makes

`lib/apps/made` and `assets/made`. An app is one HTML page in the `made_apps` table, with its earlier pages in
`made_versions` and what it saved in `made_data` (one row per key, so two devices can add records at the same time). All
three sync.

- `made_builder.dart` asks the model (`made_prompt.dart`), reads the answer (a whole page, or search-and-replace
  edits), tries it with `MadeRunner.tryOut`, sends problems back up to twice, and saves it.
- `made_runner.dart` is the only file that touches the web view. The page runs in a sandboxed frame without an origin,
  inside `host.html`, whose policy blocks every network request. `runtime.js` gives the page its `ember` object and
  `kit.css` its looks.
- `made_bridge.dart` answers the page's calls and holds every check. Anything new a page may do is added there, in
  `runtime.js` and in the prompt.
- A web view takes a good part of a second to start, so on phones `made_runner.dart` keeps one empty page ready while
  Ember is in front. The next app that opens takes it over and loads while its card is still growing.
- `made_background.dart` and `MadeBuildService.kt` keep Ember awake on Android while something is being built, and only
  then.
- `made_card.dart` is what an app shows on its card (`ember.card` in `runtime.js`), cut to size and drawn by Ember itself.
- `made_refresh.dart` runs an app's own update out of sight while Ember is open.

`flutter test tool/made/build_live.dart --dart-define=OUT=folder` builds a few apps with your Claude plan and tries them
in a headless browser: use it after changing the prompt.

## Motion

`lib/core/motion.dart` has the one set of timings and curves. Motion answers a tap or shows where something went; screens
that open often get no entrance. `openFromCard` grows a page out of the card that was tapped and follows Android's swipe
back. Every movement has a version without it for people who turned animations off.

The database treats two live queries with the same text as one, whatever tables they say they read. Give a
`customSelect(..., readsFrom: ...)` that only listens its own text.

## Notifications

`lib/core/reminders.dart` schedules local notifications with `flutter_local_notifications`:

- Task reminders with **Done** and **Snooze** actions, exact alarms where allowed.
- Event reminders, including repeats (only the next occurrences are scheduled, and the schedule is rebuilt
  when data changes).

Tapping a notification opens the right page.

## Home dashboard

`lib/shell/dashboard.dart` stores the layout as a list of `DashItem`s (type, size, shape, style, colour, and
for shortcuts, the chosen apps). Sizes map to spans of a 2-column grid on phones and a 6-column grid on wide
screens. `DashFrame` applies shape, style and colour by overriding the card theme for the widget inside it,
so existing cards pick up the look without knowing about the dashboard.

## External services

All are free and need no account unless noted. See [PRIVACY.md](PRIVACY.md) for what is sent.

| Service | Used for |
| --- | --- |
| Buienradar | Rain in the next two hours |
| Open-Meteo | Forecast and place search |
| Google Weather (optional, your key) | Forecast |
| BigDataCloud | Place name for "use my location" |
| Crossref | Details of a research paper by its DOI, when asked |
| Yahoo Finance chart API | Investment prices and exchange rates |
| Public RSS feeds | News |
| Microsoft identity platform | Outlook sign-in |
| Claude app / claude.ai | Opening Claude with a prompt (no API) |
