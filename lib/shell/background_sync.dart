import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show DartPluginRegistrant;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

import '../apps/weather/weather_service.dart';
import '../core/db/database.dart';
import '../core/finance/own_transfers.dart';
import '../core/morning_brief.dart';
import '../core/reminders.dart';
import '../core/settings.dart';
import '../core/sync/sync_service.dart';
import 'today_widget.dart';

/// Syncing a few times a day while Ember is closed (Android, off by default). When it runs, and how it stays out of
/// the app's way, is in BackgroundSync.kt: only one Flutter ever has the database open.
class BackgroundSync {
  BackgroundSync._();

  /// Raw keys. A "device." setting stays on this phone.
  static const key = 'device.sync.background';
  static const lastKey = 'device.sync.backgroundLast';

  static const channel = MethodChannel('app.hub.personal/background');

  @visibleForTesting
  static bool? debugOverrideAndroid;
  static bool get here => debugOverrideAndroid ?? (!kIsWeb && Platform.isAndroid);

  static bool on(AppSettings s) => s.raw(key) == 'on';

  /// Only a phone that follows the computer has something to fetch.
  static bool wanted(AppSettings s) =>
      on(s) && s.syncMode == 'client' && s.syncUrl.isNotEmpty && s.syncToken.isNotEmpty;

  static Future<DateTime?> last(AppDatabase db) async {
    final row = await db
        .customSelect('SELECT value FROM settings WHERE "key" = ?', variables: [Variable.withString(lastKey)])
        .getSingleOrNull();
    final ms = int.tryParse(row?.read<String>('value') ?? '');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  // The app

  /// Waits until a background sync that runs now has closed the database. The app calls it before it opens it.
  static Future<void> claim({Duration limit = const Duration(seconds: 10)}) async {
    if (!here) return;
    try {
      await channel.invokeMethod<void>('claim').timeout(limit);
    } catch (_) {
      // Rather open than hang: the database itself allows a second reader, and a writer waits its turn.
    }
  }

  /// Keeps Android's schedule in step with the settings, and syncs when the job finds the app still there.
  static void follow(AppDatabase db, AppSettings settings, {bool Function()? locked}) {
    if (!here) return;
    channel.setMethodCallHandler((call) async {
      if (call.method != 'sync' || !wanted(settings)) return false;
      // In use: it syncs by itself.
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) return true;
      final sync = SyncService.instance;
      return refreshAll(
        db,
        settings,
        locked: locked,
        sync: () async {
          unawaited(sync.syncNow());
          await sync.settled();
          return sync.failures.value == 0;
        },
      );
    });
    bool? told;
    Future<void> tell() async {
      final next = wanted(settings);
      if (next == told) return;
      told = next;
      try {
        await channel.invokeMethod<void>('schedule', next);
      } catch (_) {
        told = null;
      }
    }

    settings.addListener(tell);
    unawaited(tell());
  }

  // While Ember is closed

  /// The whole of one background sync, in a Flutter of its own. Android can ask it to stop at any point, when the app
  /// is opened for one: then it closes the database and is gone.
  static Future<void> runClosed({
    AppDatabase Function()? open,
    @visibleForTesting Future<bool> Function(AppDatabase db, AppSettings settings)? sync,
  }) async {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    final stop = Completer<void>();
    channel.setMethodCallHandler((call) async {
      if (call.method == 'stop' && !stop.isCompleted) stop.complete();
      return null;
    });
    var keep = true;
    AppDatabase? db;
    try {
      if (await channel.invokeMethod<bool>('begin') != true) return;
      AppDatabase.mayUpgrade = false;
      db = (open ?? AppDatabase.new)();
      final settings = AppSettings(db);
      await settings.load();
      if (!wanted(settings)) {
        keep = false;
        return;
      }
      tzdata.initializeTimeZones();
      final locked = await _widgetLocked();
      await refreshAll(
        db,
        settings,
        locked: () => locked,
        stop: stop.future,
        closed: true,
        sync: () => (sync ?? _syncOnce)(db!, settings),
      );
    } catch (e) {
      debugPrint('Background sync: $e');
    } finally {
      try {
        await SyncService.instance.stop();
      } catch (_) {}
      try {
        await db?.close();
      } catch (_) {}
      await channel.invokeMethod<void>('finished', keep).catchError((_) {});
    }
  }

  static Future<bool> _syncOnce(AppDatabase db, AppSettings s) async {
    final service = SyncService.instance;
    // Starts a sync at once, as at the start of the app.
    await service.configure(db, mode: s.syncMode, url: s.syncUrl, token: s.syncToken);
    await service.settled();
    return service.failures.value == 0;
  }

  /// Whether the app lock is on, as the widget was last told: the lock itself is out of reach here. Not known counts
  /// as on, so nothing shows that should not.
  static Future<bool> _widgetLocked() async {
    try {
      return await TodayWidget.channel.invokeMethod<bool>('locked') ?? true;
    } catch (_) {
      return true;
    }
  }

  /// What was tapped while Ember was closed goes to the computer, what changed there comes here, and the morning
  /// brief, the reminders and the widget are made again from it. Returns whether the sync worked. Once [stop] is done
  /// no new step starts, and one that waits for the network is left.
  static Future<bool> refreshAll(
    AppDatabase db,
    AppSettings settings, {
    required Future<bool> Function() sync,
    bool Function()? locked,
    Future<void>? stop,
    bool closed = false,
  }) async {
    var stopped = false;
    unawaited(stop?.then((_) => stopped = true));
    Future<T?> unlessStopped<T>(Future<T> work) => stop == null ? work : Future.any<T?>([work, stop.then((_) => null)]);

    await TodayWidget.takeTicks(db, settings, locked: locked);
    if (stopped) return false;
    final ok = await unlessStopped(sync()) ?? false;
    if (stopped) return false;
    if (ok) await db.writeSetting(lastKey, '${DateTime.now().millisecondsSinceEpoch}');
    // The app keeps these two itself.
    if (closed) await refreshOwnTransfers(db);
    if (stopped) return ok;
    await unlessStopped(_weather(db));
    if (stopped) return ok;
    if (closed) await Reminders.instance.init(db);
    await Reminders.instance.resync(db, gentle: closed);
    if (stopped) return ok;
    await TodayWidget.refresh(db, settings, locked: locked);
    return ok;
  }

  /// The forecast the morning brief names, when it does.
  static Future<void> _weather(AppDatabase db) async {
    try {
      final raw = await db.readSettings();
      final brief = BriefSettings(raw);
      if (brief.time == null || !brief.weather) return;
      final cities = await db.watchCities().first;
      final id = int.tryParse(raw['weather.city'] ?? '');
      final city = cities.where((c) => c.id == id).firstOrNull ?? cities.firstOrNull;
      if (city == null) return;
      await WeatherService.instance.forecast(city.latitude, city.longitude).timeout(const Duration(seconds: 20));
    } catch (_) {
      // The brief goes without the weather.
    }
  }
}
