import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../../core/db/database.dart';
import '../../core/diagnostics.dart';
import '../../core/settings.dart';
import 'made_model.dart';
import 'made_runner.dart';

/// Keeps apps that show outside information up to date while Ember is open: their own onRefresh runs out of sight
/// when it is due. Phones stop apps in the background, so a computer that keeps Ember open does this best, and
/// sync passes what it saved on to the phone.
class MadeRefresh {
  MadeRefresh(this.db, this.settings, {DateTime Function()? clock}) : clock = clock ?? DateTime.now;
  final AppDatabase db;
  final AppSettings settings;
  final DateTime Function() clock;

  /// When each app was last updated on this device, as JSON. Not synced: it would cause a sync every time.
  static const lastKey = 'made.refreshed';
  bool _busy = false;
  Timer? _timer;

  void start() {
    _timer ??= Timer.periodic(const Duration(minutes: 5), (_) => run());
    AppLifecycleListener(onResume: () => unawaited(run()));
    unawaited(Future<void>.delayed(const Duration(seconds: 20), run));
  }

  Map<String, int> _last() {
    try {
      final j = jsonDecode(settings.raw(lastKey) ?? '{}');
      return j is Map
          ? {
              for (final e in j.entries)
                if (e.value is int) '${e.key}': e.value as int,
            }
          : {};
    } catch (_) {
      return {};
    }
  }

  /// Updates every app that is due. One on screen does it right there.
  Future<void> run() async {
    final state = WidgetsBinding.instance.lifecycleState;
    if (_busy || state == AppLifecycleState.paused || state == AppLifecycleState.detached) return;
    _busy = true;
    try {
      final apps = await db.watchMadeApps().first;
      final last = _last()..removeWhere((uid, _) => !apps.any((a) => a.uid == uid));
      for (final a in apps) {
        if (a.refreshMinutes <= 0 || !a.built || a.unasked.isNotEmpty) continue;
        final at = last[a.uid], now = clock().millisecondsSinceEpoch;
        // One from the future was noted before the clock was set back.
        if (at != null && now >= at && now - at < a.refreshMinutes * 60000) continue;
        // Noted first: an app that fails waits its turn again instead of being tried every few minutes.
        last[a.uid] = now;
        await settings.setRaw(lastKey, jsonEncode(last), quiet: true);
        var ok = false;
        try {
          ok = await MadeRunner.instance.refresh(db: db, settings: settings, app: a);
        } catch (e, st) {
          Diagnostics.instance.record(e, st, where: 'made app update');
        }
        // Without a connection once, an app that updates daily would otherwise show old information for another day.
        const soon = 30;
        if (!ok && a.refreshMinutes > soon) {
          last[a.uid] = now - (a.refreshMinutes - soon) * 60000;
          await settings.setRaw(lastKey, jsonEncode(last), quiet: true);
        }
      }
    } finally {
      _busy = false;
    }
  }
}
