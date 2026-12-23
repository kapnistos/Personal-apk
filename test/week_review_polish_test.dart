import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/core/weekly_review.dart';
import 'package:hub/shell/week_review_page.dart';

Todo _doneTodo(int id, String title, DateTime completedAt) => Todo(
  id: id,
  title: title,
  details: '',
  done: true,
  important: false,
  createdAt: completedAt,
  completedAt: completedAt,
  repeat: 'none',
);

void main() {
  final start = DateTime(2026, 12, 14);
  final end = DateTime(2026, 12, 21);
  final now = DateTime(2026, 12, 20, 12);

  group('formatWeekRecap', () {
    test('formats tasks, habits, and spending vs usual week when visible', () {
      final prevHide = hideMoneyAmounts;
      addTearDown(() => hideMoneyAmounts = prevHide);
      hideMoneyAmounts = true; // Pure helper must obey its own hideAmounts argument.

      final review = WeekReview(
        start: start,
        end: end,
        done: [
          _doneTodo(1, 'Hand in lab report', DateTime(2026, 12, 15, 16)),
          _doneTodo(2, 'Call the dentist', DateTime(2026, 12, 18, 10)),
        ],
        spentCents: 21200,
        usualCents: 26000,
        hasMoney: true,
        habits: const [(name: 'Gym', done: 3, target: 4), (name: 'Read', done: 5, target: 7)],
      );

      final text = formatWeekRecap(review, currency: 'EUR', hideAmounts: false);
      expect(
        text,
        'Your week (14 – 20 December)\n'
        'Tasks done: 2\n'
        'Habits: Gym 3 of 4, Read 5 of 7\n'
        'Spent: €212.00 (usual week €260.00 · 18% less than usual)',
      );
    });

    test('handles same-as-usual, higher spending, missing usual week, and quiet weeks', () {
      final same = WeekReview(start: start, end: end, spentCents: 26500, usualCents: 26000, hasMoney: true);
      expect(
        formatWeekRecap(same, currency: 'EUR', hideAmounts: false),
        contains('Spent: €265.00 (usual week €260.00 · about the same as usual)'),
      );

      final more = WeekReview(start: start, end: end, spentCents: 31200, usualCents: 26000, hasMoney: true);
      expect(
        formatWeekRecap(more, currency: 'EUR', hideAmounts: false),
        contains('Spent: €312.00 (usual week €260.00 · 20% more than usual)'),
      );

      final noUsual = WeekReview(start: start, end: end, spentCents: 9550, hasMoney: true);
      expect(formatWeekRecap(noUsual, currency: 'EUR', hideAmounts: false), endsWith('Spent: €95.50'));

      final quiet = WeekReview(start: DateTime(2026, 11, 30), end: DateTime(2026, 12, 7));
      expect(formatWeekRecap(quiet, currency: 'EUR', hideAmounts: false), 'Your week (30 Nov – 6 Dec)\nTasks done: 0');
    });

    test('masks all monetary amounts as •••• and leaks no numbers when hideAmounts is true', () {
      final review = WeekReview(
        start: start,
        end: end,
        done: [_doneTodo(1, 'Hand in lab report', DateTime(2026, 12, 15, 16))],
        spentCents: 21200,
        usualCents: 26000,
        hasMoney: true,
        habits: const [(name: 'Gym', done: 3, target: 4)],
      );

      final text = formatWeekRecap(review, currency: 'EUR', hideAmounts: true);
      expect(
        text,
        'Your week (14 – 20 December)\n'
        'Tasks done: 1\n'
        'Habits: Gym 3 of 4\n'
        'Spent: •••• (usual week ••••)',
      );
      expect(text, isNot(contains('€')));
      expect(text, isNot(contains('212')));
      expect(text, isNot(contains('260')));
      expect(text, isNot(contains('18%')));
      expect(text, isNot(contains('less than usual')));

      final noUsual = WeekReview(start: start, end: end, spentCents: 21200, hasMoney: true);
      final hiddenNoUsual = formatWeekRecap(noUsual, currency: 'EUR', hideAmounts: true);
      expect(hiddenNoUsual, endsWith('Spent: ••••'));
      expect(hiddenNoUsual, isNot(contains('€')));
      expect(hiddenNoUsual, isNot(contains('212')));
    });
  });

  Future<AppDatabase> seeded() async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.delete(db.entries).go();
    await db.delete(db.habits).go();

    Future<void> done(String title, DateTime when) async {
      final id = await db.addTodo(title);
      await (db.update(
        db.todos,
      )..where((t) => t.id.equals(id))).write(TodosCompanion(done: const Value(true), completedAt: Value(when)));
    }

    await done('Hand in lab report', DateTime(2026, 12, 15, 16));
    await done('Call the dentist', DateTime(2026, 12, 18, 10));

    Future<void> spend(int cents, DateTime d) => db.addEntry(
      EntriesCompanion.insert(amountCents: cents, kind: EntryKind.expense, category: 'Groceries', date: d),
    );
    await spend(12000, DateTime(2026, 12, 15, 12));
    await spend(9200, DateTime(2026, 12, 19, 12));
    await spend(26000, DateTime(2026, 12, 8, 12));

    final gym = await db.saveHabit(
      HabitsCompanion.insert(name: 'Gym', color: 0xFFC96442, days: const Value('1010101')),
    );
    for (final d in [14, 16, 18]) {
      await db.setHabitDone(gym, DateTime(2026, 12, d), true);
    }
    return db;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('WeekReviewPage renders Copy summary button, copies recap, and masks amounts when hidden', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments as Map<dynamic, dynamic>?;
          copiedText = args?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final db = (await tester.runAsync(seeded))!;
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);

    Widget page() => Hub(
      db: db,
      settings: settings,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: WeekReviewPage(key: UniqueKey(), now: now),
      ),
    );

    await tester.pumpWidget(page());
    await settle(tester);

    final copyButton = find.byTooltip('Copy summary');
    expect(copyButton, findsOneWidget);
    expect(find.byIcon(Icons.copy_outlined), findsOneWidget);

    await tester.tap(copyButton);
    await tester.pumpAndSettle();

    expect(find.text('Weekly summary copied'), findsOneWidget);
    expect(copiedText, isNotNull);
    expect(copiedText, contains('Your week (14 – 20 December)'));
    expect(copiedText, contains('Tasks done: 2'));
    expect(copiedText, contains('Habits: Gym 3 of 4'));
    expect(copiedText, contains('€212.00'));
    expect(copiedText, contains('€260.00'));
    expect(copiedText, contains('18% less than usual'));

    copiedText = null;
    await tester.runAsync(() => settings.setRaw(hideAmountsKey, 'on'));
    await tester.pumpWidget(page());
    await settle(tester);

    await tester.tap(find.byTooltip('Copy summary'));
    await tester.pumpAndSettle();

    expect(find.text('Weekly summary copied'), findsOneWidget);
    expect(copiedText, isNotNull);
    expect(copiedText, contains('Spent: •••• (usual week ••••)'));
    expect(copiedText, isNot(contains('€')));
    expect(copiedText, isNot(contains('212')));
    expect(copiedText, isNot(contains('260')));
    expect(copiedText, isNot(contains('18%')));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });
}
