import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/today_view.dart';

import 'flows_test.dart' show configName, configs, settle;

/// A Thursday.
final _day = DateTime(2026, 12, 10);
final _now = DateTime(2026, 12, 10, 10, 30);

void main() {
  Future<AppDatabase> pump(WidgetTester t, (Size, bool, double) c, Future<void> Function(AppDatabase db) fill) async {
    t.view.physicalSize = c.$1;
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = c.$3;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await t.runAsync(() async {
      await settings.load();
      await db.delete(db.todos).go();
      await db.delete(db.events).go();
      await fill(db);
    });
    await t.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          theme: buildTheme(c.$2 ? Brightness.dark : Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 72, 16, 80),
              child: TodayView(now: _now, name: 'Alex', onTasks: () {}, onWallet: () {}),
            ),
          ),
        ),
      ),
    );
    await settle(t);
    return db;
  }

  Future<void> close(WidgetTester t, AppDatabase db) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 15));
    await t.runAsync(db.close);
  }

  testWidgets('hidden when there are no active habits due today', (t) async {
    final db = await pump(t, configs.first, (db) async {
      // Archived and weekend-only habits should not appear on a Thursday.
      await db.saveHabit(HabitsCompanion.insert(name: 'Old habit', color: 0xFFD9822B, archived: const Value(true)));
      await db.saveHabit(HabitsCompanion.insert(name: 'Weekend run', color: 0xFF1F7A5A, days: const Value('0000011')));
    });
    expect(find.textContaining('Habits ·'), findsNothing);
    expect(find.text('Old habit'), findsNothing);
    expect(find.text('Weekend run'), findsNothing);
    expect(t.takeException(), isNull);
    await close(t, db);
  });

  for (final c in configs) {
    testWidgets('shows habits and toggles completion on tap without overflow, ${configName(c)}', (t) async {
      late int readId;
      final db = await pump(t, c, (db) async {
        readId = await db.saveHabit(
          HabitsCompanion.insert(name: 'Read 20 minutes', icon: const Value('book'), color: 0xFFD9822B),
        );
        await db.saveHabit(
          HabitsCompanion.insert(
            name: 'Drink two litres of water throughout the entire day',
            icon: const Value('water'),
            color: 0xFF3A78C9,
          ),
        );
      });

      expect(find.text('Habits · 0 of 2'), findsOneWidget);
      expect(find.text('Read 20 minutes'), findsOneWidget);
      expect(t.takeException(), isNull);

      await t.ensureVisible(find.text('Read 20 minutes'));
      await t.tap(find.text('Read 20 minutes'));
      await settle(t);

      expect(find.text('Habits · 1 of 2'), findsOneWidget);
      final afterTick = await t.runAsync(() => db.habitChecksSince(_day));
      expect(afterTick!.where((x) => x.habitId == readId && x.day == AppDatabase.dayKey(_day)), hasLength(1));

      await t.tap(find.text('Read 20 minutes'));
      await settle(t);

      expect(find.text('Habits · 0 of 2'), findsOneWidget);
      final afterUntick = await t.runAsync(() => db.habitChecksSince(_day));
      expect(afterUntick!.where((x) => x.habitId == readId && x.day == AppDatabase.dayKey(_day)), isEmpty);
      expect(t.takeException(), isNull);

      await close(t, db);
    });
  }
}
