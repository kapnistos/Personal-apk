import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

/// Default database opener inside Flutter apps.
QueryExecutor openDefaultDb(String name) => driftDatabase(name: name);
