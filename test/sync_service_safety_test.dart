// Sync over a real connection: another computer, slow answers, changes during a sync, and requests that make no sense.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_service.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final s = SyncService.instance;
  late AppDatabase phone, laptop;

  /// Serves [db] like Ember on a computer does. [before] runs ahead of each /sync.
  Future<String> serve(AppDatabase db, String key, {Future<void> Function()? before}) async {
    final engine = SyncEngine(db);
    await engine.setRole('server');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) async {
      if (r.uri.path == '/sync') await before?.call();
      await s.handle(r, engine, key);
    });
    return 'http://127.0.0.1:${server.port}';
  }

  Future<void> until(FutureOr<bool> Function() ok) async {
    for (var i = 0; i < 200 && !await ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(await ok(), isTrue, reason: 'status: ${s.status.value}');
  }

  Future<Set<String>> titles(AppDatabase db) async => {for (final n in await db.select(db.notes).get()) n.title};
  Future<void> connect(String url, String key) => s.configure(phone, mode: 'client', url: url, token: key);

  setUp(() {
    phone = AppDatabase(NativeDatabase.memory());
    laptop = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await s.stop();
    await s.settled();
    SyncService.patience = const Duration(seconds: 30);
    SyncService.maxSyncBytes = 256 * 1024 * 1024;
    await phone.close();
    await laptop.close();
  });

  for (final sameKey in [true, false]) {
    test('a new laptop gets everything the phone has, ${sameKey ? 'with the old key' : 'with a new key'}', () async {
      await laptop.saveNote(title: 'made on the old laptop', body: 'x');
      await phone.saveNote(title: 'made on the phone', body: 'x');
      await connect(await serve(laptop, 'key'), 'key');
      await until(() async => (await titles(phone)).length == 2 && (await titles(laptop)).length == 2);
      await s.stop();
      await s.settled();

      final fresh = AppDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);
      final key = sameKey ? 'key' : 'other';
      await connect(await serve(fresh, key), key);
      await until(() async => (await titles(fresh)).length == 2);
      expect(await titles(phone), {'made on the old laptop', 'made on the phone'});
    });
  }

  test('only another computer makes a phone compare everything again', () async {
    final e = SyncEngine(phone);
    Future<bool> meet(String? id, String mark) => e.meet(id: id, mark: mark);
    await e.saveState(lastPull: 5, lastPush: 5);
    expect(await meet(null, 'k1'), isFalse, reason: 'the first one after this update, still an older version');
    expect(await meet('a', 'k1'), isFalse, reason: 'that computer was updated');
    expect(await meet('a', 'k2'), isFalse, reason: 'the same computer with a new key');
    expect(await e.state(), {'lastPull': 5, 'lastPush': 5});
    expect(await meet('b', 'k2'), isTrue);
    expect(await e.state(), {'lastPull': 0, 'lastPush': -1});
    expect(await meet('b', 'k2'), isFalse);
    expect(await meet(null, 'k3'), isTrue, reason: 'an older version, known by its key only');
  });

  test('a PC that used to follow another computer hands out everything it has', () async {
    // It came by sync, so on this PC it does not count as its own change.
    final engine = SyncEngine(laptop);
    await engine.setRole('client');
    final from = SyncEngine(phone);
    await phone.saveNote(title: 'from before', body: 'x');
    await engine.apply(await from.collect(0));
    final url = await serve(laptop, 'key');
    final res = await http.post(
      Uri.parse('$url/sync'),
      headers: {'authorization': 'Bearer key'},
      body: jsonEncode({
        'since': 0,
        'changes': {'rows': <String, Object?>{}, 'tombstones': <Object?>[]},
      }),
    );
    final notes = ((jsonDecode(res.body) as Map)['changes'] as Map)['rows']['notes'] as List?;
    expect(notes?.single, containsPair('title', 'from before'));
  });

  test('a change made while a sync runs goes out right after it', () async {
    final arrived = Completer<void>(), go = Completer<void>();
    final url = await serve(
      laptop,
      'key',
      before: () async {
        if (!arrived.isCompleted) arrived.complete();
        await go.future;
      },
    );
    await SyncEngine(phone).recheckOnce();
    await SyncEngine(phone).saveState(lastPull: 1, lastPush: 1);
    await connect(url, 'key');
    await arrived.future;
    await phone.saveNote(title: 'meanwhile', body: 'x');
    unawaited(s.syncSoon()); // What the listener does a few seconds after a change.
    go.complete();
    await s.settled();
    expect(await titles(laptop), {'meanwhile'});
  });

  test('a first sync may take longer than an everyday one', () async {
    SyncService.patience = const Duration(milliseconds: 400);
    final url = await serve(laptop, 'key', before: () => Future.delayed(const Duration(milliseconds: 900)));
    await phone.saveNote(title: 'first', body: 'x');
    await connect(url, 'key');
    await until(() => s.status.value.startsWith('Synced') || s.failures.value > 0);
    expect(s.failures.value, 0, reason: s.status.value);
  });

  test('an answer that comes after sync was switched off is not taken in', () async {
    final arrived = Completer<void>(), go = Completer<void>();
    await laptop.saveNote(title: 'too late', body: 'x');
    final url = await serve(
      laptop,
      'key',
      before: () {
        arrived.complete();
        return go.future;
      },
    );
    await connect(url, 'key');
    await arrived.future;
    await s.configure(phone, mode: 'off', url: '', token: '');
    go.complete();
    await s.settled();
    expect(await titles(phone), isEmpty);
    expect((await SyncEngine(phone).state())['lastPull'], 0);
  });

  test('a request that makes no sense is refused and changes nothing', () async {
    final url = Uri.parse('${await serve(laptop, 'key')}/sync');
    Future<int> post(Object body, {String key = 'key'}) async =>
        (await http.post(url, headers: {'authorization': 'Bearer $key'}, body: body)).statusCode;
    expect(await post('{"since": 0'), 400);
    expect(await post('[]'), 400);
    expect(await post('{"since": "x", "changes": {}}'), 400);
    expect(await post('{"since": 1}'), 400);
    expect(await post(<int>[0x7b, 0xff, 0xfe]), 400);
    expect(await post('{}', key: 'ke'), 401);
    expect(await post('{}', key: 'keyy'), 401);
    SyncService.maxSyncBytes = 100;
    expect(await post('{"since": 1, "changes": {"x": "${'x' * 200}"}}'), 413);
    expect(await titles(laptop), isEmpty);
  });

  test('the key has to match whole', () {
    expect(SyncService.rightKey('Bearer abc', 'abc'), isTrue);
    for (final h in [null, '', 'abc', 'Bearer ab', 'Bearer abcd', 'bearer abc']) {
      expect(SyncService.rightKey(h, 'abc'), isFalse, reason: '$h');
    }
  });
}
