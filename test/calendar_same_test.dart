// The Calendar was made faster in December 2026. What it shows has to be exactly what it was, also around clock changes
// and in other time zones: random calendars, worked out the old way and the new.
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/calendar_model.dart';
import 'package:hub/apps/calendar/year_view.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/repeat.dart' show occurrenceTimes;

import 'calendar_old.dart' as old;
import 'calendar_same_check.dart';

void main() {
  test('events happen when they did, on this clock', () {
    var n = 0;
    for (var seed = 0; seed < 5; seed++) {
      n += compareCalendars(seed);
    }
    expect(n, greaterThan(20000));
  });

  // Only here can one run have another time zone than the computer. The checks on GitHub do this.
  test(
    'and in time zones with other clock changes',
    () async {
      final dart = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/dart';
      final out = Directory.systemTemp.createTempSync('ember_calendar');
      addTearDown(() => out.deleteSync(recursive: true));
      final built = await Process.run(dart, [
        'compile',
        'kernel',
        '--packages=.dart_tool/package_config.json',
        '-o',
        '${out.path}/check.dill',
        'test/calendar_same_check.dart',
      ]);
      expect(built.exitCode, 0, reason: '${built.stdout}${built.stderr}');
      for (final zone in const [
        'Europe/Amsterdam',
        'Europe/Athens',
        'America/New_York',
        'America/St_Johns',
        // Their clocks change at midnight, or change by half an hour, or lost a day.
        'America/Santiago',
        'America/Havana',
        'Asia/Beirut',
        'Africa/Cairo',
        'Africa/Casablanca',
        'Australia/Lord_Howe',
        'Pacific/Apia',
        'Pacific/Kiritimati',
        'UTC',
      ]) {
        final r = await Process.run(dart, ['${out.path}/check.dill'], environment: {'TZ': zone});
        expect(r.exitCode, 0, reason: '$zone: ${r.stderr}');
      }
    },
    skip: Platform.isWindows ? 'Windows has one time zone for all programs' : null,
    timeout: const Timeout.factor(6),
  );

  test('the days they are on are the same days', () {
    final r = Random(3);
    for (var round = 0; round < 40; round++) {
      final events = [for (var i = 0; i < 25; i++) madeUpEvent(r, i)];
      final at = events.first.start;
      final from = DateTime(at.year, at.month, at.day - 10), to = DateTime(at.year, at.month, at.day + 32);
      final occ = [
        for (final e in events)
          for (final (start, end) in occurrenceTimes(e, from, to)) Occurrence(e, start, end, const Color(0xFF000000)),
      ];
      final days = [for (var i = 0; i < 42; i++) DateTime(from.year, from.month, from.day + i)];
      for (final d in days) {
        final was = [
          for (final o in occ)
            if (old.touches(o.start, o.end, d)) o,
        ];
        expect(onDay(occ, d), was);
        expect([
          for (final o in occ)
            if (o.touches(d)) o,
        ], was);
      }
      expect(placesIn(days, occ), [
        for (final o in occ)
          (
            days.indexWhere((d) => old.touches(o.start, o.end, d)),
            days.lastIndexWhere((d) => old.touches(o.start, o.end, d)),
          ),
      ]);
      for (final year in [from.year, from.year + 1]) {
        final was = <DateTime>{};
        for (final o in occ) {
          final last = o.end.isAfter(o.start) ? o.end.subtract(const Duration(seconds: 1)) : o.start;
          var d = dateOnly(o.start);
          if (d.year < year) d = DateTime(year);
          for (; !d.isAfter(last) && d.year == year; d = addDays(d, 1)) {
            was.add(d);
          }
        }
        expect(busyDays(occ, year), was);
      }
    }
  });
}
