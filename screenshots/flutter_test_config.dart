import 'dart:async';

import 'package:hub/core/db/database.dart';

/// The tests stand for a device that had Ember before the AI switches: a new install starts with everything off for the
/// AI. ai_access_test.dart tests that by itself.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  AppDatabase.marksNewInstall = false;
  await testMain();
}
