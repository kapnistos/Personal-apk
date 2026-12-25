import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/ai/hub_tools.dart';
import 'package:hub/apps/registry.dart';
import 'package:hub/apps/wallet/account_page.dart';
import 'package:hub/apps/wallet/investing_page.dart';
import 'package:hub/apps/wallet/planner_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/core/ai_access.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/build_switches.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/connectors_page.dart';
import 'package:hub/shell/help_page.dart';
import 'package:hub/shell/shortcuts.dart';

import '../test/finance_demo.dart';

/// Ember as Google Play gets it. Run with the switches the bundle is built with:
/// flutter test test_play --dart-define=AIRPODS=false --dart-define=BANK_LINKS=false
void main() {
  test('the switches are off here', () {
    expect(hasBankLinks, isFalse, reason: 'run with --dart-define=BANK_LINKS=false');
    expect(hasAirPods, isFalse, reason: 'run with --dart-define=AIRPODS=false');
  });

  test('no AirPods for the person or for the AI', () async {
    expect(miniApps.map((a) => a.id), isNot(contains('airpods')));
    expect(aiAreas.map((a) => a.id), isNot(contains('airpods')));
    expect(AgentAction.types, isNot(contains('airpods')));
    final names = [...HubTools.readTools, ...HubTools.writeTools].map((t) => '${t.name} ${t.description}').join('\n');
    expect(names.toLowerCase(), isNot(contains('airpods')));
    final now = DateTime(2026, 12, 25);
    expect('${agentToolPrompt(now)}${agentSystemPrompt(now)}'.toLowerCase(), isNot(contains('airpods')));

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    // A choice made in a full Ember, or a model that remembers the tool, gets nothing out of it.
    final access = AiAccess.decode('{"airpods":"change","money":"read"}');
    expect(access.of('airpods'), AiLevel.off);
    expect(access.of('money'), AiLevel.read);
    expect(await HubTools(db, access: AiAccess.all).run('get_airpods', {}), contains('"available":false'));
    expect(AgentAction('airpods', {'mode': 'adaptive'}).valid, isFalse);
  });

  test('no Trading 212 among the shortcuts', () {
    expect(shortcutCatalog.map((s) => s.name), isNot(contains('Trading 212')));
  });

  /// What a full Ember fetched, row by row.
  Future<Map<String, int>> counts(AppDatabase db) async => {
    for (final t in const [
      'fin_connections',
      'accounts',
      'balance_snapshots',
      'portfolio_snapshots',
      'broker_positions',
      'invest_activity',
    ])
      t: (await db.customSelect('SELECT COUNT(*) AS n FROM $t').getSingle()).read<int>('n'),
  };

  test('what a full Ember fetched comes in by sync and goes on to the next device untouched', () async {
    final full = AppDatabase(NativeDatabase.memory());
    final play = AppDatabase(NativeDatabase.memory());
    final next = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      for (final d in [full, play, next]) {
        await d.close();
      }
    });
    await seedFinanceDemo(full);
    await SyncEngine(play).apply(await SyncEngine(full).collect(0));
    expect(await counts(play), await counts(full));
    await SyncEngine(next).apply(await SyncEngine(play).collect(0));
    expect(await counts(next), await counts(full));
    final a = await full.select(full.finConnections).get(), b = await next.select(next.finConnections).get();
    expect(
      {for (final c in b) (c.provider, c.institution, c.status, c.validUntil)},
      {for (final c in a) (c.provider, c.institution, c.status, c.validUntil)},
    );
  });

  test('and by a backup', () async {
    final full = AppDatabase(NativeDatabase.memory()), play = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      await full.close();
      await play.close();
    });
    await seedFinanceDemo(full);
    await restoreBackup(play, await backupJson(full), replace: true);
    expect(await counts(play), await counts(full));
  });

  group('pages', () {
    late AppDatabase db;
    late AppSettings settings;

    Future<void> settle(WidgetTester t) async {
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 150));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      }
      await t.pump(const Duration(milliseconds: 400));
    }

    Future<void> show(WidgetTester t, Widget Function(int broker) page) async {
      t.view.physicalSize = const Size(420, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      db = AppDatabase(NativeDatabase.memory());
      settings = AppSettings(db);
      late int broker;
      await t.runAsync(() async {
        await settings.load();
        await seedFinanceDemo(db);
        broker = (await db.select(db.accounts).get()).firstWhere((a) => a.provider == 'trading212').id;
      });
      await t.pumpWidget(
        Hub(
          db: db,
          settings: settings,
          child: MaterialApp(theme: buildTheme(Brightness.light), home: page(broker)),
        ),
      );
      await settle(t);
    }

    Future<void> close(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 15));
      await t.runAsync(db.close);
    }

    final linking = find.textContaining(
      RegExp(r'link (a|the|your) bank|linking|bank sync|Bank links|AirPods', caseSensitive: false),
    );

    testWidgets('Connections and Help say nothing about linking a bank', (t) async {
      await show(t, (_) => const ConnectorsPage());
      expect(find.text('Mail'), findsOneWidget);
      expect(find.text('Banks and broker'), findsNothing);
      expect(linking, findsNothing);
      await close(t);
      await show(t, (_) => const HelpPage());
      expect(find.textContaining('import a file from your bank'), findsOneWidget);
      expect(linking, findsNothing);
      await close(t);
    });

    testWidgets('the wallet offers a file from the bank, not a link to it', (t) async {
      await show(t, (_) => const WalletPage());
      // The link of the demo bank ends in 9 days; this Ember can not renew it, so it does not ask for that.
      await t.runAsync(
        () => db.update(db.finConnections).write(const FinConnectionsCompanion(status: Value('expired'))),
      );
      await settle(t);
      expect(find.textContaining('Reconnect'), findsNothing);
      await t.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await settle(t);
      expect(find.text('Import bank export'), findsOneWidget);
      expect(find.text('Connections and sync'), findsNothing);
      expect(linking, findsNothing);
      await t.tap(find.text('Files from your bank'));
      await settle(t);
      expect(find.textContaining('format TXT'), findsOneWidget);
      expect(linking, findsNothing);
      await close(t);
    });

    testWidgets('investments another Ember fetched are shown, without a way to a page that is not there', (t) async {
      await show(t, (_) => const Scaffold(body: InvestingTab()));
      expect(find.text('Vanguard FTSE All-World'), findsWidgets);
      expect(find.byTooltip('Connections'), findsNothing);
      await close(t);
      await show(t, (broker) => AccountPage(accountId: broker));
      expect(find.text('Trading 212'), findsWidgets);
      expect(t.takeException(), isNull);
      await close(t);
    });

    testWidgets('Plan ahead checks when asked', (t) async {
      await show(t, (_) => const PlannerPage());
      await t.scrollUntilVisible(find.text('Check now'), 300, scrollable: find.byType(Scrollable).first);
      expect(linking, findsNothing);
      await close(t);
    });
  });
}
