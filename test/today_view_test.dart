import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/calendar_model.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/ember_mascot.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/today_model.dart';
import 'package:hub/shell/today_view.dart';

import 'flows_test.dart' show configName, configs, settle;

/// A Thursday.
final _day = DateTime(2026, 12, 10);
DateTime _at(int h, [int m = 0, int days = 0]) => DateTime(2026, 12, 10 + days, h, m);

Occurrence _event(String title, DateTime start, DateTime end, {bool allDay = false}) => Occurrence(
  Event(
    id: 1,
    calendarId: 1,
    title: title,
    location: '',
    notes: '',
    start: start,
    end: end,
    allDay: allDay,
    repeat: 'none',
  ),
  start,
  end,
  Colors.green,
);

var _ids = 0;
Todo _task(String title, {DateTime? due, DateTime? remindAt, bool important = false, String repeat = 'none'}) => Todo(
  id: ++_ids,
  title: title,
  details: '',
  due: due,
  done: false,
  important: important,
  remindAt: remindAt,
  createdAt: _day,
  repeat: repeat,
);

DayPlan _plan(DateTime now, {List<Occurrence> events = const [], List<Todo> todos = const []}) =>
    DayPlan.of(now: now, occurrences: events, todos: todos);

List<String> _names(List<DayRow> rows) => [for (final r in rows) r.free ?? r.item!.title];

void main() {
  final haircut = _event('Haircut', _at(10), _at(10, 45));
  final standUp = _event('Team stand-up', _at(11), _at(11, 30));
  final callHome = _event('Call home', _at(20), _at(20, 30));

  group('the day', () {
    test('past, next, free time and evening', () {
      final d = _plan(
        _at(10, 52),
        events: [haircut, standUp, callHome],
        todos: [
          _task('Submit report', due: _day),
          _task('Pay rent', due: _day, remindAt: _at(18)),
        ],
      );
      expect([for (final i in d.past) i.title], ['Haircut']);
      expect(_names(d.soon), ['Team stand-up', '6½ hours free', 'Pay rent', 'Call home']);
      expect([for (final t in d.anytime) t.title], ['Submit report']);
      expect(d.foldedCount, 0);
      expect(d.nextDay, isNull);
      expect(d.summary, 'Team stand-up in 8 minutes, then free until 18:00.');
    });

    test('a task whose reminder has gone by stays open, not among what is done', () {
      final d = _plan(
        _at(19),
        todos: [_task('Pay rent', due: _day, remindAt: _at(18))],
      );
      expect(d.past, isEmpty);
      expect(d.ahead, isEmpty);
      expect(d.anytime.single.title, 'Pay rent');
      expect(d.summary, 'Nothing planned today, 1 task to do.');
    });

    test('a busy day folds what does not fit, but never a single row', () {
      Occurrence e(int h) => _event('E$h', _at(h), _at(h, 45));
      final five = _plan(
        _at(14, 20),
        events: [
          for (final h in [15, 16, 17, 18, 19]) e(h),
        ],
      );
      expect(five.foldedCount, 0);
      final six = _plan(
        _at(14, 20),
        events: [
          for (final h in [15, 16, 17, 18, 19, 20]) e(h),
        ],
      );
      expect(_names(six.soon), ['E15', 'E16', 'E17', 'E18']);
      expect(_names(six.folded), ['E19', 'E20']);
      expect(six.foldedLabel, '2 more tonight');
    });

    test('an event under way is on, and free time counts from its end', () {
      final d = _plan(_at(11, 10), events: [standUp, callHome]);
      expect(d.ongoing.single.title, 'Team stand-up');
      expect(_names(d.soon), ['8½ hours free', 'Call home']);
      expect(d.summary, 'Team stand-up until 11:30.');
    });

    test('an event over midnight counts from midnight today, and one ending tomorrow has no time today', () {
      final night = _event('Night train', _at(22, 0, -1), _at(6));
      final d = _plan(_at(5), events: [night]);
      expect(d.ongoing.single.at, _day);
      final party = _plan(_at(23), events: [_event('Party', _at(21), _at(2, 0, 1))]);
      expect(party.summary, 'Party for the rest of the day.');
    });

    test('an empty day names the next event and two tasks that fit, never a repeating one', () {
      final d = _plan(
        _at(10, 52),
        events: [_event('Shift', _at(9, 0, 1), _at(12, 30, 1))],
        todos: [
          _task('Water plants', due: _at(0, 0, 1), repeat: 'weekly'),
          _task('Gift'),
          _task('Past exam', due: _at(0, 0, 3)),
          _task('Tidy'),
        ],
      );
      expect(d.nothingTimed, isTrue);
      expect(d.nextDay!.event.title, 'Shift');
      expect([for (final t in d.ideas) t.title], ['Past exam', 'Gift']);
      expect(d.summary, 'Nothing planned today.');
    });

    test('all-day events stay off the line', () {
      final d = _plan(_at(9), events: [_event('Exam week', _day, addDays(_day, 1), allDay: true)]);
      expect(d.nothingTimed, isTrue);
      expect(d.allDay.single.event.title, 'Exam week');
    });
  });

  group('the money line', () {
    Entry spent(int cents, int day) => Entry(
      id: day,
      amountCents: cents,
      kind: EntryKind.expense,
      category: 'Groceries',
      note: '',
      account: '',
      date: DateTime(2026, 12, day, 12),
      source: 'manual',
      currency: 'EUR',
      counterparty: '',
      categoryLocked: false,
    );
    test('safe to spend, spent, past the budget and without one', () {
      expect(moneyLine([spent(10000, 2)], const [], 32000, 'EUR', _at(12)), '€10.00 safe to spend today');
      expect(moneyLine([spent(10000, 2), spent(5000, 10)], const [], 32000, 'EUR', _at(12)), 'Today’s share is spent');
      expect(moneyLine([spent(40000, 2)], const [], 32000, 'EUR', _at(12)), '€80.00 over this month’s budget');
      expect(moneyLine([spent(10000, 2)], const [], null, 'EUR', _at(12)), '€100.00 spent this month');
    });
  });

  Future<(AppDatabase, AppSettings)> pump(
    WidgetTester t,
    (Size, bool, double) c,
    DateTime now,
    Future<void> Function(AppDatabase db, int calendar) fill,
  ) async {
    t.view.physicalSize = c.$1;
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = c.$3;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await t.runAsync(() async {
      await settings.load();
      await db.delete(db.todos).go();
      await db.delete(db.events).go();
      await settings.setRaw('wallet.target', '64000');
      await fill(db, (await db.allCalendars().get()).first.id);
    });
    await t.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          theme: buildTheme(c.$2 ? Brightness.dark : Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 72, 16, 80),
              child: TodayView(now: now, name: 'Alex', onTasks: () {}, onWallet: () {}),
            ),
          ),
        ),
      ),
    );
    await settle(t);
    return (db, settings);
  }

  Future<void> close(WidgetTester t, AppDatabase db) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 15));
    await t.runAsync(db.close);
  }

  Future<void> Function(AppDatabase, int) events(List<(String, DateTime, DateTime)> list) => (db, cal) async {
    for (final (title, start, end) in list) {
      await db.saveEvent(
        EventsCompanion.insert(calendarId: cal, title: title, start: start, end: end, remindMinutes: const Value(null)),
      );
    }
  };

  for (final c in configs) {
    testWidgets('a busy day fits and unfolds, ${configName(c)}', (t) async {
      final (db, _) = await pump(t, c, _at(14, 20), (db, cal) async {
        await events([
          ('Shift', _at(9), _at(12)),
          ('Lunch with Sam', _at(12, 30), _at(13, 15)),
          ('Team stand-up', _at(13, 30), _at(14)),
          ('A very long session title that cannot possibly fit on one line', _at(15), _at(16, 30)),
          ('Project meeting', _at(16, 45), _at(17, 30)),
          ('Gym', _at(19), _at(20)),
          ('Call home', _at(20, 30), _at(21)),
          ('Pack', _at(21, 30), _at(22)),
        ])(db, cal);
        await db.addTodo('Pay rent', due: _day, remindAt: _at(18));
        await db.addTodo('Submit report', due: _day);
      });
      expect(find.text('Lunch with Sam'), findsNothing);
      await t.tap(find.text('3 done'));
      await settle(t);
      expect(find.text('Lunch with Sam'), findsOneWidget);
      await t.ensureVisible(find.text('2 more tonight'));
      await t.tap(find.text('2 more tonight'));
      await settle(t);
      expect(find.text('Pack'), findsOneWidget);
      expect(find.byType(EmberMascot), findsOneWidget);
      expect(t.takeException(), isNull);
      await close(t, db);
    });

    testWidgets('an empty day offers a task for today, with undo, ${configName(c)}', (t) async {
      final (db, _) = await pump(t, c, _at(10, 52), (db, cal) async {
        await events([('Shift', _at(9, 0, 1), _at(12, 0, 1))])(db, cal);
        await db.addTodo('Buy a gift');
      });
      expect(find.text('Free all day'), findsOneWidget);
      expect(find.text('Shift at 09:00'), findsOneWidget);
      await t.ensureVisible(find.text('Do today'));
      await t.tap(find.text('Do today'));
      await settle(t);
      expect((await t.runAsync(() => db.select(db.todos).getSingle()))!.due, _day);
      expect(find.text('Could do today'), findsNothing);
      await t.tap(find.text('Undo'));
      await settle(t);
      expect((await t.runAsync(() => db.select(db.todos).getSingle()))!.due, isNull);
      expect(t.takeException(), isNull);
      await close(t, db);
    });
  }

  testWidgets('ticking a task on the line marks it done, and amounts can be hidden', (t) async {
    final (db, settings) = await pump(t, configs.first, _at(10, 52), (db, _) async {
      await db.addTodo('Pay rent', due: _day, remindAt: _at(18));
    });
    expect(find.textContaining('safe to spend today'), findsOneWidget);
    await t.runAsync(() => settings.setHideAmounts(true));
    await settle(t);
    expect(find.text('•••• safe to spend today'), findsOneWidget);
    await t.runAsync(() => settings.setHideAmounts(false));
    await t.tap(find.bySemanticsLabel('Mark Pay rent done'));
    await settle(t);
    expect((await t.runAsync(() => db.select(db.todos).getSingle()))!.done, isTrue);
    await close(t, db);
  });
}
