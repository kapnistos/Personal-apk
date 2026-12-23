// Text Ember reads: quick add, calendar links and shopping categories (audit of December 2026).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/feed_sync.dart';
import 'package:hub/apps/calendar/ics.dart';
import 'package:hub/apps/shopping/shopping_model.dart';
import 'package:hub/apps/todo/todo_page.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/data/latest_all.dart' as tzdata;

void main() {
  tzdata.initializeTimeZones();
  // A Wednesday.
  final now = DateTime(2026, 12, 9, 10);
  QuickTask q(String s, [DateTime? at]) => parseQuickTask(s, now: at ?? now);

  test('quick add reads dates with a month', () {
    final rent = q('Pay rent 1 nov !');
    expect((rent.title, rent.due, rent.important), ('Pay rent', DateTime(2027, 11), true));
    expect(q('Call Alex on the 3rd of january 9:30').remindAt, DateTime(2027, 1, 3, 9, 30));
    expect((q('Exam jan 20').title, q('Exam jan 20').due), ('Exam', DateTime(2027, 1, 20)));
    expect(q('Party 31 dec 2027').due, DateTime(2027, 12, 31));
    expect(q('Today 9 dec').due, DateTime(2026, 12, 9));
    expect(q('Leap 29 feb').due, DateTime(2028, 2, 29));
    // No such day, or no day at all.
    expect(q('Odd 31 feb').due, isNull);
    expect(q('Ask what I may').title, 'Ask what I may');
  });

  test('an amount is not a time', () {
    expect(q('Pay Alex 12.50').remindAt, isNull);
    expect(q('Pay Alex 12.50').title, 'Pay Alex 12.50');
    final fri = q('Pay Alex 12.50 friday');
    expect((fri.title, fri.due, fri.remindAt), ('Pay Alex 12.50', DateTime(2026, 12, 11), null));
    expect(q('Dentist at 9.30').remindAt, DateTime(2026, 12, 10, 9, 30));
    expect(q('Dentist friday 9.30').remindAt, DateTime(2026, 12, 11, 9, 30));
    expect(q('Dentist 9.30 tomorrow').remindAt, DateTime(2026, 12, 10, 9, 30));
  });

  test('every monday 7:30, typed on Monday at ten, starts next Monday', () {
    final monday = DateTime(2026, 12, 14, 10);
    final gym = q('Gym every monday 7:30', monday);
    expect((gym.due, gym.remindAt), (DateTime(2026, 12, 21), DateTime(2026, 12, 21, 7, 30)));
    expect(q('Gym every monday 18:00', monday).due, DateTime(2026, 12, 14));
    expect(q('Standup every weekday 9:00', DateTime(2026, 12, 11, 15)).due, DateTime(2026, 12, 14));
  });

  String ics(List<String> event) =>
      ['BEGIN:VCALENDAR', 'BEGIN:VEVENT', 'UID:a', ...event, 'END:VEVENT', 'END:VCALENDAR'].join('\r\n');

  test('an alarm inside an event does not change the event', () {
    final e = parseIcs(
      ics([
        'DTSTART:20261216T090000Z',
        'DTEND:20261216T100000Z',
        'SUMMARY:Lecture',
        'DESCRIPTION:Chapter 3',
        'BEGIN:VALARM',
        'UID:b',
        'SUMMARY:Alarm notification',
        'DESCRIPTION:This is an event reminder',
        'DURATION:PT5M',
        'END:VALARM',
        'LOCATION:Room 1',
      ]),
      from: DateTime(2026, 12),
      to: DateTime(2027),
    ).single;
    expect((e.title, e.notes, e.location, e.uid), ('Lecture', 'Chapter 3', 'Room 1', 'a'));
  });

  test('zone names as Outlook writes them', () {
    final e = parseIcs(
      ics([
        'DTSTART;TZID=GTB Standard Time:20261216T110000',
        'DTEND;TZID=GTB Standard Time:20261216T120000',
        'SUMMARY:Call',
      ]),
      from: DateTime(2026, 12),
      to: DateTime(2027),
    ).single;
    expect(e.start.toUtc(), DateTime.utc(2026, 12, 16, 9));
    // Whatever zone this test runs in, one of the two would be wrong without the names.
    final p = parseIcs(
      ics(['DTSTART;TZID=Tokyo Standard Time:20261216T180000', 'SUMMARY:Call']),
      from: DateTime(2026, 12),
      to: DateTime(2027),
    ).single;
    expect(p.start.toUtc(), DateTime.utc(2026, 12, 16, 9));
  });

  test('a feed without a charset is read as UTF-8', () {
    http.Response res(List<int> bytes, String type) => http.Response.bytes(bytes, 200, headers: {'content-type': type});
    expect(feedText(res(utf8.encode('Café Θεωρία'), 'text/calendar')), 'Café Θεωρία');
    expect(feedText(res(latin1.encode('Café'), 'text/calendar')), 'Café');
    expect(feedText(res([...utf8.encode('Café '), 0xff], 'text/calendar; charset=utf-8')), startsWith('Café '));
  });

  test('shopping categories', () {
    expect(categorize('candy'), 'Snacks & frozen');
    expect(categorize('Ice cream'), 'Snacks & frozen');
    expect(categorize('peanut butter'), 'Pantry');
    expect(categorize('butter'), 'Dairy & eggs');
    expect(categorize('canned beans'), 'Pantry');
  });
}
