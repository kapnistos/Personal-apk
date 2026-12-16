import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/connections_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/bank_consent.dart';
import 'package:hub/core/finance/finance_sync.dart' show needsAttention;
import 'package:hub/core/finance/money_alerts.dart';
import 'package:hub/core/finance/secrets.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

FinConnection _conn({
  int id = 3,
  String institution = 'Demo Bank',
  DateTime? validUntil,
  String status = 'active',
  DateTime? lastSyncAt,
  String lastError = '',
}) => FinConnection(
  id: id,
  provider: 'enablebanking',
  institution: institution,
  country: 'NL',
  externalId: '',
  validUntil: validUntil,
  status: status,
  lastSyncAt: lastSyncAt,
  lastError: lastError,
  createdAt: DateTime(2026, 6, 1),
);

void main() {
  final now = DateTime(2026, 12, 16, 10);

  group('days left', () {
    test('counts calendar days, whatever the time of day', () {
      expect(consentDaysLeft(_conn(validUntil: DateTime(2026, 12, 28, 9)), now), 12);
      expect(consentDaysLeft(_conn(validUntil: DateTime(2026, 12, 17, 1)), DateTime(2026, 12, 16, 23)), 1);
      expect(consentDaysLeft(_conn(validUntil: DateTime(2026, 12, 16, 23, 59)), now), 0);
      expect(consentDaysLeft(_conn(validUntil: DateTime(2026, 12, 15, 23)), now), -1);
      expect(consentDaysLeft(_conn(), now), 9999);
    });

    test('is not thrown off by summer time ending', () {
      // Summer time ends on 25 October 2026 in Europe: that day has 25 hours.
      final c = _conn(validUntil: DateTime(2026, 10, 26, 0, 30));
      expect(consentDaysLeft(c, DateTime(2026, 10, 24, 23, 30)), 2);
      expect(consentDaysLeft(c, DateTime(2026, 10, 25, 23, 30)), 1);
    });
  });

  group('warning thresholds', () {
    ConsentLevel at(int days) => consentLevel(_conn(validUntil: addDays(now, days)), now);

    test('quiet above a week, a warning from 7 days, ended after the last day', () {
      expect(at(30), ConsentLevel.info);
      expect(at(8), ConsentLevel.info);
      expect(at(7), ConsentLevel.warn);
      expect(at(1), ConsentLevel.warn);
      expect(at(0), ConsentLevel.warn);
      expect(at(-1), ConsentLevel.ended);
      expect(consentLevel(_conn(validUntil: addDays(now, 90), status: 'expired'), now), ConsentLevel.ended);
      expect(consentLevel(_conn(), now), ConsentLevel.none);
    });

    test('the Wallet banner and the warning colour start at the same day', () {
      expect(needsAttention([_conn(validUntil: addDays(now, 8))], now), isEmpty);
      expect(needsAttention([_conn(validUntil: addDays(now, 7))], now), hasLength(1));
      expect(needsAttention([_conn(status: 'error')], now), hasLength(1));
    });

    test('wording', () {
      expect(accessEndsText(12), 'Access ends in 12 days');
      expect(accessEndsText(1), 'Access ends tomorrow');
      expect(accessEndsText(0), 'Access ends today');
      expect(bankAccessEndsText('Demo Bank', 5), 'Demo Bank access ends in 5 days');
      expect(reconnectHint(keyHere: true), 'Reconnect');
      expect(reconnectHint(keyHere: false), 'Reconnect on your computer');
    });
  });

  group('Connections row', () {
    final synced = now.subtract(const Duration(hours: 2));
    String row(int days, {bool? keyHere = true, String status = 'active'}) => connectionStatusText(
      _conn(validUntil: addDays(now, days), lastSyncAt: synced, status: status),
      keyHere: keyHere,
      now: now,
    );

    test('a quiet countdown, then the bank name and a warning within a week', () {
      expect(row(12), 'Synced 08:00 · Access ends in 12 days');
      expect(row(5), 'Demo Bank access ends in 5 days · Synced 08:00');
      expect(row(0), startsWith('Demo Bank access ends today'));
      expect(row(-2), 'Consent ended, reconnect needed');
    });

    test('without the bank key here, reconnecting is for the computer', () {
      expect(row(12, keyHere: false), 'Synced 08:00 · Access ends in 12 days · fetched by another device');
      expect(row(5, keyHere: false), 'Demo Bank access ends in 5 days · Synced 08:00 · Reconnect on your computer');
      expect(
        row(30, status: 'expired', keyHere: false),
        'Consent ended, reconnect needed · Reconnect on your computer',
      );
    });

    test('a broker key without an end date shows only the sync', () {
      final t212 = FinConnection(
        id: 1,
        provider: 'trading212',
        institution: 'Trading 212',
        country: '',
        externalId: '',
        status: 'active',
        lastSyncAt: synced,
        lastError: '',
        createdAt: now,
      );
      expect(connectionStatusText(t212, keyHere: true, now: now), 'Synced 08:00');
    });
  });

  group('consent alerts', () {
    List<MoneyAlert> eval(FinConnection c, DateTime at) => evaluateMoneyAlerts(
      settings: const MoneyAlertSettings(),
      accounts: const [],
      entries: const [],
      subs: const [],
      budgets: const {},
      now: at,
      upcoming: const [],
      connections: [c],
    ).where((a) => a.kind == MoneyAlertKind.consent).toList();

    /// Runs the check several times a day from [startDays] before the end until after it, as syncs
    /// would, and returns each alert raised with the days left at the time.
    List<(int, String)> raised(FinConnection c, int startDays) {
      final end = dateOnly(c.validUntil!);
      var seen = <String>[];
      var log = <MoneyAlert>[];
      final out = <(int, String)>[];
      for (var d = startDays; d >= -2; d--) {
        for (final hour in [7, 13, 22]) {
          final at = addDays(end, -d).add(Duration(hours: hour));
          final u = applyAlerts(log, seen, eval(c, at));
          seen = u.seen;
          log = u.log;
          for (final a in u.fresh) {
            out.add((d, a.id));
          }
        }
      }
      return out;
    }

    test('once a week before and once the day before, never again', () {
      final c = _conn(validUntil: DateTime(2027, 1, 20, 12));
      expect(raised(c, 30), [(7, 'consent7:3:2027-01-20'), (1, 'consent1:3:2027-01-20')]);
    });

    test('a check that comes late still warns once, then the day before', () {
      final c = _conn(validUntil: DateTime(2027, 1, 20, 12));
      expect(raised(c, 4), [(4, 'consent7:3:2027-01-20'), (1, 'consent1:3:2027-01-20')]);
      expect(raised(c, 0), [(0, 'consent1:3:2027-01-20')]);
    });

    test('texts name the bank and say where to reconnect', () {
      final c = _conn(institution: 'Demo Bank', validUntil: addDays(now, 7));
      final a = eval(c, now).single;
      expect(a.title, 'Demo Bank access ends in 7 days');
      expect(a.text, contains('on your computer'));
      expect(eval(_conn(validUntil: addDays(now, 1)), now).single.title, 'Demo Bank access ends tomorrow');
    });

    test('nothing for an ended consent, a far one, or a key without an end date', () {
      expect(eval(_conn(validUntil: addDays(now, 8)), now), isEmpty);
      expect(eval(_conn(validUntil: addDays(now, -1)), now), isEmpty);
      expect(eval(_conn(validUntil: addDays(now, 3), status: 'expired'), now), isEmpty);
      expect(eval(_conn(), now), isEmpty);
    });

    test('a renewed consent gets its own alerts', () {
      final a = eval(_conn(validUntil: addDays(now, 5)), now).single.id;
      final b = eval(_conn(validUntil: addDays(now, 185)), addDays(now, 180)).single.id;
      expect(a, isNot(b));
    });

    test('checkMoneyAlerts reads the connections and stores the alert once', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.delete(db.accounts).go();
      await db
          .into(db.finConnections)
          .insert(
            FinConnectionsCompanion.insert(
              provider: 'enablebanking',
              institution: 'Demo Bank',
              validUntil: Value(addDays(now, 6)),
            ),
          );
      final fresh = await checkMoneyAlerts(db, now: now, notify: false);
      expect(fresh.single.id, startsWith('consent7:'));
      expect(await checkMoneyAlerts(db, now: now.add(const Duration(hours: 3)), notify: false), isEmpty);
      final dayBefore = await checkMoneyAlerts(db, now: addDays(now, 5), notify: false);
      expect(dayBefore.single.id, startsWith('consent1:'));
      expect(await checkMoneyAlerts(db, now: addDays(now, 6), notify: false), isEmpty);
    });
  });

  group('Connections page', () {
    Future<AppDatabase> pump(WidgetTester tester, {required int days, required bool key}) async {
      final db = AppDatabase(NativeDatabase.memory());
      final settings = AppSettings(db);
      final store = MemorySecretStore();
      final secrets = FinanceSecrets(store);
      await tester.runAsync(() async {
        await settings.load();
        if (key) await secrets.setEnableBanking('app-id', '-----BEGIN PRIVATE KEY-----');
        final t = DateTime.now();
        await db
            .into(db.finConnections)
            .insert(
              FinConnectionsCompanion.insert(
                provider: 'enablebanking',
                institution: 'Demo Bank',
                validUntil: Value(addDays(t, days)),
                lastSyncAt: Value(t.subtract(const Duration(hours: 2))),
              ),
            );
      });
      await tester.pumpWidget(
        Hub(
          db: db,
          settings: settings,
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ConnectionsPage(secrets: secrets),
          ),
        ),
      );
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 150));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      }
      await tester.pump();
      return db;
    }

    Future<void> close(WidgetTester tester, AppDatabase db) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(db.close);
    }

    testWidgets('a quiet countdown with options, no Reconnect button yet', (tester) async {
      final db = await pump(tester, days: 12, key: true);
      expect(find.textContaining('Access ends in 12 days'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Reconnect'), findsNothing);
      await close(tester, db);
    });

    testWidgets('within a week: the bank name and Reconnect', (tester) async {
      final db = await pump(tester, days: 5, key: true);
      expect(find.textContaining('Demo Bank access ends in 5 days'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Reconnect'), findsOneWidget);
      await close(tester, db);
    });

    testWidgets('on the phone: Reconnect on your computer', (tester) async {
      final db = await pump(tester, days: 5, key: false);
      expect(find.textContaining('Reconnect on your computer'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Reconnect'), findsNothing);
      await close(tester, db);
    });
  });
}
