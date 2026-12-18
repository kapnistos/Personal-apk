import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/insights.dart' show spendTargetKey;
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/shell/today_widget.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 18, 12, 0);
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final cal = await db.saveCalendar(CalendarsCompanion.insert(name: 'Personal', color: 0xFF3A78C9));
    Future<void> event(String title, int hour, {String where = '', bool allDay = false}) => db.saveEvent(
      EventsCompanion.insert(
        calendarId: cal,
        title: title,
        location: Value(where),
        start: DateTime(2026, 12, 18, hour),
        end: DateTime(2026, 12, 18, hour + 1),
        allDay: Value(allDay),
      ),
    );
    await event('Morning lecture', 9); // over by noon
    await event('Dynamics', 16, where: 'Auditorium 06');
    await event('Dinner', 19);
    await event('Holiday', 0, allDay: true);
    await db.addEntry(
      EntriesCompanion.insert(
        amountCents: 31000,
        kind: EntryKind.expense,
        category: 'Food',
        date: DateTime(2026, 12, 3),
      ),
    );
    await db.addTodo('Hand in report', due: DateTime(2026, 12, 18), important: true);
    await db.addTodo('Call the bank', due: DateTime(2026, 12, 18));
    await db.addTodo('Next week', due: DateTime(2026, 12, 25));
  });
  tearDown(() => db.close());

  test('the same three lines as Home: next event, money and tasks due today', () async {
    final d = await buildTodayWidget(db, settings: const {'currency': 'EUR'}, locked: false, now: now);
    expect(d.events.map((e) => e.title), ['Dynamics', 'Dinner'], reason: 'started and all-day events left out');
    expect(d.events.first.sub, '16:00 · Auditorium 06');
    expect(d.money.sub, '€310 · Spent');
    expect(d.tasks.title, 'Hand in report');
    expect(d.tasks.sub, '2 due today');
  });

  test('a busy day: every event still to come is sent, so a late redraw finds the next one', () async {
    final cal = (await db.select(db.calendars).get()).first.id;
    for (var h = 13; h <= 22; h++) {
      await db.saveEvent(
        EventsCompanion.insert(
          calendarId: cal,
          title: 'Slot $h',
          start: DateTime(2026, 12, 18, h, 30),
          end: DateTime(2026, 12, 18, h, 45),
        ),
      );
    }
    final d = await buildTodayWidget(db, settings: const {'currency': 'EUR'}, locked: false, now: now);
    expect(d.events.length, greaterThan(6));
    expect(d.events.last.title, 'Slot 22');
  });

  test('the tasks line names the same task as Home: the To-do order, an overdue one first', () async {
    await db.addTodo('Old overdue', due: DateTime(2026, 12, 10));
    final d = await buildTodayWidget(db, settings: const {'currency': 'EUR'}, locked: false, now: now);
    expect(d.tasks.title, 'Old overdue');
  });

  test('with a monthly target it shows what is left to spend', () async {
    final d = await buildTodayWidget(
      db,
      settings: {'currency': 'EUR', spendTargetKey: '50000'},
      locked: false,
      now: now,
    );
    expect(d.money.sub, endsWith('· To spend'));
  });

  test('hidden amounts stay hidden on the home screen', () async {
    final d = await buildTodayWidget(db, settings: {'currency': 'EUR', hideAmountsKey: 'on'}, locked: false, now: now);
    expect(d.money.sub, '•••• · Spent');
    expect(jsonEncode(d.toJson()), isNot(contains('310')));
  });

  test('with the app lock on the widget shows nothing personal', () async {
    final d = await buildTodayWidget(db, settings: const {'currency': 'EUR'}, locked: true, now: now);
    final json = jsonEncode(d.toJson());
    expect(d.events, isEmpty);
    for (final secret in ['Dynamics', 'Hand in report', '310', 'Auditorium']) {
      expect(json, isNot(contains(secret)));
    }
  });

  test('Ember sends the widget its lines once, and again only when they change', () async {
    TodayWidget.debugOverrideAndroid = true;
    addTearDown(() => TodayWidget.debugOverrideAndroid = null);
    TodayWidget.debugReset();
    final sent = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(TodayWidget.channel, (
      call,
    ) async {
      if (call.method == 'update') sent.add(call.arguments as String);
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        TodayWidget.channel,
        null,
      ),
    );
    final settings = AppSettings(db);
    await settings.load();
    await TodayWidget.refresh(db, settings);
    await TodayWidget.refresh(db, settings);
    expect(sent, hasLength(1));
    await db.addTodo('Buy stamps', due: DateTime.now());
    await TodayWidget.refresh(db, settings);
    expect(sent, hasLength(2));
    final j = jsonDecode(sent.last) as Map<String, dynamic>;
    expect(j['tasks'], isA<Map<String, dynamic>>());
    expect(j['locked'], isFalse);
  });

  test('a tapped widget row opens its page, at start and while Ember runs', () async {
    TodayWidget.debugOverrideAndroid = true;
    addTearDown(() => TodayWidget.debugOverrideAndroid = null);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final waiting = <String?>['wallet'];
    messenger.setMockMethodCallHandler(TodayWidget.channel, (call) async {
      if (call.method == 'takeOpen') return waiting.isEmpty ? null : waiting.removeAt(0);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(TodayWidget.channel, null));
    final opened = <String>[];
    TodayWidget.listenOpen(opened.add);
    await Future<void>.delayed(Duration.zero);
    expect(opened, ['wallet']);

    waiting.add('todo');
    await messenger.handlePlatformMessage(
      TodayWidget.channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('onOpen')),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(opened, ['wallet', 'todo']);
  });
}
