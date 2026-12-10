import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_schema.dart';

/// Cards the Ember agent (Mastra, on the computer) sends to the phone, applied as the phone would.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<List<Event>> events() => db.select(db.events).get();

  test('an event card lands in the calendar it names, also on a synced phone', () async {
    for (final q in syncInstallStatements()) {
      try {
        await db.customStatement(q);
      } catch (_) {}
    }
    await db.customStatement("UPDATE sync_state SET role = 'client'");
    final a = AgentAction.fromJson({
      'type': 'event',
      'title': 'Work',
      'start': '2026-12-10T13:00',
      'calendar': 'Work',
    })!;
    await a.apply(db);
    final e = (await events()).single;
    expect(e.title, 'Work');
    expect(e.start, DateTime(2026, 12, 10, 13));
    expect(e.end, DateTime(2026, 12, 10, 14));
    final cal = (await db.watchCalendars().first).firstWhere((c) => c.id == e.calendarId);
    expect(cal.name, 'Work');
  });

  test('with only imported calendars, an event card makes a Personal calendar instead of failing', () async {
    await db.customStatement("UPDATE calendars SET ics_url = 'https://example.com/a.ics'");
    final a = AgentAction.fromJson({'type': 'event', 'title': 'Dentist', 'start': '2026-12-11T09:30'})!;
    await a.apply(db);
    final e = (await events()).single;
    final cal = (await db.watchCalendars().first).firstWhere((c) => c.id == e.calendarId);
    expect(cal.icsUrl, isNull);
    expect(cal.name, 'Personal');
  });

  test('"remind me at 17:00" is a task with a reminder, which the phone notifies for', () async {
    final a = AgentAction.fromJson({'type': 'task', 'title': 'Call mum', 'remind': '2026-12-10T17:00'})!;
    expect(a.detail, contains('Reminds you'));
    final undo = await a.apply(db);
    final t = (await db.todosWithReminders()).single;
    expect(t.title, 'Call mum');
    expect(t.remindAt, DateTime(2026, 12, 10, 17));
    expect(t.due, DateTime(2026, 12, 10));
    await undo();
    expect(await db.todosWithReminders(), isEmpty);
  });

  test('a timer card from the agent is valid with minutes only', () {
    final a = AgentAction.fromJson({'type': 'timer', 'minutes': 2, 'label': 'Check the weather'});
    expect(a, isNotNull);
    expect(a!.summary, contains('2'));
  });
}
