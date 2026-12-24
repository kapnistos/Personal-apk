import 'dart:async';

/// How long the non-urgent start-up work waits after the first frame. Home is loading its own data then
/// (weather, calendar, lists), and a backup or a feed refresh in the same moment makes that slower on older phones.
const startupGrace = Duration(seconds: 2);

/// Runs [job] once [grace] has passed, and never lets an error from it reach the rest of start-up.
/// Returns a future that finishes when the job does, so tests can wait for it.
Future<void> afterGrace(
  FutureOr<void> Function() job, {
  Duration grace = startupGrace,
  void Function(Object error, StackTrace stack)? onError,
}) async {
  await Future<void>.delayed(grace);
  await attempt(job, onError: onError);
}

/// Runs one step of the start-up. When it fails, [onError] hears about it and the steps after it still run: a database
/// that is locked for a moment must not cost the reminders, sync and links of the whole day.
Future<void> attempt(FutureOr<void> Function() step, {void Function(Object error, StackTrace stack)? onError}) async {
  try {
    await step();
  } catch (e, s) {
    onError?.call(e, s);
  }
}
