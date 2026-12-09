import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/clock/alarms.dart';
import 'package:hub/apps/clock/clock_page.dart';
import 'package:hub/apps/convert/convert_page.dart';
import 'package:hub/apps/convert/units.dart';
import 'package:hub/core/edition.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phones = [(Size(360, 740), false, 1.0), (Size(320, 568), true, 1.3)];

Future<void> _loadFonts() async {
  final inter = FontLoader('Inter');
  for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold']) {
    inter.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$w.otf').readAsBytesSync())));
  }
  await inter.load();
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
}

void main() {
  personalEdition = false;
  setUpAll(_loadFonts);

  test('units convert both ways', () {
    final temp = unitKinds.firstWhere((k) => k.id == 'temperature');
    expect(convertUnit(temp, 'c', 'f', 100), closeTo(212, 1e-9));
    expect(convertUnit(temp, 'f', 'c', 32), closeTo(0, 1e-9));
    final len = unitKinds.firstWhere((k) => k.id == 'length');
    expect(convertUnit(len, 'mi', 'km', 1), closeTo(1.609344, 1e-12));
    expect(convertCurrency(10, 1, 1.1), closeTo(11, 1e-9));
    expect(tidyNumber(1.50000), '1.5');
    expect(tidyNumber(3), '3');
    expect(parseAmount('1 000,5'), 1000.5);
  });

  for (final c in _phones) {
    testWidgets('clock: add an alarm, start a timer, run the stopwatch ${c.$1}', (t) async {
      final db = await pumpPage(t, c, () => const ClockPage(), demo: false);
      await settle(t);
      expect(find.text('No alarms'), findsOneWidget);
      await t.tap(find.widgetWithText(FilledButton, 'New alarm'));
      await settle(t);
      await t.tap(find.text('Weekdays'));
      await t.pump();
      await t.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await settle(t);
      final s = await t.runAsync(db.readSettings);
      final alarms = readAlarms(s![alarmsKey]);
      expect(alarms.single.minutes, 7 * 60);
      expect(alarms.single.daysLabel, 'Weekdays');
      expect(find.text('07:00'), findsOneWidget);
      expect(t.takeException(), isNull, reason: 'alarms');

      await _tap(t, find.text('Timer'));
      await settle(t);
      await t.ensureVisible(find.text('Focus 25'));
      await t.pump();
      await t.tap(find.text('Focus 25'));
      await settle(t);
      expect(find.text('Pause'), findsOneWidget);
      expect(t.takeException(), isNull, reason: 'timer');
      await _tap(t, find.text('Cancel'));
      await settle(t);
      expect(find.text('Start'), findsOneWidget);

      await _tap(t, find.text('Stopwatch'));
      await settle(t);
      await t.tap(find.widgetWithText(FilledButton, 'Start'));
      await t.pump(const Duration(milliseconds: 300));
      await _tap(t, find.text('Lap'));
      await t.pump(const Duration(milliseconds: 100));
      expect(find.text('Lap 1'), findsOneWidget);
      await _tap(t, find.widgetWithText(FilledButton, 'Stop'));
      await t.pump();
      expect(t.takeException(), isNull);
      await done(t, db);
    });

    testWidgets('convert units without a network ${c.$1}', (t) async {
      final db = await pumpPage(t, c, () => const ConvertPage(), demo: false);
      await settle(t);
      await _tap(t, find.text('Temperature'));
      await settle(t);
      await t.enterText(find.byType(TextField), '100');
      await t.pump();
      expect(find.text('212'), findsOneWidget);
      expect(t.takeException(), isNull);
      await done(t, db);
    });
  }
}
