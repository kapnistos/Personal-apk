import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/analysis_page.dart';
import 'package:hub/apps/wallet/goals_page.dart';
import 'package:hub/apps/wallet/investing_page.dart';
import 'package:hub/apps/wallet/savings_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _show(
  WidgetTester t,
  Widget page,
  Future<void> Function(AppDatabase db) body, {
  Future<void> Function(AppDatabase db)? seed,
  Size size = const Size(420, 1600),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final settings = AppSettings(db);
  await t.runAsync(() async {
    await settings.load();
    await seed?.call(db);
  });
  await t.pumpWidget(
    Hub(
      db: db,
      settings: settings,
      child: MaterialApp(theme: buildTheme(Brightness.light), home: page),
    ),
  );
  await _settle(t);
  await body(db);
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 5));
  await t.runAsync(db.close);
}

/// A page with one button that opens [open].
Widget _opener(void Function(BuildContext context) open) => Builder(
  builder: (context) => Scaffold(
    body: TextButton(onPressed: () => open(context), child: const Text('open')),
  ),
);

final _goal = SavingsGoal(
  id: 1,
  name: 'Bike',
  targetCents: 150000,
  deadline: null,
  color: goalColors.first,
  archived: false,
  createdAt: DateTime(2026),
  purpose: 'savings',
  icon: '',
  link: '',
  note: '',
);

void main() {
  group('on a 320 px phone with the keyboard open', () {
    Future<void> check(WidgetTester t, void Function(BuildContext) open, String button) =>
        _show(t, _opener(open), (_) async {
          await t.tap(find.text('open'));
          await _settle(t);
          t.view.viewInsets = const FakeViewPadding(bottom: 270);
          await _settle(t);
          expect(t.takeException(), isNull);
          await t.ensureVisible(find.text(button).last);
          await _settle(t);
          // Above the keyboard, so it can be tapped.
          expect(t.getRect(find.text(button).last).bottom, lessThan(568 - 270));
          expect(t.takeException(), isNull);
        }, size: const Size(320, 568));

    testWidgets('a savings goal can be edited and saved', (t) => check(t, (c) => editGoal(c, goal: _goal), 'Save'));
    testWidgets('a purchase can be edited and saved', (t) => check(t, (c) => editPurchaseGoal(c, goal: _goal), 'Save'));
    testWidgets('money can be added', (t) => check(t, (c) => moveMoney(c, _goal, deposit: false), 'Take out'));
  });

  for (final (name, open) in [('savings goal', showGoal), ('purchase goal', showPurchaseGoal)]) {
    testWidgets('a removed move of a $name comes back as the same one', (t) async {
      Future<List<String>> moves(AppDatabase db) async => [
        for (final r in (await t.runAsync(() => db.customSelect('SELECT gid, note FROM savings_moves').get()))!)
          '${r.read<String>('gid')} ${r.read<String>('note')}',
      ];
      await _show(
        t,
        _opener((c) => open(c, _goal)),
        (db) async {
          final before = await moves(db);
          await t.tap(find.text('open'));
          await _settle(t);
          await t.tap(find.byTooltip('Remove'));
          await _settle(t);
          expect(await moves(db), isEmpty);
          await t.tap(find.text('Undo'));
          await _settle(t);
          expect(await moves(db), before);
          expect(find.text('Undo'), findsNothing);
          expect(find.byTooltip('Remove'), findsOneWidget);
        },
        seed: (db) async {
          await db.into(db.savingsGoals).insert(_goal);
          await db.addMove(1, 5000, note: 'Birthday');
        },
      );
    });
  }

  test('a running month is held against as many days of the one before', () {
    DateTime end(DateTime month, DateTime now) => comparableEnd(month, now);
    expect(end(DateTime(2026, 11), DateTime(2026, 11, 10, 9)), DateTime(2026, 10, 11));
    expect(end(DateTime(2026, 1), DateTime(2026, 1, 1)), DateTime(2025, 12, 2));
    // Over, or on its last day: all of it.
    expect(end(DateTime(2026, 10), DateTime(2026, 11, 10)), DateTime(2026, 10));
    expect(end(DateTime(2026, 11), DateTime(2026, 11, 30, 23)), DateTime(2026, 11));
    // February is shorter.
    expect(end(DateTime(2026, 3), DateTime(2026, 3, 30)), DateTime(2026, 3));
  });

  testWidgets('Analysis leaves later days of last month out of the comparison', (t) async {
    final now = DateTime.now();
    final month = DateTime(now.year, now.month), prev = DateTime(now.year, now.month - 1);
    final end = comparableEnd(month, now);
    await _show(
      t,
      const AnalysisPage(),
      (_) async {
        expect(find.textContaining('+0% vs'), findsOneWidget);
        expect(find.textContaining('Compared with 1'), end == month ? findsNothing : findsOneWidget);
      },
      seed: (db) async {
        for (final (cents, date) in [
          (10000, month),
          (10000, prev),
          // On the last day there is nothing later to leave out.
          if (end.isBefore(month)) (70000, end),
        ]) {
          await db.addEntry(
            EntriesCompanion.insert(amountCents: cents, kind: EntryKind.expense, category: 'Groceries', date: date),
          );
        }
      },
    );
  });

  testWidgets('three decimals are money in a money field, and units or a price in theirs', (t) async {
    await _show(t, _opener((c) => editHolding(c)), (db) async {
      await t.tap(find.text('open'));
      await _settle(t);
      Future<void> type(String label, String text) => t.enterText(find.widgetWithText(TextField, label), text);
      Future<void> save() async {
        await t.tap(find.text('Save'));
        await _settle(t);
      }

      await type('Name', 'World fund');
      await type('Units', '1.500');
      await type('Put in', '1.500');
      // It used to be saved as another price, worked out from the rest.
      await type('Price per unit', 'about 5');
      await save();
      expect(find.text('The price is not a number'), findsOneWidget);
      await type('Price per unit', '1.234,567');
      await save();
      final h = (await t.runAsync(() => db.select(db.holdings).getSingle()))!;
      expect((h.units, h.investedCents, h.price), (1.5, 150000, 1234.567));
    });
  });

  testWidgets('every text on Wallet has a font of the app', (t) async {
    await _show(
      t,
      const WalletPage(),
      (_) async {
        expect(find.text('Net worth'), findsOneWidget);
        for (final w in t.widgetList<RichText>(find.byType(RichText))) {
          // Parts of a line take over the font of the whole.
          final span = w.text as TextSpan;
          expect(span.style?.fontFamily, isNotNull, reason: w.text.toPlainText());
        }
      },
      seed: (db) => db.addEntry(
        EntriesCompanion.insert(
          amountCents: 1000,
          kind: EntryKind.expense,
          category: 'Groceries',
          date: DateTime.now(),
        ),
      ),
    );
  });

  test('what an amount field opens with reads back as the same amount', () {
    for (var cents = 0; cents < 300000; cents += 7) {
      expect(parseMoney(moneyInput(cents)), cents);
      expect(parseMoney((cents / 100).toStringAsFixed(2)), cents);
      expect(parseMoney((-cents / 100).toStringAsFixed(2)), -cents);
      expect(parseMoney((cents / 100).toStringAsFixed(2).replaceAll('.00', '')), cents);
    }
  });
}
