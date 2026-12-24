// Giving a to-do a time on the calendar: by hand from the strip of all-day things, and without dragging.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/format.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

void main() {
  personalEdition = false;
  final today = dateOnly(DateTime.now());

  Future<Todo> only(WidgetTester t, AppDatabase db) async =>
      (await t.runAsync(() => (db.select(db.todos)..where((x) => x.title.equals('Essay'))).getSingle()))!;

  Future<AppDatabase> open(WidgetTester t, {DateTime? at}) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await t.runAsync(
      () => db.into(db.todos).insert(TodosCompanion.insert(title: 'Essay', due: Value(today), remindAt: Value(at))),
    );
    await settle(t);
    await t.tap(find.byTooltip('View'));
    await settle(t);
    await t.tap(find.text('Day').last);
    await settle(t);
    return db;
  }

  Future<void> drag(WidgetTester t, Offset from, Offset to, {PointerDeviceKind kind = PointerDeviceKind.touch}) async {
    final g = await t.startGesture(from, kind: kind);
    if (kind == PointerDeviceKind.touch) await t.pump(const Duration(milliseconds: 600));
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(Offset.lerp(from, to, i / 10)!);
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await settle(t);
  }

  /// An hour line in the middle of the screen, and its hour.
  (Offset, int) line(WidgetTester t) {
    for (var h = 1; h < 24; h++) {
      final f = find.text('${h.toString().padLeft(2, '0')}:00');
      if (f.evaluate().isEmpty) continue;
      final c = t.getCenter(f);
      if (c.dy > 420 && c.dy < 560) return (Offset(230, c.dy), h);
    }
    throw StateError('no hour on screen');
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('a task dropped on an hour gets that time, and undo takes it back (${kind.name})', (t) async {
      final db = await open(t);
      final (to, h) = line(t);
      await drag(t, t.getCenter(find.text('Essay')), to, kind: kind);
      final at = DateTime(today.year, today.month, today.day, h);
      expect((await only(t, db)).remindAt, at);
      expect((await only(t, db)).due, today);
      expect(find.text('○ Essay'), findsOneWidget);
      await t.tap(find.text('Undo'));
      await settle(t);
      expect((await only(t, db)).remindAt, isNull);
      expect(find.text('Essay'), findsOneWidget);
      await done(t, db);
    });
  }

  testWidgets('let go above the hours, nothing changes; a task with a time loses it there', (t) async {
    final db = await open(t);
    final strip = t.getCenter(find.text('Essay'));
    await drag(t, strip, strip + const Offset(60, 4));
    expect((await only(t, db)).remindAt, isNull);
    expect(find.text('Undo'), findsNothing);
    final (to, _) = line(t);
    await drag(t, strip, to);
    expect((await only(t, db)).remindAt, isNotNull);
    // The strip is gone with its only task; the day above the hours takes its place.
    await drag(t, t.getCenter(find.text('○ Essay')), strip - const Offset(0, 30));
    expect((await only(t, db)).remindAt, isNull);
    await done(t, db);
  });

  testWidgets('a right click and a screen reader reach the same without dragging', (t) async {
    final semantics = t.ensureSemantics();
    final db = await open(t);
    expect(find.semantics.byLabel(RegExp('Essay')), findsOne);
    final node = t.getSemantics(find.text('Essay')).getSemanticsData();
    expect(node.customSemanticsActionIds, hasLength(2));
    await t.tap(find.text('Essay'), buttons: kSecondaryButton);
    await settle(t);
    await t.tap(find.text('Set a time…'));
    await settle(t);
    await t.tap(find.text('OK'));
    await settle(t);
    final task = await only(t, db);
    expect(dateOnly(task.remindAt!), today);
    expect(find.text('○ Essay'), findsOneWidget);
    semantics.dispose();
    await done(t, db);
  });
}
