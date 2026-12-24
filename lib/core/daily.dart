import 'dart:async';

import 'db/database.dart';

/// Runs [job] once a day for as long as Ember is open. A computer that syncs stays open for weeks, and a phone keeps
/// Ember in memory for days, so "at every start" is not every day.
class Daily {
  Daily(this.job, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final Future<void> Function() job;
  final DateTime Function() _clock;
  String? _done;
  Timer? _timer;

  /// Runs the job when this day has not had it yet.
  Future<void> check() async {
    final today = AppDatabase.dayKey(_clock());
    if (_done == today) return;
    _done = today;
    try {
      await job();
    } catch (_) {
      // Not done after all: the next hour, or coming back to Ember, tries again.
      if (_done == today) _done = null;
      rethrow;
    }
  }

  /// Runs it now, and looks again every hour. Call [check] too when the app comes back to the front.
  Future<void> start() {
    _timer ??= Timer.periodic(const Duration(hours: 1), (_) => unawaited(check().catchError((_) {})));
    return check();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}

/// Books the recurring payments that are due. On a device that follows another one, only after [settled]: the sync
/// that brings in what was changed there. Booked first, an older copy of a payment would count as the newest edit
/// and overwrite the change.
Future<void> bookDue(
  AppDatabase db, {
  required bool follows,
  required Future<void> Function() settled,
  Duration patience = const Duration(minutes: 2),
}) async {
  if (follows) await settled().timeout(patience, onTimeout: () {});
  await db.bookDueSubscriptions();
}
