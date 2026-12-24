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

  group('ticking off a task on the widget', () {
    late List<(String, Object?)> calls;
    var waiting = '[]';

    setUp(() {
      calls = [];
      waiting = '[]';
      TodayWidget.debugOverrideAndroid = true;
      TodayWidget.debugReset();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(TodayWidget.channel, (call) async {
        calls.add((call.method, call.arguments));
        return call.method == 'ticks' ? waiting : null;
      });
      addTearDown(() {
        TodayWidget.debugOverrideAndroid = null;
        messenger.setMockMethodCallHandler(TodayWidget.channel, null);
      });
    });

    Future<String> gid(String title) async =>
        (await db
                .customSelect('SELECT gid FROM todos WHERE title = ?', variables: [Variable.withString(title)])
                .getSingle())
            .read<String>('gid');

    Future<bool> isDone(String title) async =>
        (await (db.select(db.todos)..where((t) => t.title.equals(title))).get()).first.done;

    test('the widget gets the tasks due today by sync id, and none when locked', () async {
      final d = await buildTodayWidget(db, settings: const {}, locked: false, now: now);
      expect(d.toJson()['todo'], [
        {'id': await gid('Hand in report'), 'n': 1, 't': 'Hand in report'},
        {'id': await gid('Call the bank'), 'n': 2, 't': 'Call the bank'},
      ]);
      final locked = await buildTodayWidget(db, settings: const {}, locked: true, now: now);
      expect(locked.toJson().containsKey('todo'), isFalse);
    });

    test('a tick makes the task done, and is forgotten only after the new lines went out', () async {
      final settings = AppSettings(db);
      await settings.load();
      waiting = jsonEncode([
        {'gid': await gid('Hand in report'), 'done': true, 'at': 100},
        {'gid': 'deleted-meanwhile', 'done': true, 'at': 200},
      ]);
      await TodayWidget.takeTicks(db, settings);
      expect(await isDone('Hand in report'), isTrue);
      expect(await isDone('Call the bank'), isFalse);
      expect(calls.map((c) => c.$1), ['ticks', 'update', 'ticksDone']);
      expect(calls.last.$2, 200);
    });

    test('Undo on the widget makes it open again', () async {
      final settings = AppSettings(db);
      await settings.load();
      final id = (await (db.select(db.todos)..where((t) => t.title.equals('Call the bank'))).getSingle()).id;
      await db.setTodoDone(id, true);
      waiting = jsonEncode([
        {'gid': await gid('Call the bank'), 'done': false, 'at': 100},
      ]);
      await TodayWidget.takeTicks(db, settings);
      expect(await isDone('Call the bank'), isFalse);
    });

    test('a repeating task ticked once gets one next copy, also when two triggers come at once', () async {
      final settings = AppSettings(db);
      await settings.load();
      await db.addTodo('Water plants', due: DateTime.now(), repeat: 'weekly');
      waiting = jsonEncode([
        {'gid': await gid('Water plants'), 'done': true, 'at': 100},
      ]);
      await Future.wait([TodayWidget.takeTicks(db, settings), TodayWidget.takeTicks(db, settings)]);
      final all = await (db.select(db.todos)..where((t) => t.title.equals('Water plants'))).get();
      expect(all.map((t) => t.done), unorderedEquals([true, false]));
    });

    test('nothing ticked: nothing is sent', () async {
      final settings = AppSettings(db);
      await settings.load();
      await TodayWidget.takeTicks(db, settings);
      expect(calls.map((c) => c.$1), ['ticks']);
    });
  });
}
