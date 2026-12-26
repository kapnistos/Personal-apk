import 'dart:async';

import 'package:hub/core/db/database.dart';

/// Most tests stand for a device that had Ember before the launch: with a city, spaces and three cards from the start,
/// and before the AI switches. The app itself starts empty and with everything off for the AI; the tests of that
/// (first_start_test.dart, ai_access_test.dart) turn these back.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  AppDatabase.oldStarterRows = true;
  AppDatabase.marksNewInstall = false;
  await testMain();
}
