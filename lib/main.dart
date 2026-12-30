import 'dart:async';
import 'dart:io' show HttpOverrides;

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

import 'core/done_typing.dart';
import 'core/brand.dart';
import 'apps/calendar/feed_sync.dart';
import 'apps/calendar/phone_calendars.dart';
import 'core/automations.dart';
import 'core/backup.dart';
import 'core/daily.dart';
import 'core/desk_window.dart';
import 'core/hide_in_recents.dart';
import 'core/drive_backup.dart';
import 'core/first_start.dart';
import 'core/db/database.dart';
import 'core/db/demo_seed.dart';
import 'core/diagnostics.dart';
import 'core/finance/bank_link.dart';
import 'core/lock/app_lock.dart';
import 'core/lock/lock_screen.dart';
import 'core/finance/currency_change.dart';
import 'core/finance/finance_sync.dart';
import 'core/kept_files.dart';
import 'core/recently_deleted.dart';
import 'core/reminders.dart';
import 'core/last_place.dart';
import 'core/licences.dart';
import 'core/plain_http.dart';
import 'core/launch_actions.dart';
import 'core/settings.dart';
import 'core/startup.dart';
import 'core/sync/sync_service.dart';
import 'core/edition.dart';
import 'core/escape_to_close.dart';
import 'core/theme.dart';
import 'apps/todo/snooze_sheet.dart';
import 'apps/made/made_background.dart';
import 'apps/made/made_builder.dart';
import 'apps/made/made_page.dart';
import 'apps/made/made_refresh.dart';
import 'shell/app_keys.dart';
import 'shell/background_sync.dart';
import 'shell/first_start_page.dart';
import 'shell/open_payload.dart';
import 'apps/ai/talk_over.dart';
import 'shell/quick_capture.dart';
import 'shell/share_in.dart';
import 'shell/shell.dart';
import 'shell/today_widget.dart';
import 'shell/tour_page.dart';

import 'package:hub/core/snack.dart';

/// [args] holds "over" when Android starts Ember for the talk panel over another app.
Future<void> main([List<String> args = const []]) async {
  final launch = Stopwatch()..start();
  WidgetsFlutterBinding.ensureInitialized();
  talkOver.value = args.contains('over');
  // First, as connections that are already open would not follow it.
  HttpOverrides.global = PlainHttp();
  // Errors go to Ember's own log; the phone's log is not the place for what was in them.
  if (kReleaseMode) debugPrint = (_, {wrapWidth}) {};
  addFontLicences();
  // The private error log catches errors first, so a problem while starting is caught too.
  final diag = Diagnostics.instance..install();
  // A background sync that happens to run closes the database first (Android; at once when there is none).
  await BackgroundSync.claim();
  // The demo build opens on a made-up life the first time; a real build does nothing here.
  await seedDemoDatabase().catchError((Object e, StackTrace s) => diag.record(e, s, where: 'demo'));
  // Snapshot the database right before any schema migration alters tables.
  AppDatabase.onBeforeUpgrade = (db, from, to) async {
    await safetyBackup(db, 'upgrade-v$from-to-v$to');
  };
  final db = AppDatabase();
  final settings = AppSettings(db);
  // Everything the first frame needs reads at the same time: the error log (a small file), the settings (the
  // theme depends on them), the lock (so a locked app never shows its content) and, in the public build, whether
  // imported data has internships. The database opens while the log is read.
  await Future.wait([
    diag.load(),
    settings.load(),
    AppLock.instance.load().catchError((Object e, s) => diag.record(e, s, where: 'lock')),
    if (!personalEdition) checkImportedApps(db).catchError((_) {}),
  ]);
  // Someone who never opened Ember before starts with a few questions; nobody else ever sees them.
  final firstStart = await needsFirstStart(db, settings);
  DeskWindow.instance.follow(settings);
  DeskWindow.instance.onAction = (id) {
    final action = switch (id) {
      'task' => LaunchAction.newTask,
      'note' => LaunchAction.newNote,
      'expense' => LaunchAction.addExpense,
      _ => null,
    };
    if (action == null) return;
    unawaited(
      untilUnlocked(AppLock.instance).then((_) async {
        final ctx = navigatorKey.currentContext;
        if (ctx != null && ctx.mounted) await openLaunchAction(ctx, action);
      }),
    );
  };
  hideInRecents(AppLock.instance);
  // Listens from now on, so opening Ember itself is heard at once when only the talk panel was started.
  final quick = platformLaunchActionSource();
  // Money moved between own accounts is found by looking through every transaction. That starts with the first total
  // that is shown, or else with the housekeeping.
  settings.watchOwnTransfersWhenAsked();
  runApp(HubApp(db: db, settings: settings, firstStart: firstStart, tour: needsTour(settings)));
  // How long until something is on screen, for Settings → About → Usage and errors.
  final firstFrame = WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  unawaited(firstFrame.then((_) => diag.startedIn(launch.elapsed)));
  // The rest waits until Home is on screen. If no frame comes (the app was started out of sight), it goes ahead
  // after a few seconds so reminders and sync still run.
  unawaited(
    Future.any([firstFrame, Future<void>.delayed(const Duration(seconds: 3))])
        // Over another app the chat goes first: the rest waits a little, or until Ember itself is opened.
        .then((_) => talkOver.value ? untilOpened(talkOver) : null)
        .then((_) => _startBackground(db, settings, quick)),
  );
}

/// What Android runs a few times a day while Ember is closed, in a Flutter without a screen (BackgroundSync.kt).
@pragma('vm:entry-point')
Future<void> backgroundSync() => BackgroundSync.runClosed();

/// Once a day: a backup, and clearing out what was deleted long ago.
Future<void> _daily(AppDatabase db, AppSettings settings) async {
  // A copy of everything, once a day, kept for two weeks (Settings → Backup and export),
  // verified with a dry-run restore and optionally uploaded to Google Drive.
  if (settings.raw('auto.backup') != 'off') {
    unawaited(
      autoBackup(
        db,
        settings: settings,
      ).then((_) => DriveBackupService.instance.syncDailyIfNeeded(db, settings)).catchError((_) => null),
    );
  } else {
    unawaited(DriveBackupService.instance.syncDailyIfNeeded(db, settings).catchError((_) => null));
  }
  // What was deleted more than 30 days ago goes for good.
  unawaited(KeptFiles.forgetting(db, db.forgetOldDeleted).then((_) {}, onError: (_) {}));
}

/// Housekeeping that nobody is waiting for: the daily backup, feeds, phone calendars and made apps.
Future<void> _startHeavy(AppDatabase db, AppSettings settings, Daily daily) async {
  // Unless a total was shown before this, which starts it too.
  settings.watchOwnTransfers();
  unawaited(daily.start());
  unawaited(KeptFiles.rescue(db).then((_) {}, onError: (_) {}));
  unawaited(FeedSync.instance.syncStale(db));
  Timer.periodic(const Duration(minutes: 30), (_) => FeedSync.instance.syncStale(db));
  if (const PhoneCalendarStore().here) {
    PhoneCalendars.instance = PhoneCalendars(db)..start();
  }
  // Apps Ember made that show outside information.
  MadeRefresh(db, settings).start();
  MadeBuilds.instance.onDone = announceMadeBuild;
  MadeBackground.follow(MadeBuilds.instance);
  unawaited(MadeBuilds.instance.resume(db, settings));
}

/// Banks and the broker, on the device that holds their keys.
void _startBanks(AppDatabase db) {
  FinanceSync.start(db);
  // A bank consent coming back from the browser (ember://eb-callback?code=...).
  try {
    AppLinks().uriLinkStream.listen((uri) => finishBankLink(db, uri));
    BankLinker.lastResult.addListener(() {
      final msg = BankLinker.lastResult.value;
      final ctx = navigatorKey.currentContext;
      if (msg != null && ctx != null) {
        ScaffoldMessenger.maybeOf(ctx)?.showOnly(SnackBar(persist: false, content: Text(msg)));
      }
    });
  } catch (_) {}
}

/// Work that should not delay the first frame: it starts once the first frame is drawn.
Future<void> _startBackground(AppDatabase db, AppSettings settings, LaunchActionSource quick) async {
  // One step that fails (a database another program holds for a moment) must not take the later ones with it.
  Future<void> step(FutureOr<void> Function() run) =>
      attempt(run, onError: (e, s) => Diagnostics.instance.record(e, s, where: 'startup'));
  // Amounts that came in while the wallet was in another currency. Nothing for a wallet in euro.
  unawaited(step(() => WalletCurrency(db).settle()));
  // Reading the time zone table takes tens of milliseconds; only reminders and calendar feeds need it.
  tzdata.initializeTimeZones();
  await step(settings.startSync);
  final sync = SyncService.instance;
  final daily = Daily(() => _daily(db, settings));
  final booking = Daily(
    () => bookDue(
      db,
      follows: settings.syncMode == 'client',
      settled: () {
        unawaited(sync.syncNow()); // Does nothing when one runs, as at the start.
        return sync.settled();
      },
    ),
  );
  var housekeeping = false;
  // Days pass while the app sits in the background, so the reminder schedule is
  // checked again too; it skips the work when nothing changed.
  AppLifecycleListener(
    onResume: () {
      sync.syncNow();
      // Not before the housekeeping of the start itself, which waits for Home.
      if (housekeeping) unawaited(daily.check());
      unawaited(booking.check().catchError((_) {}));
      if (hasBankLinks) unawaited(FinanceSync(db).runIfDue(FinanceSync.onOpenAfter));
      Reminders.instance.resync(db);
      unawaited(PhoneCalendars.instance?.sync());
    },
    // Writes the usage counts and error log before the phone may close the app, and rebuilds the schedule
    // so the morning brief carries the latest weather and money figures.
    onPause: () {
      final tab = Shell.openTab;
      if (tab != null) unawaited(saveLastTab(settings, tabSpec(tab).id));
      Diagnostics.instance.flush();
      Reminders.instance.resync(db);
    },
  );
  // A device that follows the computer waits for its first sync, so nothing else waits with it.
  final booked = step(booking.start);
  settings.syncMode == 'client' ? unawaited(booked) : await booked;
  if (hasBankLinks) await step(() => _startBanks(db));
  // Text or a link shared from another app ("Share" → Ember): offer to keep it as a note or task.
  ShareIn.start((shared) async {
    await pagesReady();
    final ctx = navigatorKey.currentState?.overlay?.context;
    if (ctx != null && ctx.mounted) unawaited(showSharedSheet(ctx, shared));
  });
  // Long-press shortcuts on the Ember icon and the Quick Settings tile (Android): New task, New note, Add expense,
  // after the app lock.
  unawaited(
    LaunchActions(
      source: quick,
      open: (action) async {
        await pagesReady();
        final ctx = navigatorKey.currentContext;
        if (ctx != null && ctx.mounted) await openLaunchAction(ctx, action);
      },
    ).start().catchError((Object e, StackTrace s) => Diagnostics.instance.record(e, s, where: 'quick')),
  );
  // The heavy, non-urgent work waits a moment more, so Home can load its own data first (see startup.dart).
  unawaited(
    afterGrace(() {
      housekeeping = true;
      return _startHeavy(db, settings, daily);
    }, onError: (e, s) => Diagnostics.instance.record(e, s, where: 'startup')),
  );
  Reminders.instance.onOpen = (payload) async {
    unawaited(DeskWindow.instance.show());
    await pagesReady();
    final nav = navigatorKey.currentState;
    if (nav == null) return;
    // "Later" on a task's notification.
    if (payload.startsWith('snooze:')) {
      final ctx = nav.overlay?.context, id = int.tryParse(payload.substring(7));
      if (ctx != null && ctx.mounted && id != null) unawaited(showSnoozeSheet(ctx, db, id));
      return;
    }
    unawaited(openPayload(nav, db, payload));
  };
  // A tapped row on the home screen widget opens its page, the way a tapped notification does.
  // A task ticked off there is done here too, now or when Ember is next opened.
  bool locked() => AppLock.instance.enabled;
  Future<void> takeTicks() async {
    // A snooze changes no table that is watched below.
    if (await TodayWidget.takeTicks(db, settings, locked: locked)) await Reminders.instance.resync(db);
  }

  TodayWidget.listenOpen(
    (page) => Reminders.instance.onOpen?.call(page),
    onTick: takeTicks,
    // Another time zone, or the clock was set back: what rings when is another moment now.
    onClock: () => unawaited(Reminders.instance.resync(db)),
  );
  await takeTicks();
  await step(() => Reminders.instance.init(db));
  // The plan reaches a week ahead. A computer left on beside the clock may not open Ember or change anything for that
  // long, so the schedule is made again every new day as well.
  await step(Daily(() => Reminders.instance.resync(db)).start);
  // A new install asks for nothing until there is something to remind of (below). One from before that asks once.
  if (asksAsItOpens(settings)) {
    await step(() async {
      await settings.setRaw('asked-notifications', '1', quiet: true);
      await Reminders.instance.requestPermission();
      await Reminders.instance.resync(db);
    });
  }
  // Rebuild the schedule a moment after data changes. Settings only count when
  // an automation setting changed, so caches and layout tweaks don't trigger it.
  Timer? debounce;
  void later() {
    debounce?.cancel();
    debounce = Timer(const Duration(seconds: 2), () {
      Reminders.instance.resync(db);
      unawaited(askWhenReminded(db, settings).catchError((_) {}));
    });
  }

  unawaited(askWhenReminded(db, settings).catchError((_) {}));

  // The widgets on the Android home screen follow the same changes, and the lock and hidden amounts.
  void widgetLater() => TodayWidget.refreshSoon(db, settings, locked: locked);
  unawaited(TodayWidget.refresh(db, settings, locked: locked));
  Timer.periodic(const Duration(minutes: 30), (_) => TodayWidget.refresh(db, settings, locked: locked));
  AppLifecycleListener(
    onPause: () {
      widgetLater();
      // Closed right after a change, Ember may not live to see the two seconds out.
      if (debounce?.isActive ?? false) {
        debounce!.cancel();
        unawaited(Reminders.instance.resync(db));
      }
    },
    onResume: () {
      unawaited(takeTicks());
      widgetLater();
      // The time zone or a permission may have changed while Ember was away.
      later();
    },
  );
  settings.addListener(widgetLater);
  // The lock hides what the widget says, and a background sync goes by what the widget was last told.
  AppLock.instance.addListener(widgetLater);
  BackgroundSync.follow(db, settings, locked: locked);

  db
      .tableUpdates(
        TableUpdateQuery.onAllTables([
          db.todos,
          db.events,
          // Hiding one changes which event is the first to wake up for.
          db.calendars,
          db.applications,
          db.subscriptions,
          db.accounts,
          db.entries,
          db.habits,
          db.habitChecks,
        ]),
      )
      .listen((_) {
        later();
        widgetLater();
      });
  // Only a widget shows them: no reminder depends on shopping or notes.
  db.tableUpdates(TableUpdateQuery.onAllTables([db.shoppingItems, db.notes])).listen((_) => widgetLater());
  var autoKeys = automationSignature(settings);
  settings.addListener(() {
    final next = automationSignature(settings);
    if (next == autoKeys) return;
    autoKeys = next;
    later();
  });
}

/// On a new install, asks once to show notifications when the first reminder is there, however it got there: typed in a
/// page that did not ask itself, added by the assistant, or brought in by sync or a backup.
Future<void> askWhenReminded(AppDatabase db, AppSettings settings, {Reminders? reminders}) async {
  final r = reminders ?? Reminders.instance;
  if (!startedNew(settings) || settings.raw(askedToNotifyKey) != null) return;
  if (!await hasReminderToCome(db, DateTime.now())) return;
  await settings.setRaw(askedToNotifyKey, '1', quiet: true);
  // The page the reminder was made on may just have asked.
  if (r.asked) return;
  await r.ensurePermission();
}

/// Lets a tapped notification open the right page.
final navigatorKey = GlobalKey<NavigatorState>();

class HubApp extends StatefulWidget {
  const HubApp({super.key, required this.db, required this.settings, this.firstStart = false, this.tour = false});

  final AppDatabase db;
  final AppSettings settings;

  /// Opens on the first start instead of Home (see [needsFirstStart]).
  final bool firstStart;

  /// Shows once what Ember can do before Home (see [needsTour]).
  final bool tour;

  @override
  State<HubApp> createState() => _HubAppState();
}

class _HubAppState extends State<HubApp> {
  late ThemeMode _mode = widget.settings.themeMode;
  late String _accent = widget.settings.raw(accentKey) ?? defaultAccent;
  late String _lightBackground = widget.settings.raw(lightBackgroundKey) ?? defaultLightBackground;
  late String _background = widget.settings.raw(darkBackgroundKey) ?? defaultDarkBackground;
  late double _textSize = textSizeFactor(widget.settings.raw(textSizeKey));

  // buildTheme caches by its arguments, so these stay the same object until a colour changes.
  ThemeData get _light => buildTheme(Brightness.light, accent: _accent, light: _lightBackground);
  ThemeData get _dark => buildTheme(Brightness.dark, accent: _accent, background: _background);

  @override
  void initState() {
    super.initState();
    // Before the app's own, so Back on the lock screen never reaches the page under it.
    WidgetsBinding.instance.addObserver(_lockBack);
    WidgetsBinding.instance.addObserver(_talkBack);
    widget.settings.addListener(_settingsChanged);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_lockBack);
    WidgetsBinding.instance.removeObserver(_talkBack);
    widget.settings.removeListener(_settingsChanged);
    super.dispose();
  }

  late final Widget _home = widget.tour ? const TourFirst(then: Shell()) : const Shell();
  final _doneTyping = DoneTyping();
  final _lockBack = LockBack();
  final _talkBack = TalkOverBack();

  // Screens that read a setting redraw through Hub; the app itself only cares about the theme.
  void _settingsChanged() {
    final s = widget.settings;
    final accent = s.raw(accentKey) ?? defaultAccent;
    final lightBackground = s.raw(lightBackgroundKey) ?? defaultLightBackground;
    final background = s.raw(darkBackgroundKey) ?? defaultDarkBackground;
    final textSize = textSizeFactor(s.raw(textSizeKey));
    if (s.themeMode == _mode &&
        accent == _accent &&
        lightBackground == _lightBackground &&
        background == _background &&
        textSize == _textSize) {
      return;
    }
    setState(() {
      _mode = s.themeMode;
      _accent = accent;
      _lightBackground = lightBackground;
      _background = background;
      _textSize = textSize;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Hub(
      db: widget.db,
      settings: widget.settings,
      child: MaterialApp(
        title: appName,
        navigatorKey: navigatorKey,
        navigatorObservers: [_doneTyping],
        debugShowCheckedModeBanner: false,
        theme: _light,
        darkTheme: _dark,
        themeMode: _mode,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en', 'GB'), Locale('en', 'US'), Locale('nl'), Locale('el')],
        locale: const Locale('en', 'GB'),
        // Settings → Appearance → Text size draws all text a step larger than the phone's own setting.
        // Settings → Privacy → App lock covers everything with the PIN screen while locked.
        // Escape closes the page on top, as its back button does. Ctrl+K and Ctrl+1 to 9 work on every page.
        builder: (context, child) {
          final gated = LockGate(
            child: TalkOver(
              child: AppKeys(
                navigator: navigatorKey,
                child: EscapeToClose(child: child!),
              ),
            ),
          );
          final mq = MediaQuery.of(context);
          // Always there, so another text size does not build the lock and the keys anew.
          return MediaQuery(
            data: _textSize == 1.0 ? mq : mq.copyWith(textScaler: BoostedTextScaler(mq.textScaler, _textSize)),
            child: gated,
          );
        },
        home: widget.firstStart ? FirstStart(then: _home) : _home,
      ),
    );
  }
}
