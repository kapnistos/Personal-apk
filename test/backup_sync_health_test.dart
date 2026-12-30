import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/backup_crypto.dart';
import 'package:hub/core/backup_health.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/drive_backup.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_log.dart';
import 'package:hub/core/sync/sync_service.dart';
import 'package:hub/shell/backup_reminder.dart';
import 'package:hub/shell/sync_details_page.dart';

class _NoPassword implements BackupPasswordStore {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String? password) async {}
}

class _MemoryDriveStore implements DriveCredentialStore {
  DriveCredentials? value;

  @override
  Future<DriveCredentials?> read() async => value;

  @override
  Future<void> write(DriveCredentials? creds) async => value = creds;
}

Future<AppSettings> _settings(AppDatabase db) async {
  final s = AppSettings(db);
  await s.load();
  return s;
}

void main() {
  final realClock = backupClock;
  final realSyncClock = SyncLog.clock;
  tearDown(() {
    backupClock = realClock;
    SyncLog.clock = realSyncClock;
  });

  group('last backup', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('an export or Drive backup is remembered on this device, and never travels in the file', () async {
      final s = await _settings(db);
      expect(lastBackupLabel(s), 'Never');
      backupClock = () => DateTime(2026, 12, 13, 9);
      await markBackedUp(s, 'export');
      backupClock = () => DateTime(2026, 12, 16, 18);
      expect(lastBackupLabel(s), '3 days ago');
      expect(lastBackupWhere(s), 'Exported to a file');
      expect((await db.readSettings())[lastBackupKey], startsWith('2026-12-13T09:00'));

      final file = await exportBackup(db);
      final keys = [for (final r in (file['tables'] as Map)['settings'] as List) (r as Map)['key']];
      expect(keys.where((k) => '$k'.startsWith('device.')), isEmpty);
    });

    test('importing another device\'s backup never overwrites or brings in this device\'s record', () async {
      final other = AppDatabase(NativeDatabase.memory());
      addTearDown(other.close);
      await other.writeSetting(lastBackupKey, '2026-12-15T10:00:00.000|drive');
      await other.writeSetting(syncLogKey, '[]');
      final file = await exportBackup(other);
      // A file written by an older or hand-edited build that still holds them.
      ((file['tables'] as Map)['settings'] as List).addAll(<Map<String, dynamic>>[
        {'key': lastBackupKey, 'value': '2026-12-15T10:00:00.000|drive'},
        {'key': syncLogKey, 'value': '[]'},
      ]);
      final json = jsonEncode(file);

      // An empty device takes nothing.
      await mergeBackup(db, json);
      expect((await db.readSettings())[lastBackupKey], isNull);
      await restoreBackup(db, json);
      expect((await db.readSettings())[lastBackupKey], isNull);
      expect((await db.readSettings())[syncLogKey], isNull);

      // A device with its own record keeps it, through merge and a full replace.
      await db.writeSetting(lastBackupKey, '2026-11-01T08:00:00.000|export');
      await mergeBackup(db, json);
      await restoreBackup(db, json, replace: true);
      expect((await db.readSettings())[lastBackupKey], '2026-11-01T08:00:00.000|export');
    });

    test('a Drive backup counts as a backup', () async {
      final realPw = BackupPasswordStore.instance;
      BackupPasswordStore.instance = _NoPassword();
      addTearDown(() => BackupPasswordStore.instance = realPw);
      final store = _MemoryDriveStore()
        ..value = DriveCredentials(
          clientId: 'client-123',
          accessToken: 'tok',
          refreshToken: 'ref',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          email: 'alex@example.com',
        );
      final client = MockClient((req) async {
        if (req.method == 'POST') {
          return http.Response(
            jsonEncode({'id': 'f1', 'name': 'ember-backup.json', 'size': '64', 'modifiedTime': '2026-12-16T12:00:00Z'}),
            200,
          );
        }
        if (req.method == 'GET') return http.Response(jsonEncode({'files': []}), 200);
        return http.Response('', 204);
      });
      final s = await _settings(db);
      backupClock = () => DateTime(2026, 12, 16, 12);
      await DriveBackupService(store: store, client: client).syncDailyIfNeeded(db, s, force: true);
      expect(lastBackupLabel(s), 'today');
      expect(lastBackupWhere(s), 'To Google Drive');
    });
  });

  group('backup reminder', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('waits for 14 days of use, shows when the last backup is two weeks old, and snoozes for 7 days', () async {
      final s = await _settings(db);
      backupClock = () => DateTime(2026, 11, 1, 10);
      await noteBackupSince(s);
      expect(backupReminderDue(s), isFalse, reason: 'a new install is not nagged');
      backupClock = () => DateTime(2026, 11, 15, 10);
      expect(backupReminderDue(s), isTrue, reason: 'never backed up after two weeks of use');

      await markBackedUp(s, 'export');
      expect(backupReminderDue(s), isFalse);
      backupClock = () => DateTime(2026, 11, 28, 10);
      expect(backupReminderDue(s), isFalse);
      backupClock = () => DateTime(2026, 11, 29, 10);
      expect(backupReminderDue(s), isTrue);

      await snoozeBackupReminder(s);
      backupClock = () => DateTime(2026, 12, 5, 10);
      expect(backupReminderDue(s), isFalse);
      backupClock = () => DateTime(2026, 12, 6, 10);
      expect(backupReminderDue(s), isTrue);
    });

    testWidgets('the card offers "Back up now" and goes away on "Not now"', (tester) async {
      final s = (await tester.runAsync(() => _settings(db)))!;
      backupClock = () => DateTime(2026, 12, 16, 10);
      await tester.runAsync(() async {
        await s.setRaw(backupSinceKey, DateTime(2026, 11, 1).toIso8601String(), quiet: true);
        await s.setRaw(lastBackupKey, '2026-11-20T10:00:00.000|export', quiet: true);
      });
      await tester.pumpWidget(
        Hub(
          db: db,
          settings: s,
          child: const MaterialApp(
            home: Scaffold(body: Column(children: [BackupReminderCard(), LastBackupSection()])),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('backup-reminder')), findsOneWidget);
      expect(find.text('Last backup: 26 days ago'), findsNWidgets(2));
      expect(find.text('Back up now'), findsOneWidget);
      await tester.runAsync(() async => tester.tap(find.text('Not now')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      expect(find.byKey(const ValueKey('backup-reminder')), findsNothing);
      expect(DateTime.parse(s.raw(backupSnoozeKey)!), DateTime(2026, 12, 23, 10));
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('sync attempts', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('failures are told in plain words, without the error itself', () {
      expect(syncFailureReason(const SocketException('No address answered')), 'Computer not reachable');
      expect(syncFailureReason(TimeoutException('x')), 'Timed out');
      expect(syncFailureReason('The server refused the sync key.'), 'Wrong key');
      expect(syncFailureReason('Server answered 500.'), 'The computer answered with an error');
      expect(syncFailureReason(const FormatException('secret payload')), 'The computer sent something unexpected');
      expect(syncFailureReason(StateError('token=abc')), 'Something went wrong');
    });

    test('keeps the newest 20, newest first, on this device only', () async {
      final log = SyncLog();
      for (var i = 0; i < 25; i++) {
        await log.record(
          db,
          SyncAttempt(at: DateTime(2026, 12, 16, 10, i), ok: i.isEven, reason: i.isEven ? null : 'Timed out'),
        );
      }
      final saved = await SyncLog.read(db);
      expect(saved.length, SyncLog.keep);
      expect(saved.first.at, DateTime(2026, 12, 16, 10, 24));
      expect(saved.last.at, DateTime(2026, 12, 16, 10, 5));
      expect(saved[1].reason, 'Timed out');
      expect(log.entries.value.length, 20);
      expect(deviceSetting(syncLogKey), isTrue);
    });

    test('counts what a payload carries', () {
      expect(
        countChanges({
          'rows': {
            'notes': [{}, {}],
            'todos': [{}],
          },
          'tombstones': [{}],
        }),
        4,
      );
    });

    test('a real round trip is logged on both sides, and a wrong key too', () async {
      // Widget tests in this file swap in a fake HTTP client that answers 400; this one talks to a real local server.
      final fakeHttp = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = fakeHttp);
      final server = AppDatabase(NativeDatabase.memory());
      addTearDown(server.close);
      final engine = SyncEngine(server);
      await engine.setRole('server');
      final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => http.close(force: true));
      var token = 'secret';
      http.listen((req) => SyncService.instance.handle(req, engine, token));
      final restoreHosts = SyncService.advertisedHosts;
      SyncService.advertisedHosts = () async => ['100.64.0.2'];
      addTearDown(() async {
        await SyncService.instance.stop();
        SyncService.advertisedHosts = restoreHosts;
      });
      await SyncEngine(db).setRole('client');
      await SyncEngine(db).saveState(lastPull: 1, lastPush: 1);
      await db.saveNote(title: 'Hello', body: 'from Alex');

      final url = 'http://127.0.0.1:${http.port}';
      await SyncService.instance.configure(db, mode: 'client', url: url, token: 'secret');
      Future<List<SyncAttempt>> waitFor(AppDatabase d, int n) async {
        final until = DateTime.now().add(const Duration(seconds: 20));
        while (true) {
          final got = await SyncLog.read(d);
          if (got.length >= n) return got;
          if (DateTime.now().isAfter(until)) fail('only ${got.length} attempts logged');
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }

      final phone = await waitFor(db, 1);
      expect(phone.first.ok, isTrue, reason: phone.first.reason);
      expect(phone.first.via, '127.0.0.1');
      expect(phone.first.sent, greaterThan(0));
      final computer = await waitFor(server, 1);
      expect(computer.first.ok && computer.first.server, isTrue);
      expect(computer.first.received, greaterThan(0));
      expect(jsonEncode(computer.first.toJson()), isNot(contains('secret')));

      token = 'changed-on-the-laptop';
      await SyncService.instance.syncNow();
      final after = await waitFor(db, 2);
      expect(after.first.ok, isFalse);
      expect(after.first.reason, 'Wrong key');
      // This phone kept its key to itself, as that computer has another one. One on 1.1.0 just sends it.
      final old = await HttpClient().postUrl(Uri.parse('$url/sync'));
      old.headers.set('authorization', 'Bearer secret');
      expect((await old.close()).statusCode, HttpStatus.unauthorized);
      expect((await waitFor(server, 2)).first.reason, 'A device used the wrong key');
      expect((await db.readSettings())[syncLogKey], isNot(contains('secret')));
    });
  });

  testWidgets('Sync details shows the role, the last good sync, the address and recent tries', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final s = (await tester.runAsync(() => _settings(db)))!;
    s.syncMode = 'client';
    SyncLog.clock = () => DateTime(2026, 12, 16, 12);
    final log = SyncLog();
    await tester.runAsync(() async {
      await log.record(
        db,
        SyncAttempt(at: DateTime(2026, 12, 16, 9, 30), ok: true, via: '100.64.0.2', sent: 3, received: 5),
      );
      await log.record(db, SyncAttempt(at: DateTime(2026, 12, 16, 11, 2), ok: false, reason: 'Computer not reachable'));
    });
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: s,
        child: MaterialApp(home: SyncDetailsPage(log: log)),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(find.text('This device is the phone'), findsOneWidget);
    expect(find.text('Today, 09:30'), findsOneWidget);
    expect(find.text('3 sent, 5 received'), findsOneWidget);
    expect(find.text('100.64.0.2'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Computer not reachable'), 200);
    expect(find.text('Computer not reachable'), findsOneWidget);
    expect(find.text('Today, 09:30 · 3 sent, 5 received'), findsOneWidget);
    expect(find.text('Sync now'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });
}
