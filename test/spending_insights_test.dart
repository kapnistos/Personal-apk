import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/category_page.dart';
import 'package:hub/apps/wallet/insights_page.dart';
import 'package:hub/apps/wallet/merchant_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/spending_insights.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

var _id = 0;

/// A chart by the start of what it reads out (the rest lists its numbers).
Finder _semantics(String label) =>
    find.byWidgetPredicate((w) => w is Semantics && (w.properties.label?.startsWith(label) ?? false));

Entry _e(
  int cents,
  DateTime date, {
  String category = 'Groceries',
  String counterparty = '',
  String note = '',
  EntryKind kind = EntryKind.expense,
}) => Entry(
  id: ++_id,
  amountCents: cents,
  kind: kind,
  category: category,
  note: note,
  account: 'Demo Bank',
  date: date,
  currency: 'EUR',
  counterparty: counterparty,
  source: 'enablebanking',
  categoryLocked: false,
);

/// Three quiet months, then March with a jump in eating out and one large payment at a cafe.
List<Entry> _history() {
  final out = <Entry>[];
  for (final m in [12, 13, 14]) {
    final month = DateTime(2025, m);
    out.add(_e(20000, DateTime(month.year, month.month, 3), counterparty: 'Market'));
    out.add(_e(1000, DateTime(month.year, month.month, 5), category: 'Eating out', counterparty: 'Cafe'));
    out.add(_e(400, DateTime(month.year, month.month, 9), category: 'Eating out', counterparty: 'Cafe'));
    out.add(_e(300000, DateTime(month.year, month.month, 1), category: 'Salary', kind: EntryKind.income));
  }
  // March, up to the 15th.
  out.add(_e(9000, DateTime(2026, 3, 2), counterparty: 'Market'));
  out.add(_e(400, DateTime(2026, 3, 3), category: 'Eating out', counterparty: 'Cafe'));
  out.add(_e(6000, DateTime(2026, 3, 10), category: 'Eating out', counterparty: 'Cafe'));
  out.add(_e(50000, DateTime(2026, 3, 11), category: 'Transfer', kind: EntryKind.transfer));
  out.add(_e(300000, DateTime(2026, 3, 1), category: 'Salary', kind: EntryKind.income));
  return out;
}

/// Made-up demo data for the widget tests, around the running month.
Future<void> _seed(AppDatabase db) async {
  final now = DateTime.now();
  Future<void> e(int cents, String cat, String who, DateTime d, {String source = 'enablebanking'}) => db.addEntry(
    EntriesCompanion.insert(
      amountCents: cents,
      kind: EntryKind.expense,
      category: cat,
      note: Value(who),
      counterparty: Value(who),
      account: const Value('Demo Bank'),
      source: Value(source),
      date: d,
    ),
  );
  for (final back in [0, 1, 2, 3]) {
    final m = DateTime(now.year, now.month - back);
    await db.addEntry(
      EntriesCompanion.insert(
        amountCents: 250000,
        kind: EntryKind.income,
        category: 'Salary',
        note: const Value('Salary'),
        date: DateTime(m.year, m.month, 1, 8),
      ),
    );
    await e(4321, 'Groceries', 'Corner Market', DateTime(m.year, m.month, 1, 18));
    await e(1999, 'Eating out', 'Pizza Place', DateTime(m.year, m.month, 1, 20));
    await e(2450, 'Transport', 'City Transit', DateTime(m.year, m.month, 1, 7));
    await e(3600, 'Shopping', 'Book Shop', DateTime(m.year, m.month, 1, 12));
    await e(1200, 'Health', 'Pharmacy', DateTime(m.year, m.month, 1, 11));
    await e(900, 'Entertainment', 'Cinema', DateTime(m.year, m.month, 1, 21));
    await e(700, 'Utilities', 'Water Co', DateTime(m.year, m.month, 1, 6));
    if (back == 0) await e(12900, 'Eating out', 'Pizza Place', DateTime(m.year, m.month, 1, 22));
  }
}

Future<void> _loadFonts() async {
  final inter = FontLoader('Inter');
  for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold']) {
    inter.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$w.otf').readAsBytesSync())));
  }
  await inter.load();
}

void main() {
  group('spending insights', () {
    final now = DateTime(2026, 3, 15, 12);
    final entries = _history();

    test('who counts as spending and how merchants group', () {
      expect(isSpending(_e(1, now)), isTrue);
      expect(isSpending(_e(1, now, kind: EntryKind.subscription)), isTrue);
      expect(isSpending(_e(1, now, kind: EntryKind.tax)), isTrue);
      expect(isSpending(_e(1, now, kind: EntryKind.income)), isFalse);
      expect(isSpending(_e(1, now, kind: EntryKind.transfer)), isFalse);
      expect(
        merchantKey(_e(1, now, counterparty: 'ALBERT  Heijn!')),
        merchantKey(_e(1, now, counterparty: 'albert heijn')),
      );
      expect(merchantName(_e(1, now, note: 'Card payment')), 'Card payment');
      expect(merchantKey(_e(1, now)), '');
    });

    test('pace, categories, weekdays and the calendar', () {
      final d = SpendingInsights.compute(entries, DateTime(2026, 3), now: now);
      expect(d.daysInMonth, 31);
      expect(d.daysSoFar, 15);
      expect(d.cumulative, hasLength(15));
      expect(d.cumulative[0], 0);
      expect(d.cumulative[1], 9000);
      expect(d.spent, 15400);
      expect(d.lastCumulative, hasLength(28));
      expect(d.lastSameDay, 21400);
      expect(d.daily[9], 6000);
      expect(d.byWeekday.fold<int>(0, (a, b) => a + b), d.spent);
      expect(d.byWeekday[DateTime(2026, 3, 10).weekday - 1], 6400); // the 3rd and the 10th are both Tuesdays
      expect(d.firstWeekday, DateTime(2026, 3).weekday - 1);
      expect(d.noSpendDays, 12);
      expect(d.categories.map((c) => c.category), ['Groceries', 'Eating out']);
      expect(d.categories.fold<double>(0, (a, c) => a + c.share), closeTo(1, 1e-9));
      expect(d.biggest.first.amountCents, 9000);
      expect(d.onDay(10).single.amountCents, 6000);
      expect(d.onDay(4), isEmpty);
      // Transfers and income never show up.
      expect(d.monthEntries.any((e) => !isSpending(e)), isFalse);
    });

    test('a future month is empty and a past month runs to its end', () {
      expect(SpendingInsights.compute(entries, DateTime(2026, 4), now: now).daysSoFar, 0);
      final feb = SpendingInsights.compute(entries, DateTime(2026, 2), now: now);
      expect(feb.daysSoFar, 28);
      expect(feb.cumulative.last, 21400);
      expect(feb.lastCumulative.last, 21400);
    });

    test('merchants with their history', () {
      final d = SpendingInsights.compute(entries, DateTime(2026, 3), now: now);
      final market = d.merchants.firstWhere((m) => m.name == 'Market');
      expect(market.monthCents, 9000);
      expect(market.monthCount, 1);
      expect(market.count, 4);
      expect(market.total, 69000);
      expect(market.average, 17250);
      expect(market.firstSeen, DateTime(2025, 12, 3));
      expect(market.lastSeen, DateTime(2026, 3, 2));
      expect(market.monthly, hasLength(12));
      expect(market.monthly.last, 9000);
      expect(market.monthly[10], 20000);
      expect(market.category, 'Groceries');
      expect(merchantStats(entries, 'nobody', DateTime(2026, 3)), isNull);
    });

    test('unusual spending and the payment far above the usual', () {
      final d = SpendingInsights.compute(entries, DateTime(2026, 3), now: now);
      final cat = d.unusual.where((u) => u.kind == UnusualKind.category).single;
      expect(cat.label, 'Eating out');
      expect(cat.cents, 6400);
      expect(cat.usualCents, 1400);
      final merchant = d.unusual.where((u) => u.kind == UnusualKind.merchant).single;
      expect(merchant.label, 'Cafe');
      final tx = d.unusual.where((u) => u.kind == UnusualKind.transaction).single;
      expect(tx.entry!.amountCents, 6000);
      expect(tx.usualCents, 400);
      expect(tx.ratio, 15);
      // Groceries at 9000 against a usual 20000 is lower, not unusual.
      expect(d.unusual.any((u) => u.label == 'Groceries' || u.label == 'Market'), isFalse);
    });

    test('plain highlights', () {
      final d = SpendingInsights.compute(entries, DateTime(2026, 3), now: now);
      expect(d.highlights, contains('€60.00 less spent than by this day last month'));
      expect(d.highlights, contains('Eating out is already 357% above your usual month'));
      // A finished month can be lower than usual.
      final quiet = [
        ...entries.where((e) => e.date.isBefore(DateTime(2026))),
        _e(16000, DateTime(2026, 1, 3), counterparty: 'Market'),
        _e(1400, DateTime(2026, 1, 5), category: 'Eating out', counterparty: 'Cafe'),
      ];
      final jan = SpendingInsights.compute(quiet, DateTime(2026, 1), now: now);
      expect(jan.highlights, contains('Groceries are 20% lower than your usual month'));
      expect(jan.highlights.length, lessThanOrEqualTo(4));
      for (final h in [...d.highlights, ...jan.highlights]) {
        expect(h, isNot(contains('!')));
      }
    });

    test('top categories fold the rest into one slice', () {
      final many = [
        for (final (i, c) in ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H'].indexed)
          _e(1000 * (10 - i), DateTime(2026, 3, 2), category: c),
      ];
      final d = SpendingInsights.compute(many, DateTime(2026, 3), now: now);
      final top = d.topShares();
      expect(top, hasLength(6));
      expect(top.last.isRest, isTrue);
      expect(top.last.cents, 3000 + 4000 + 5000);
      expect(top.fold<int>(0, (a, s) => a + s.cents), d.spent);
      // Six or fewer categories are shown as they are.
      expect(SpendingInsights.compute(entries, DateTime(2026, 3), now: now).topShares(), hasLength(2));
    });

    test('detected transfers can be left out', () {
      final market = entries.firstWhere((e) => e.date == DateTime(2026, 3, 2));
      final d = SpendingInsights.compute(entries, DateTime(2026, 3), now: now, excludeIds: {market.id});
      expect(d.spent, 6400);
    });

    test('twelve months of a category with its average', () {
      final h = spendHistory(entries, DateTime(2026, 3), (e) => e.category == 'Eating out');
      expect(h.monthly, hasLength(12));
      expect(h.monthCents, 6400);
      // Three months of history, not eleven: averages only cover months the data has.
      expect(h.average, 1400);
      expect(h.monthAt(11), DateTime(2026, 3));
      expect(h.monthAt(0), DateTime(2025, 4));
      expect(h.entriesIn(DateTime(2026, 3)), hasLength(2));
      expect(h.entries.first.date, DateTime(2026, 3, 10));
    });

    test('short money for chart labels', () {
      expect(shortMoney(4500, 'EUR'), '€45');
      expect(shortMoney(4550, 'EUR'), '€45.50');
      expect(shortMoney(123400, 'EUR'), '€1.2k');
      expect(shortMoney(2500000, 'EUR'), '€25k');
    });
  });

  test('setting a merchant category moves synced payments and adds a rule', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    Future<int> add(String who, {String source = 'enablebanking', bool locked = false, String cat = 'Other'}) =>
        db.addEntry(
          EntriesCompanion.insert(
            amountCents: 500,
            kind: EntryKind.expense,
            category: cat,
            counterparty: Value(who),
            source: Value(source),
            categoryLocked: Value(locked),
            date: DateTime(2026, 3, 2),
          ),
        );
    final synced = await add('Corner Bakery');
    final again = await add('CORNER bakery');
    final manual = await add('Corner Bakery', source: 'manual');
    final locked = await add('Corner Bakery', locked: true);
    final other = await add('Bakery Street');
    final changed = await applyMerchantCategory(
      db,
      name: 'Corner Bakery',
      key: merchantKey(_e(1, DateTime(2026), counterparty: 'Corner Bakery')),
      category: 'Groceries',
    );
    expect(changed, 2);
    final rows = {for (final e in await db.select(db.entries).get()) e.id: e.category};
    expect(rows[synced], 'Groceries');
    expect(rows[again], 'Groceries');
    expect(rows[manual], 'Other');
    expect(rows[locked], 'Other');
    expect(rows[other], 'Other');
    final rules = await db.select(db.categoryRules).get();
    expect(rules.single.pattern, 'Corner Bakery');
    expect(rules.single.category, 'Groceries');
    expect(rules.single.fromOverride, isTrue);
    // Doing it again keeps one rule.
    await applyMerchantCategory(db, name: 'Corner Bakery', key: 'corner bakery', category: 'Shopping');
    expect(await db.select(db.categoryRules).get(), hasLength(1));
  });

  group('insights pages', () {
    setUpAll(_loadFonts);
    for (final size in const [Size(360, 740), Size(320, 568)]) {
      for (final b in Brightness.values) {
        final tag = '${size.width.toInt()}x${size.height.toInt()} ${b.name}';

        Future<AppDatabase> pump(WidgetTester tester, Widget page) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final settings = AppSettings(db);
          await tester.runAsync(() async {
            await settings.load();
            await _seed(db);
          });
          await tester.pumpWidget(
            Hub(
              db: db,
              settings: settings,
              child: MaterialApp(theme: buildTheme(b), home: page),
            ),
          );
          return db;
        }

        Future<void> settle(WidgetTester tester) async {
          for (var i = 0; i < 3; i++) {
            await tester.pump(const Duration(milliseconds: 150));
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          }
          await tester.pump(const Duration(milliseconds: 400));
        }

        Future<void> tap(WidgetTester tester, Finder f) async {
          await tester.ensureVisible(f.first);
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(f.first);
          await settle(tester);
        }

        Future<void> scrollTo(WidgetTester tester, Finder f) async {
          final list = find
              .byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down)
              .hitTestable()
              .first;
          for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
            await tester.drag(list, const Offset(0, -200));
            await tester.pump(const Duration(milliseconds: 50));
          }
          await tester.scrollUntilVisible(f.first, 150, scrollable: list, maxScrolls: 60);
          await settle(tester);
        }

        Future<void> close(WidgetTester tester, AppDatabase db) async {
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 15));
          await tester.runAsync(db.close);
        }

        testWidgets('insights page $tag', (tester) async {
          final db = await pump(tester, const InsightsPage());
          await settle(tester);
          expect(find.textContaining('This month'), findsWidgets);

          // Drag across the running total to read a day.
          final chart = find.text('Touch the chart to read a day');
          expect(chart, findsOneWidget);
          await tester.tapAt(tester.getCenter(chart) + const Offset(0, 80));
          await tester.pump();

          // A category row opens its page.
          await scrollTo(tester, find.text('Eating out'));
          await tap(tester, find.text('Eating out'));
          expect(find.text('Last 12 months'), findsOneWidget);
          expect(find.textContaining('Transactions in'), findsOneWidget);
          await tester.pageBack();
          await settle(tester);

          // The "Other" slice opens the smaller categories in place.
          await scrollTo(tester, find.text('Other'));
          await tap(tester, find.text('Other'));
          expect(find.text('Utilities'), findsWidgets);

          // A day in the calendar lists what was spent.
          final dayOne = find.descendant(of: find.byType(AspectRatio), matching: find.text('1'));
          await scrollTo(tester, dayOne);
          await tap(tester, dayOne);
          expect(find.textContaining('spent'), findsWidgets);
          expect(find.text('Pizza Place'), findsWidgets);
          await tester.tapAt(const Offset(10, 10));
          await settle(tester);

          // The large pizza order stands out against the usual.
          await scrollTo(tester, find.text('By weekday'));
          await scrollTo(tester, find.text('Biggest purchases'));
          await scrollTo(tester, find.text('Worth a look'));
          expect(find.text('Nothing out of the ordinary this month.'), findsNothing);

          // A previous month loads its own figures.
          await tester.drag(
            find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first,
            const Offset(0, 6000),
          );
          await settle(tester);
          await tap(tester, find.byTooltip('Previous month'));
          expect(find.text('Categories'), findsWidgets);
          await close(tester, db);
        });

        testWidgets('donut tap and merchants $tag', (tester) async {
          final db = await pump(tester, const InsightsPage());
          await settle(tester);
          // Tap the top of the ring: the largest slice, eating out.
          final ring = _semantics('Spending by category');
          await scrollTo(tester, ring);
          await tester.tapAt(tester.getTopLeft(ring) + const Offset(96, 10));
          await settle(tester);
          expect(find.text('Last 12 months'), findsOneWidget);
          await tester.pageBack();
          await settle(tester);

          await scrollTo(tester, find.text('Corner Market'));
          await tap(tester, find.text('Corner Market'));
          expect(find.text('Overall'), findsOneWidget);
          await scrollTo(tester, find.text('First seen'));
          await scrollTo(tester, find.text('Change it for all past and future payments'));
          await tap(tester, find.text('Change it for all past and future payments'));
          await scrollTo(tester, find.text('Health'));
          await tap(tester, find.text('Health').last);
          final rules = await tester.runAsync(() => db.select(db.categoryRules).get());
          expect(rules!.single.category, 'Health');
          await close(tester, db);
        });

        testWidgets('category and merchant pages $tag', (tester) async {
          final now = DateTime.now();
          final db = await pump(tester, CategoryPage(category: 'Groceries', month: DateTime(now.year, now.month)));
          await settle(tester);
          expect(find.text('Groceries'), findsWidgets);
          expect(find.text('Corner Market'), findsWidgets);
          // Pick an older month on the chart.
          final chart = _semantics('Spending per month for the last 12 months');
          final said = tester.widget<Semantics>(chart).properties.label!;
          expect(said, contains('average'), reason: 'the chart reads its months and average');
          await tester.tapAt(tester.getCenter(chart) - Offset(tester.getSize(chart).width / 2 - 8, 0));
          await settle(tester);
          expect(find.text('Nothing in this month.'), findsOneWidget);
          await close(tester, db);

          final db2 = await pump(
            tester,
            MerchantPage(merchantKey: 'pizza place', name: 'Pizza Place', month: DateTime(now.year, now.month)),
          );
          await settle(tester);
          expect(find.text('Pizza Place'), findsWidgets);
          await scrollTo(tester, find.text('Average payment'));
          await scrollTo(tester, find.byType(EntryTile));
          await tap(tester, find.byType(EntryTile));
          expect(find.byType(BottomSheet), findsOneWidget);
          await close(tester, db2);
        });
      }
    }

    testWidgets('wallet menu opens insights', (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final settings = AppSettings(db);
      await tester.runAsync(settings.load);
      await tester.pumpWidget(
        Hub(
          db: db,
          settings: settings,
          child: MaterialApp(theme: buildTheme(Brightness.light), home: const WalletPage()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byTooltip('More'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.tap(find.text('Insights').last);
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      expect(find.byType(InsightsPage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 15));
      await tester.runAsync(db.close);
    });
  });
}
