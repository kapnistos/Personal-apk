import 'dart:async';

import 'package:hub/core/db/database.dart';

/// Most tests were written against what an install began with before the first start existed: a city, spaces and three
/// cards. The app itself starts empty; tests of that turn this off again.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  AppDatabase.oldStarterRows = true;
  await testMain();
}
