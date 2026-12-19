import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/account_page.dart';
import 'package:hub/apps/wallet/balance_chart.dart';
import 'package:hub/apps/wallet/net_worth_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/fx.dart' show dayKey;
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import 'finance_demo.dart';

/// Made-up accounts: a linked bank with synced balances, a card in the red, and the demo broker.
Future<Map<String, int>> _seed(AppDatabase db) async {
  final now = DateTime.now();
  await seedFinanceDemo(db, now: now);
  final bankLink = (await db.select(db.finConnections).get()).firstWhere((c) => c.institution == 'Demo Bank');
  final bank = await db
      .into(db.accounts)
      .insert(
        AccountsCompanion.insert(
          name: 'Demo Bank',
          color: 0xFF3A78C9,
          number: const Value('4821'),
          balanceCents: const Value(254300),
          balanceAt: Value(now.subtract(const Duration(hours: 2))),
          provider: const Value('enablebanking'),
          connectionId: Value(bankLink.id),
          syncedAt: Value(now.subtract(const Duration(hours: 2))),
        ),
      );
  final card = await db
      .into(db.accounts)
      .insert(
        AccountsCompanion.insert(
          name: 'Card Two',
          color: 0xFF7A5BC0,
          kind: const Value('card'),
          balanceCents: const Value(-32050),
          balanceAt: Value(now.subtract(const Duration(days: 20))),
        ),
      );
  Future<void> e(EntryKind k, int cents, String cat, String note, DateTime d, [String account = 'Demo Bank']) =>
      db.addEntry(
        EntriesCompanion.insert(
          amountCents: cents,
          kind: k,
          category: cat,
          note: Value(note),
          account: Value(account),
          date: d,
          counterparty: Value(note),
        ),
      );
  for (var back = 0; back < 14; back++) {
    final m = DateTime(now.year, now.month - back);
    await e(EntryKind.income, 210000, 'Salary', 'Salary', DateTime(m.year, m.month, 1, 9));
    await e(EntryKind.expense, 4321, 'Groceries', 'Market', DateTime(m.year, m.month, 1, 18));
    await e(EntryKind.subscription, 89000, 'Rent', 'Landlord', DateTime(m.year, m.month, 2, 8));
    await e(EntryKind.expense, 1999, 'Eating out', 'Pizza place', DateTime(m.year, m.month, 1, 20), 'Card Two');
  }
  for (var back = 0; back < 120; back += 7) {
    final d = now.subtract(Duration(days: back));
    await db
        .into(db.balanceSnapshots)
        .insertOnConflictUpdate(
          BalanceSnapshotsCompanion.insert(account: 'Demo Bank', day: dayKey(d), cents: 250000 - back * 300),
        );
  }
  final goal = await db.saveGoal(
    SavingsGoalsCompanion.insert(name: 'Rainy day', targetCents: 300000, color: 0xFF1F7A5A),
  );
  await db.addMove(goal, 50000, date: DateTime(now.year, now.month - 1, 3));
  final broker = (await db.select(db.accounts).get()).firstWhere((a) => a.kind == 'broker');
  return {'bank': bank, 'card': card, 'broker': broker.id};
}

Future<void> _loadFonts() async {
  final inter = FontLoader('Inter');
  for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold']) {
    inter.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$w.otf').readAsBytesSync())));
  }
  await inter.load();
}

void main() {
  setUpAll(_loadFonts);
  for (final size in const [Size(360, 740), Size(320, 568)]) {
    for (final b in Brightness.values) {
      final tag = '${size.width.toInt()}x${size.height.toInt()} ${b.name}';

      Future<(AppDatabase, Map<String, int>)> pump(WidgetTester tester, Widget Function(Map<String, int>) page) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final settings = AppSettings(db);
        late Map<String, int> ids;
        await tester.runAsync(() async {
          await settings.load();
          ids = await _seed(db);
        });
        await tester.pumpWidget(
          Hub(
            db: db,
            settings: settings,
            child: MaterialApp(theme: buildTheme(b), home: page(ids)),
          ),
        );
        return (db, ids);
      }

      Future<void> settle(WidgetTester tester) async {
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 150));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        }
        await tester.pump(const Duration(milliseconds: 400));
      }

      Future<void> scrollAll(WidgetTester tester) async {
        final list = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
        for (var i = 0; i < 12; i++) {
          await tester.drag(list, const Offset(0, -300));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await settle(tester);
      }

      Future<void> close(WidgetTester tester, AppDatabase db) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 15));
        await tester.runAsync(db.close);
      }

      testWidgets('bank account page $tag', (tester) async {
        final (db, _) = await pump(tester, (ids) => AccountPage(accountId: ids['bank']!));
        await settle(tester);
        expect(find.textContaining('4821'), findsOneWidget);
        expect(find.textContaining('Synced'), findsOneWidget);
        expect(find.textContaining('Access ends in 9 days'), findsOneWidget);
        expect(find.byType(BalanceChart), findsOneWidget);
        expect(find.text('Money in', skipOffstage: false), findsOneWidget);

        // Each period, then read the chart by dragging along it.
        for (final label in ['1M', '6M', '1Y', 'All', '3M']) {
          await tester.ensureVisible(find.text(label));
          await tester.pump();
          await tester.tap(find.text(label));
          await tester.pump();
        }
        await tester.ensureVisible(find.byType(BalanceChart));
        await tester.pump();
        final gesture = await tester.startGesture(tester.getCenter(find.byType(BalanceChart)) + const Offset(0, 20));
        await gesture.moveBy(const Offset(-40, 0));
        await gesture.moveBy(const Offset(-40, 0));
        await tester.pump();
        // The readout shows the day under the finger.
        expect(find.textContaining(RegExp(r'^\w{3} \d{1,2} \w{3} \d{4}')), findsOneWidget);
        await gesture.up();
        await tester.pump();
        expect(find.textContaining('over the past 3 months'), findsOneWidget);

        // Search the transactions.
        await tester.scrollUntilVisible(
          find.byType(TextField),
          200,
          scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first,
        );
        await settle(tester);
        expect(find.text('Transactions', skipOffstage: false), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'landlord');
        await tester.pump();
        expect(find.text('Landlord'), findsWidgets);
        expect(find.text('Pizza place'), findsNothing);
        await tester.enterText(find.byType(TextField), 'nothing like this');
        await tester.pump();
        expect(find.textContaining('Nothing matches'), findsOneWidget);
        await close(tester, db);
      });

      testWidgets('card and broker account pages $tag', (tester) async {
        final (db, ids) = await pump(tester, (ids) => AccountPage(accountId: ids['card']!));
        await settle(tester);
        expect(find.text('Set current balance'), findsOneWidget);
        await scrollAll(tester);
        await tester.pumpWidget(
          Hub(
            db: db,
            settings: AppSettings(db),
            child: MaterialApp(
              theme: buildTheme(b),
              home: AccountPage(accountId: ids['broker']!),
            ),
          ),
        );
        await settle(tester);
        expect(find.text('Portfolio value'), findsOneWidget);
        await scrollAll(tester);
        await close(tester, db);
      });

      testWidgets('net worth page $tag', (tester) async {
        final (db, _) = await pump(tester, (_) => const NetWorthPage());
        await settle(tester);
        expect(find.text('Since a month ago'), findsOneWidget);
        expect(find.byType(BalanceChart), findsOneWidget);
        for (final label in ['1M', 'All']) {
          await tester.ensureVisible(find.text(label));
          await tester.pump();
          await tester.tap(find.text(label));
          await tester.pump();
        }
        await scrollAll(tester);
        expect(find.text('Assets'), findsOneWidget);
        expect(find.text('Owed'), findsOneWidget);
        expect(find.text('Card Two'), findsOneWidget);
        await close(tester, db);
      });
    }
  }
}
