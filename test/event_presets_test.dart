// One-tap duration presets in the calendar event editor.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/event_editor.dart';
import 'package:hub/core/edition.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);
const _smallLargeText = (Size(360, 740), false, 1.3);

Widget _opener({DateTime? start, DateTime? end, bool allDay = false}) => Builder(
  builder: (context) => Scaffold(
    body: Center(
      child: TextButton(
        onPressed: () => openEventEditor(context, start: start, end: end, allDay: allDay),
        child: const Text('open'),
      ),
    ),
  ),
);

bool _isChipSelected(WidgetTester t, String label) => t
    .widgetList<Semantics>(find.ancestor(of: find.text(label), matching: find.byType(Semantics)))
    .any((s) => s.properties.selected == true);

void main() {
  personalEdition = false;

  testWidgets('duration presets appear for timed events and hide for all-day events', (t) async {
    final db = await pumpPage(t, _phone, () => _opener(start: DateTime(2026, 11, 9, 9)), demo: false);
    await t.tap(find.text('open'));
    await settle(t);

    for (final label in ['30m', '1h', '1.5h', '2h']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(_isChipSelected(t, '1h'), isTrue);
    expect(_isChipSelected(t, '30m'), isFalse);
    expect(_isChipSelected(t, '1.5h'), isFalse);
    expect(_isChipSelected(t, '2h'), isFalse);

    await t.tap(find.text('All day'));
    await settle(t);

    for (final label in ['30m', '1h', '1.5h', '2h']) {
      expect(find.text(label), findsNothing);
    }

    await t.tap(find.text('All day'));
    await settle(t);

    for (final label in ['30m', '1h', '1.5h', '2h']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(t.takeException(), isNull);
    await done(t, db);
  });

  testWidgets('tapping 2h updates duration and handles midnight rollover', (t) async {
    final start = DateTime(2026, 11, 9, 23, 0);
    final db = await pumpPage(t, _phone, () => _opener(start: start), demo: false);
    await t.tap(find.text('open'));
    await settle(t);

    await t.tap(find.text('2h'));
    await settle(t);

    expect(_isChipSelected(t, '2h'), isTrue);
    expect(_isChipSelected(t, '1h'), isFalse);

    await t.enterText(find.widgetWithText(TextField, 'Add title'), 'Late flight');
    await t.tap(find.text('Save'));
    await settle(t);

    final e = (await t.runAsync(() => db.select(db.events).getSingle()))!;
    expect(e.start, start);
    expect(e.end, DateTime(2026, 11, 10, 1, 0));
    expect(e.end.difference(e.start), const Duration(hours: 2));
    expect(t.takeException(), isNull);
    await done(t, db);
  });

  testWidgets('tapping 30m saves a 30-minute event with zero overflows on small large-text screen', (t) async {
    final start = DateTime(2026, 11, 9, 14, 0);
    final db = await pumpPage(t, _smallLargeText, () => _opener(start: start), demo: false);
    await t.tap(find.text('open'));
    await settle(t);

    await t.tap(find.text('30m'));
    await settle(t);

    expect(_isChipSelected(t, '30m'), isTrue);
    expect(_isChipSelected(t, '1h'), isFalse);

    await t.enterText(find.widgetWithText(TextField, 'Add title'), 'Quick sync');
    await t.tap(find.text('Save'));
    await settle(t);

    final e = (await t.runAsync(() => db.select(db.events).getSingle()))!;
    expect(e.start, start);
    expect(e.end, DateTime(2026, 11, 9, 14, 30));
    expect(e.end.difference(e.start), const Duration(minutes: 30));
    expect(t.takeException(), isNull);
    await done(t, db);
  });
}
