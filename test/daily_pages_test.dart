// Pages of the December 2026 audit: the task editor, the to-do list, subscribing, and snoozes you can see.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/event_editor.dart';
import 'package:hub/apps/calendar/feed_sync.dart';
import 'package:hub/apps/clock/alarms.dart';
import 'package:hub/apps/clock/clock_page.dart';
import 'package:hub/apps/todo/snooze_sheet.dart';
import 'package:hub/apps/todo/todo_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/snoozes.dart';
import 'package:hub/core/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

void main() {
  personalEdition = false;

  testWidgets('a monthly task given another date in the editor aims for that day', (t) async {
    final db = await pumpPage(t, _phone, () => const TodoPage(), demo: false);
    await t.runAsync(
      () => db
          .into(db.todos)
          .insert(
            TodosCompanion.insert(
              title: 'Pay rent',
              due: Value(DateTime(2027, 1, 31)),
              repeat: const Value('monthly'),
              repeatDay: const Value(31),
            ),
          ),
    );
    await settle(t);
    await t.tap(find.text('Pay rent'));
    await settle(t);
    await t.tap(find.textContaining('31 Jan').last);
    await settle(t);
    await t.tap(find.text('15'));
    await t.tap(find.text('OK'));
    await settle(t);
    await t.tap(find.text('Save'));
    await settle(t);
    final task = await t.runAsync(() => db.select(db.todos).getSingle());
    expect(task!.due, DateTime(2027, 1, 15));
    expect(task.repeatDay, isNull);
    await done(t, db);
  });

  testWidgets('the to-do list is built again as the clock turns', (t) async {
    final db = await pumpPage(t, _phone, () => const TodoPage(), demo: false);
    await t.runAsync(() => db.addTodo('Report'));
    await settle(t);
    expect(find.ancestor(of: find.text('Report'), matching: find.byType(ClockBuilder)), findsWidgets);
    await done(t, db);
  });

  testWidgets('cancelling a subscription while it loads leaves no calendar', (t) async {
    final answer = Completer<http.Response>();
    http.runWithClient(() => FeedSync.instance, () => MockClient((_) => answer.future));
    final db = await pumpPage(
      t,
      _phone,
      () => Scaffold(
        body: Builder(
          builder: (c) => TextButton(onPressed: () => subscribeCalendar(c), child: const Text('Go')),
        ),
      ),
      demo: false,
    );
    await t.tap(find.text('Go'));
    await settle(t);
    await t.enterText(find.byType(TextField).last, 'https://example.com/a.ics');
    await t.tap(find.byType(FilledButton));
    await settle(t);
    expect(await t.runAsync(() => db.feedCalendars()), hasLength(1));
    await t.tap(find.text('Cancel'));
    await settle(t);
    answer.complete(http.Response('BEGIN:VCALENDAR\r\nEND:VCALENDAR', 200));
    await settle(t);
    await settle(t);
    expect(await t.runAsync(() => db.feedCalendars()), isEmpty);
    expect(t.takeException(), isNull);
    await done(t, db);
  });

  testWidgets('a subscribed calendar gets an alert in its settings', (t) async {
    const link = 'https://example.com/a.ics';
    late AppSettings settings;
    final db = await pumpPage(
      t,
      _phone,
      () => Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () async {
              settings = c.settingsOnce;
              final cal = (await c.db.feedCalendars()).single;
              if (c.mounted) await editCalendar(c, cal);
            },
            child: const Text('Go'),
          ),
        ),
      ),
      demo: false,
    );
    await t.runAsync(
      () => db.saveCalendar(CalendarsCompanion.insert(name: 'Lectures', color: 1, icsUrl: const Value(link))),
    );
    await t.tap(find.text('Go'));
    await settle(t);
    await t.tap(find.byType(DropdownButtonFormField<int?>));
    await settle(t);
    await t.tap(find.textContaining('15 min').last);
    await settle(t);
    await t.tap(find.text('Save'));
    await settle(t);
    expect(readFeedAlerts(settings.raw(feedAlertsKey)), {feedKey(link): 15});
    await done(t, db);
  });

  testWidgets('a snoozed alarm shows, and Cancel stops it', (t) async {
    final db = await pumpPage(t, _phone, () => const ClockPage(), demo: false);
    await t.runAsync(
      () => db.writeSetting(snoozeKey, writeSnoozes([Snooze(DateTime.now().add(const Duration(minutes: 9)), 'Gym')])),
    );
    await settle(t);
    expect(find.textContaining('Gym rings again at'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await settle(t);
    expect(find.textContaining('Gym rings again at'), findsNothing);
    await done(t, db);
  });

  testWidgets('Later on a task offers an hour, the evening or tomorrow', (t) async {
    final db = await pumpPage(
      t,
      _phone,
      () => Scaffold(
        body: Builder(
          builder: (c) => TextButton(onPressed: () => showSnoozeSheet(c, c.db, 1), child: const Text('Go')),
        ),
      ),
      demo: false,
    );
    final at = DateTime(2026, 12, 1, 9);
    await t.runAsync(() => db.addTodo('Report', remindAt: at));
    await t.tap(find.text('Go'));
    await settle(t);
    expect(find.text('Report'), findsOneWidget);
    await t.tap(find.text('Tomorrow morning'));
    await settle(t);
    final (task, raw) = (await t.runAsync(() async => (await db.todoById(1), await db.readSettings())))!;
    final n = DateTime.now();
    expect(task!.remindAt, at);
    expect(ringsAt(task, raw), DateTime(n.year, n.month, n.day + 1, 9));
    await done(t, db);
  });
}
