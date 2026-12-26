// What Ember does as it starts, with 20,000 made-up transactions. Not part of the suite:
// flutter test test/bench/startup_bench.dart
// The times are from a debug build on a PC; compare them with each other, not with a phone.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/own_transfers.dart';
import 'package:hub/core/first_start.dart';
import 'package:hub/core/launch_actions.dart';
import 'package:hub/core/reminders.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

import '../perf_data.dart';

int _mid(List<int> l) => (l..sort())[l.length ~/ 2];

void main() {
  test('reading', () async {
    // As in the app: the database in another isolate, only its answers here.
    final file = File('${Directory.systemTemp.createTempSync('ember_bench').path}/b.sqlite');
    final db = AppDatabase(NativeDatabase.createInBackground(file));
    await seedLots(db);
    await seedRules(db);
    final settings = AppSettings(db);

    /// How long [act] takes, and the longest it kept everything else waiting (the middle of seven).
    Future<void> measure(String name, FutureOr<Object?> Function() act) async {
      final all = <int>[], held = <int>[];
      for (var i = 0; i < 7; i++) {
        var longest = 0;
        final beat = Stopwatch()..start();
        final timer = Timer.periodic(const Duration(milliseconds: 1), (_) {
          if (beat.elapsedMilliseconds > longest) longest = beat.elapsedMilliseconds;
          beat.reset();
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        longest = 0;
        final w = Stopwatch()..start();
        await act();
        all.add(w.elapsedMilliseconds);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        timer.cancel();
        held.add(longest);
      }
      print('BENCH | $name | ${_mid(all)} ms, screen held up ${_mid(held)} ms');
    }

    await measure('settings', settings.load);
    await measure('first start?', () => needsFirstStart(db, settings));
    await measure('own transfers', () => refreshOwnTransfers(db));
    await measure('time zones', tzdata.initializeTimeZones);
    await measure('plan of reminders', () => planReminders(db, DateTime.now()));
    await db.close();
  });

  for (final over in [false, true]) {
    testWidgets('first screen${over ? ', only the talk panel' : ''}', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(() => talkOver.value = false);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('app.hub.personal/quick'),
        (_) async => null,
      );
      final first = <int>[], after = <int>[];
      late AppDatabase db;
      late AppSettings settings;
      await tester.runAsync(() async {
        db = AppDatabase(NativeDatabase.memory());
        settings = AppSettings(db);
        await settings.load();
        await seedLots(db);
      });
      for (var i = 0; i < 8; i++) {
        talkOver.value = over;
        final w = Stopwatch()..start();
        await tester.pumpWidget(HubApp(db: db, settings: settings));
        if (i > 0) first.add(w.elapsedMilliseconds);
        w.reset();
        for (var f = 0; f < 12; f++) {
          await tester.pump(const Duration(milliseconds: 60));
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        }
        if (i > 0) after.add(w.elapsedMilliseconds);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      }
      print(
        'BENCH | first screen${over ? ' over another app' : ''} | first frame ${_mid(first)} ms | '
        'the next 12 frames ${_mid(after)} ms',
      );
      await tester.runAsync(db.close);
      await tester.pump(const Duration(seconds: 1));
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}
