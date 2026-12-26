// A change made on the phone while a sync runs, at the moment the phone's clock is set back.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_schema.dart';
import 'package:hub/core/sync/sync_service.dart';

const _key = 'made-up-key-0123456789';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test('is still sent', () async {
    final s = SyncService.instance;
    final phone = AppDatabase(NativeDatabase.memory()), laptop = AppDatabase(NativeDatabase.memory());
    final advertised = SyncService.advertisedHosts;
    SyncService.advertisedHosts = () async => [];
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() async {
      await s.stop();
      await s.settled();
      SyncService.advertisedHosts = advertised;
      await server.close(force: true);
      await phone.close();
      await laptop.close();
    });
    final engine = SyncEngine(laptop);
    await engine.setRole('server');
    await SyncEngine(phone).recheckOnce();
    await SyncEngine(phone).saveState(lastPull: 1, lastPush: 1);

    /// Puts the clock the phone's changes go by five seconds back, or right again.
    Future<void> clock({required bool back}) async {
      for (final MapEntry(key: name, value: sql) in syncTriggers('notes').entries) {
        await phone.customStatement('DROP TRIGGER $name');
        await phone.customStatement(back ? sql.replaceAll("julianday('now')", "julianday('now', '-5 seconds')") : sql);
      }
    }

    Future<void> Function()? during;
    server.listen((r) async {
      if (r.uri.path == '/sealed') {
        final act = during;
        during = null;
        await act?.call();
      }
      await s.handle(r, engine, _key);
    });

    during = () async {
      await clock(back: true);
      await phone.saveNote(title: 'written meanwhile', body: 'x');
      await clock(back: false);
    };
    await s.configure(phone, mode: 'client', url: 'http://127.0.0.1:${server.port}', token: _key);
    await s.settled();
    expect(s.failures.value, 0, reason: s.status.value);
    for (var i = 0; i < 2; i++) {
      await s.syncNow();
      await s.settled();
    }
    expect([for (final n in await laptop.select(laptop.notes).get()) n.title], contains('written meanwhile'));
  });
}
