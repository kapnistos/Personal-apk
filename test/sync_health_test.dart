import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/sync/sync_log.dart';
import 'package:hub/core/sync/sync_service.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/sync_details_page.dart';

Future<void> pumpSyncDetails(
  WidgetTester tester, {
  required void Function(AppSettings settings) configure,
  List<SyncAttempt> attempts = const [],
  required Future<void> Function(AppDatabase db) body,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final settings = AppSettings(db);
  final log = SyncLog();
  await tester.runAsync(() async {
    await settings.load();
    configure(settings);
  });
  await tester.pumpWidget(
    Hub(
      db: db,
      settings: settings,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: SyncDetailsPage(log: log),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
  if (attempts.isNotEmpty) {
    log.entries.value = List.of(attempts);
    await tester.pump();
  }
  await body(db);
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 50));
  await tester.runAsync(db.close);
}

void main() {
  group('syncHealth', () {
    test('returns Not set up when off without saved config or missing credentials', () {
      expect(syncHealth(mode: 'off', configured: false), SyncHealth.notSetUp);
      expect(syncHealth(mode: 'off'), SyncHealth.notSetUp);
      expect(syncHealth(mode: 'client', configured: false), SyncHealth.notSetUp);
      expect(syncHealth(mode: 'server', configured: false), SyncHealth.notSetUp);
    });

    test('returns Sync paused when off with saved config', () {
      expect(syncHealth(mode: 'off', configured: true), SyncHealth.paused);
    });

    test('returns Clock off when client has clock drift', () {
      expect(syncHealth(mode: 'client', configured: true, clockOff: const Duration(minutes: 6)), SyncHealth.clockOff);
    });

    test('returns Needs attention on failed latest attempt or repeated failures', () {
      final now = DateTime(2026, 12, 23, 12, 0);
      expect(
        syncHealth(
          mode: 'client',
          configured: true,
          attempts: [SyncAttempt(at: now, ok: false, reason: 'Timed out')],
        ),
        SyncHealth.needsAttention,
      );
      expect(
        syncHealth(mode: 'client', configured: true, failures: SyncService.failuresToShow),
        SyncHealth.needsAttention,
      );
    });

    test('returns In sync when enabled and healthy', () {
      final now = DateTime(2026, 12, 23, 12, 0);
      expect(
        syncHealth(
          mode: 'client',
          configured: true,
          attempts: [SyncAttempt(at: now, ok: true, sent: 1, received: 2)],
        ),
        SyncHealth.inSync,
      );
      expect(syncHealth(mode: 'server', configured: true), SyncHealth.inSync);
    });
  });

  group('buildSyncReport', () {
    test('includes role, status, state, last sync age, clock drift, and attempt counts', () {
      final now = DateTime(2026, 12, 23, 12, 30);
      final report = buildSyncReport(
        mode: 'client',
        configured: true,
        clockOff: const Duration(minutes: 8),
        failures: 0,
        now: now,
        attempts: [
          SyncAttempt(at: now.subtract(const Duration(minutes: 12)), ok: true, sent: 3, received: 1),
          SyncAttempt(at: now.subtract(const Duration(hours: 2)), ok: false, reason: 'Timed out'),
        ],
      );

      expect(report, contains('Status: Clock off'));
      expect(report, contains('Role: Phone (client)'));
      expect(report, contains('State: Enabled'));
      expect(report, contains('Last good sync: 12m ago'));
      expect(report, contains('Clock drift: 8 minutes ahead'));
      expect(report, contains('Recent attempts: 2 (1 ok, 1 failed; latest: ok)'));
    });

    test('reports negative clock drift as behind and includes consecutive failures', () {
      final now = DateTime(2026, 12, 23, 12, 30);
      final report = buildSyncReport(
        mode: 'client',
        configured: true,
        clockOff: const Duration(minutes: -15),
        failures: 4,
        now: now,
        attempts: [SyncAttempt(at: now.subtract(const Duration(minutes: 5)), ok: false, reason: 'Timed out')],
      );

      expect(report, contains('Clock drift: 15 minutes behind'));
      expect(report, contains('Last good sync: None yet'));
      expect(report, contains('Consecutive failures: 4'));
    });

    test('reports server and paused states cleanly', () {
      final serverReport = buildSyncReport(mode: 'server', configured: true);
      expect(serverReport, contains('Status: In sync'));
      expect(serverReport, contains('Role: Computer (server)'));
      expect(serverReport, contains('Clock drift: Not checked'));

      final pausedReport = buildSyncReport(mode: 'off', configured: true);
      expect(pausedReport, contains('Status: Sync paused'));
      expect(pausedReport, contains('State: Paused'));
    });

    test('never leaks IP addresses, hostnames, URLs, keys, or raw failure text', () {
      final now = DateTime(2026, 12, 23, 12, 30);
      final report = buildSyncReport(
        mode: 'client',
        configured: true,
        now: now,
        attempts: [
          SyncAttempt(
            at: now.subtract(const Duration(minutes: 3)),
            ok: true,
            via: '100.64.12.34',
            sent: 2,
            received: 4,
          ),
          SyncAttempt(
            at: now.subtract(const Duration(minutes: 10)),
            ok: false,
            via: '192.168.1.99',
            reason: 'Bearer deadbeef1234567890 http://my-laptop.tailnet.ts.net:8787',
          ),
        ],
      );

      expect(report, isNot(contains('100.64.12.34')));
      expect(report, isNot(contains('192.168.1.99')));
      expect(report, isNot(contains('deadbeef1234567890')));
      expect(report, isNot(contains('my-laptop.tailnet.ts.net')));
      expect(report, isNot(contains('http://')));
      expect(report, isNot(contains('8787')));
      expect(report, isNot(contains('Bearer')));
    });
  });

  group('SyncDetailsPage', () {
    setUp(() {
      SyncService.instance.clockOff.value = null;
      SyncService.instance.failures.value = 0;
    });

    tearDown(() {
      SyncService.instance.clockOff.value = null;
      SyncService.instance.failures.value = 0;
    });

    testWidgets('renders Not set up pill and Copy sync report button when unconfigured', (tester) async {
      await pumpSyncDetails(
        tester,
        configure: (s) {
          s.syncMode = 'off';
          s.syncUrl = '';
          s.syncToken = '';
        },
        body: (_) async {
          expect(find.text('Sync details'), findsOneWidget);
          expect(find.text('Not set up'), findsOneWidget);
          expect(find.text('Copy sync report'), findsOneWidget);
        },
      );
    });

    testWidgets('renders Sync paused when off with saved credentials', (tester) async {
      await pumpSyncDetails(
        tester,
        configure: (s) {
          s.syncMode = 'off';
          s.syncToken = 'saved-secret-token';
        },
        body: (_) async {
          expect(find.text('Sync paused'), findsOneWidget);
        },
      );
    });

    testWidgets('renders Clock off pill and copies privacy-safe report to clipboard', (tester) async {
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      SyncService.instance.clockOff.value = const Duration(minutes: 9);
      final now = DateTime.now();

      await pumpSyncDetails(
        tester,
        configure: (s) {
          s.syncMode = 'client';
          s.syncUrl = 'http://100.64.5.9:8787';
          s.syncToken = 'top-secret-sync-key-abcdef';
        },
        attempts: [
          SyncAttempt(at: now.subtract(const Duration(minutes: 2)), ok: true, via: '100.64.5.9', sent: 1, received: 1),
        ],
        body: (_) async {
          expect(find.text('Clock off'), findsOneWidget);
          await tester.tap(find.byTooltip('Copy sync report'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));

          expect(find.text('Sync report copied'), findsOneWidget);
          expect(copiedText, isNotNull);
          expect(copiedText, contains('Status: Clock off'));
          expect(copiedText, contains('Role: Phone (client)'));
          expect(copiedText, contains('Clock drift: 9 minutes ahead'));
          expect(copiedText, isNot(contains('100.64.5.9')));
          expect(copiedText, isNot(contains('top-secret-sync-key-abcdef')));
          expect(copiedText, isNot(contains('8787')));
        },
      );
    });

    testWidgets('renders Needs attention when latest attempt failed', (tester) async {
      final now = DateTime.now();
      await pumpSyncDetails(
        tester,
        configure: (s) {
          s.syncMode = 'client';
          s.syncUrl = 'http://100.64.5.9:8787';
          s.syncToken = 'secret-key';
        },
        attempts: [SyncAttempt(at: now.subtract(const Duration(minutes: 1)), ok: false, reason: 'Timed out')],
        body: (_) async {
          expect(find.text('Needs attention'), findsOneWidget);
        },
      );
    });
  });
}
