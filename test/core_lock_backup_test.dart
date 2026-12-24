import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/backup_crypto.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/lock/app_lock.dart';
import 'package:hub/core/lock/lock_screen.dart';

class _Device implements DeviceAuth {
  bool says = false;

  /// While this is open, the system's prompt is on screen.
  Completer<bool>? open;
  @override
  Future<bool> available() async => open != null;
  @override
  Future<bool> confirm(String reason, {bool biometricOnly = true}) async => open?.future ?? says;
}

class _Flaky extends MemoryLockStore {
  bool broken = false;
  @override
  Future<String?> read(String key) async =>
      broken && key == 'lock.pin' ? throw const LockUnreadable() : super.read(key);
}

class _Unreadable implements BackupPasswordStore {
  @override
  Future<String?> read() async => throw const BackupPasswordUnreadable();
  @override
  Future<void> write(String? password) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('a PIN that can\'t be read', () {
    late _Flaky store;
    late _Device device;
    AppLock make() => AppLock(store: store, device: device);

    setUp(() async {
      store = _Flaky();
      device = _Device();
      await make().setPin('1234');
      store.broken = true;
    });

    test('keeps the app locked, and trying again brings the PIN back', () async {
      final l = make();
      await l.load();
      expect((l.enabled, l.locked, l.unreadable), (true, true, true));
      expect(l.tryPin('1234'), isFalse);
      expect(await l.retry(), isFalse);
      store.broken = false;
      expect(await l.retry(), isTrue);
      expect(l.locked, isTrue);
      expect(l.tryPin('1234'), isTrue);
      expect(l.locked, isFalse);
    });

    test('the device\'s own lock opens it and keeps the PIN', () async {
      final l = make();
      await l.load();
      expect(await l.unlockWithDevice(), isFalse);
      expect(l.locked, isTrue);
      device.says = true;
      expect(await l.unlockWithDevice(), isTrue);
      expect(l.locked, isFalse);
      expect(store.values['lock.pin'], isNotNull);
    });

    test('never keeps the owner out for good', () async {
      final l = make();
      await l.load();
      l.openAnyway();
      expect(l.locked, isTrue);
      for (var i = 0; i < AppLock.retriesBeforeOpen; i++) {
        await l.retry();
      }
      l.openAnyway();
      expect(l.locked, isFalse);
    });

    testWidgets('the screen says so and goes on to the PIN pad', (tester) async {
      final l = make();
      await tester.runAsync(l.load);
      await tester.pumpWidget(MaterialApp(home: LockScreen(lock: l)));
      await tester.pump();
      expect(find.textContaining('could not read your PIN'), findsOneWidget);
      expect(find.text('Open without the PIN'), findsNothing);
      store.broken = false;
      await tester.tap(find.text('Try again'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Enter your PIN'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  test('a device that never had a PIN is not locked by a failed read', () async {
    final dir = await Directory.systemTemp.createTemp('core_lock');
    addTearDown(() => dir.delete(recursive: true));
    final values = <String, String>{};
    var broken = false;
    messenger.setMockMethodCallHandler(secure, (call) async {
      if (broken) throw PlatformException(code: 'x');
      final key = (call.arguments as Map)['key'] as String?;
      return switch (call.method) {
        'read' => values[key],
        'write' => () {
          values[key!] = (call.arguments as Map)['value'] as String;
        }(),
        'delete' => () {
          values.remove(key);
        }(),
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(secure, null));
    AppLock make() => AppLock(
      store: SecureLockStore(marker: () async => File('${dir.path}/lock.on')),
      device: _Device(),
    );
    broken = true;
    final a = make();
    await a.load();
    expect(a.enabled, isFalse);

    broken = false;
    await make().setPin('1234');
    broken = true;
    final b = make();
    await b.load();
    expect((b.locked, b.unreadable), (true, true));

    broken = false;
    await b.retry();
    await b.remove();
    broken = true;
    final c = make();
    await c.load();
    expect(c.enabled, isFalse);
  });

  test('closing the app does not end the pause after wrong PINs', () async {
    final store = MemoryLockStore();
    var now = DateTime(2026, 12, 8, 12);
    AppLock make() => AppLock(store: store, device: _Device(), clock: () => now);
    final a = make();
    await a.setPin('1234');
    for (var i = 0; i < AppLock.freeTries; i++) {
      a.matches('0000');
    }
    final b = make();
    await b.load();
    expect(b.waitUntil, now.add(const Duration(seconds: 30)));
    expect(b.tryPin('1234'), isFalse);
    now = now.add(const Duration(seconds: 31));
    expect(b.tryPin('1234'), isTrue);
    final c = make();
    await c.load();
    expect(c.waitUntil, isNull);
    expect(store.values.containsKey('lock.tries'), isFalse);
  });

  group('away from the app', () {
    late DateTime now;
    late AppLock lock;
    late _Device device;
    setUp(() async {
      now = DateTime(2026, 12, 8, 12);
      device = _Device()..open = Completer();
      lock = AppLock(store: MemoryLockStore(), device: device, clock: () => now);
      await lock.load();
      await lock.setPin('1234');
      await lock.setBiometrics(true);
      await lock.setLockAfter(0);
    });

    test('a fingerprint prompt that is left open does not keep Ember unlocked', () async {
      final asked = lock.confirm(() async => false);
      await Future<void>.delayed(Duration.zero);
      // The prompt itself takes the app away for a moment.
      lock.paused();
      now = now.add(const Duration(seconds: 5));
      lock.resumed();
      expect(lock.locked, isFalse);
      // The phone is put down with the prompt still there.
      lock.paused();
      now = now.add(const Duration(hours: 2));
      lock.resumed();
      expect(lock.locked, isTrue);
      device.open!.complete(false);
      expect(await asked, isFalse);
    });

    test('setting the clock back does not keep Ember unlocked', () async {
      await lock.setLockAfter(5);
      lock.paused();
      now = now.subtract(const Duration(hours: 1));
      lock.resumed();
      expect(lock.locked, isTrue);
    });
  });

  group('backups', () {
    late AppDatabase db;
    late Directory dir;
    final before = BackupPasswordStore.instance;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      dir = await Directory.systemTemp.createTemp('core_backup');
      messenger.setMockMethodCallHandler(paths, (_) async => dir.path);
    });
    tearDown(() async {
      BackupPasswordStore.instance = before;
      messenger.setMockMethodCallHandler(paths, null);
      await db.close();
      await dir.delete(recursive: true);
    });

    test('with an unreadable password nothing leaves the device readable, and the copy here is still made', () async {
      BackupPasswordStore.instance = _Unreadable();
      await expectLater(backupJson(db, useStoredPassword: true), throwsA(isA<BackupPasswordUnreadable>()));
      expect(await safetyBackup(db, 'merge'), isNotNull);
    });

    test('a new safety copy is never the one cleared out, whatever other kinds the day has', () async {
      final folder = await backupFolder();
      final today = AppDatabase.dayKey(DateTime.now());
      for (var i = 0; i < 10; i++) {
        await File('${folder.path}/hub-$today-upgrade-v15-to-v16-00000$i.json').writeAsString('{}');
      }
      final copy = await requireSafetyBackup(db, 'big-delete');
      expect(await copy.exists(), isTrue);
      final left = listBackupsSync(folder);
      expect(left, hasLength(10));
      expect(left.first.path, copy.path);
      expect(left.any((f) => f.path.endsWith('000000.json')), isFalse, reason: 'the oldest one goes');
    });

    test('a copy that was cut short long ago is cleared out, one being written is not', () async {
      final folder = await backupFolder();
      final old = File('${folder.path}/hub-2026-12-01-merge-100000.json.part')..writeAsStringSync('{');
      old.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 3)));
      final fresh = File('${folder.path}/hub-2026-12-02-merge-100000.json.part')..writeAsStringSync('{');
      BackupPasswordStore.instance = _Unreadable();
      expect(await autoBackup(db, verify: false), isNotNull);
      expect((old.existsSync(), fresh.existsSync()), (false, true));
    });

    test('encrypting a backup does not hold up the app', () async {
      var ticks = 0;
      final t = Timer.periodic(const Duration(milliseconds: 5), (_) => ticks++);
      final secret = await encryptBackupJson('{"x": "${'x' * 2000000}"}', 'pw', iterations: 1000);
      t.cancel();
      expect(ticks, greaterThan(5));
      expect(await decryptBackupJson(secret, 'pw'), startsWith('{"x"'));
    });

    test('checking a backup does not hold up the app or change anything in it', () async {
      await db.batch(
        (b) => b.insertAll(db.notes, [
          for (var i = 0; i < 4000; i++) NotesCompanion.insert(title: Value('note $i'), body: const Value('text')),
        ]),
      );
      await db.into(db.applications).insert(ApplicationsCompanion.insert(company: 'Acme'));
      final copy = await backupJson(db);
      hasInternshipData = false;
      final before = DateTime.now();
      var last = before, longest = Duration.zero;
      final t = Timer.periodic(const Duration(milliseconds: 5), (_) {
        final now = DateTime.now();
        if (now.difference(last) > longest) longest = now.difference(last);
        last = now;
      });
      final res = await verifyBackup(copy);
      final took = DateTime.now().difference(before);
      t.cancel();
      expect(res.ok, isTrue, reason: res.error);
      expect(res.rows, greaterThan(4000));
      expect(last, isNot(before), reason: 'the app got its turn');
      expect(longest, lessThan(took * 0.5));
      expect(hasInternshipData, isFalse);
    });

    test('an import stops when the copy of before can\'t be written', () async {
      // A file where the folder has to be.
      await File('${dir.path}${Platform.pathSeparator}backups').writeAsString('x');
      await expectLater(requireSafetyBackup(db, 'merge'), throwsA(isA<NoSafetyCopy>()));
    });

    test('the pages that import ask for that copy', () {
      for (final f in ['automations_page', 'missing_page']) {
        final code = File('lib/shell/$f.dart').readAsStringSync();
        expect(code, contains('await requireSafetyBackup('));
        expect(code, isNot(contains('await safetyBackup(')));
      }
    });
  });
}
