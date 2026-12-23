// Once-a-day work while Ember stays open, and booking payments only after the first sync.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart'; // ignore: depend_on_referenced_packages
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/daily.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_service.dart';

void main() {
  test('runs once each day while the app stays open', () {
    fakeAsync((async) {
      final start = DateTime(2026, 12, 20, 9);
      var runs = 0;
      final daily = Daily(() async => runs++, clock: () => start.add(async.elapsed));
      daily.start();
      async.flushMicrotasks();
      expect(runs, 1);
      async.elapse(const Duration(hours: 10));
      daily.check();
      expect(runs, 1);
      async.elapse(const Duration(days: 6));
      expect(runs, 7);
      daily.stop();
    });
  });

  group('booking', () {
    late AppDatabase db;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await db
          .into(db.subscriptions)
          .insert(
            SubscriptionsCompanion.insert(
              name: 'Gym',
              amountCents: 2500,
              kind: EntryKind.expense,
              category: 'Sport',
              nextDate: DateTime.now(),
            ),
          );
    });
    tearDown(() => db.close());
    Future<List<int>> booked() async => [for (final e in await db.select(db.entries).get()) e.amountCents];

    test('a device that follows another books what the first sync brought', () async {
      final sync = Completer<void>();
      final done = bookDue(db, follows: true, settled: () => sync.future);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await booked(), isEmpty);
      // The computer's newer price comes in.
      await db.update(db.subscriptions).write(const SubscriptionsCompanion(amountCents: Value(3000)));
      sync.complete();
      await done;
      expect(await booked(), [3000]);
    });

    test('it books anyway when the computer never answers, and at once on the computer itself', () async {
      final never = Completer<void>();
      await bookDue(db, follows: true, settled: () => never.future, patience: const Duration(milliseconds: 10));
      expect(await booked(), [2500]);
      await db.delete(db.entries).go();
      await db.update(db.subscriptions).write(SubscriptionsCompanion(nextDate: Value(DateTime.now())));
      await bookDue(db, follows: false, settled: () => never.future);
      expect(await booked(), [2500]);
    });

    test('the sync service says when a round that failed is over', () async {
      final s = SyncService.instance;
      addTearDown(s.stop);
      await s.configure(db, mode: 'client', url: '127.0.0.1:1', token: 'made-up');
      await s.settled();
      expect(s.failures.value, 1);
    });
  });
}
