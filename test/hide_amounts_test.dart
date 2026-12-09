import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';

void main() {
  tearDown(() => hideMoneyAmounts = false);

  test('money() masks formatted amounts as •••• unless forceShow is true', () {
    hideMoneyAmounts = false;
    final visible = money(12345, 'EUR');
    expect(visible, isNot('••••'));

    hideMoneyAmounts = true;
    expect(money(12345, 'EUR'), '••••');
    expect(money(-12345, 'EUR', signed: true), '••••');
    expect(money(12345, 'EUR', forceShow: true), visible);
  });

  test('AppSettings.hideAmounts persists across load() and syncs hideMoneyAmounts', () async {
    final db = AppDatabase(NativeDatabase.memory());
    try {
      final settings = AppSettings(db);
      await settings.load();
      expect(settings.hideAmounts, isFalse);
      expect(hideMoneyAmounts, isFalse);

      await settings.setHideAmounts(true);
      expect(settings.hideAmounts, isTrue);
      expect(hideMoneyAmounts, isTrue);
      expect(settings.raw(hideAmountsKey), 'on');

      hideMoneyAmounts = false;
      final reloaded = AppSettings(db);
      await reloaded.load();
      expect(reloaded.hideAmounts, isTrue);
      expect(hideMoneyAmounts, isTrue);

      await reloaded.setHideAmounts(false);
      expect(reloaded.hideAmounts, isFalse);
      expect(hideMoneyAmounts, isFalse);
    } finally {
      await db.close();
    }
  });

  testWidgets('Wallet one-tap eye button masks and unmasks amounts', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    final now = DateTime.now();
    await tester.runAsync(() async {
      await settings.load();
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 12345,
          kind: EntryKind.expense,
          category: 'Groceries',
          note: const Value('Corner shop'),
          date: DateTime(now.year, now.month, 1, 12),
        ),
      );
    });

    final visibleText = money(12345, settings.currency);
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: const MaterialApp(home: WalletPage()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Hide amounts'), findsOneWidget);
    expect(find.textContaining(visibleText), findsWidgets);

    await tester.tap(find.byTooltip('Hide amounts'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 100));

    expect(settings.hideAmounts, isTrue);
    expect(find.byTooltip('Show amounts'), findsOneWidget);
    expect(find.textContaining(visibleText), findsNothing);
    expect(find.text('••••'), findsWidgets);

    await tester.tap(find.byTooltip('Show amounts'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 100));

    expect(settings.hideAmounts, isFalse);
    expect(find.byTooltip('Hide amounts'), findsOneWidget);
    expect(find.textContaining(visibleText), findsWidgets);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });
}
