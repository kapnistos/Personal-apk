import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/backup_crypto.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/lock/app_lock.dart';
import 'package:hub/core/lock/lock_screen.dart';

class _Device implements DeviceAuth {
  bool says = false;
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> confirm(String reason, {bool biometricOnly = true}) async => says;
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
