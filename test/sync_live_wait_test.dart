// Hearing of changes on the computer at once, and trying again soon after a failure.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_addresses.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_live.dart';
import 'package:hub/core/sync/sync_log.dart';
import 'package:hub/core/sync/sync_seal.dart';
import 'package:hub/core/sync/sync_service.dart';

const _key = 'made-up-key';
Duration ms(int n) => Duration(milliseconds: n);

/// A computer that answers like 1.2: sealed, without /wait and without compression. [says] is added to its answers.
class _Version12 {
  _Version12(this.engine, {this.says = const {}});
  final SyncEngine engine;
  final Map<String, Object?> says;
  final asked = <String>[];
  final _seals = SealedServer();

  Future<void> handle(HttpRequest req) async {
    final res = req.response;
    if (req.uri.path == '/hello') {
      final n = req.uri.queryParameters['n']!;
      final hello = helloAnswer(_key, n, host: req.headers.host ?? '', mine: const ['127.0.0.1']);
      res.write(jsonEncode({...hello, 'ticket': _seals.ticket(n)}));
      return res.close();
    }
    final inner = (await _seals.open(req, _key))!;
    asked.add(inner.uri.path);
    final out = inner.response;
    if (inner.uri.path != '/sync') {
      out.statusCode = 404;
      return out.close();
    }
    final body = jsonDecode(await utf8.decoder.bind(inner).join()) as Map<String, dynamic>;
    await engine.apply((body['changes'] as Map).cast<String, dynamic>());
    final now = await engine.serve();
    out.write(jsonEncode({'now': now, 'changes': await engine.collect(body['since'] as int), 'id': 'laptop', ...says}));
    return out.close();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final s = SyncService.instance;
  late SyncService laptop;
  late AppDatabase phone, computer;
  late SyncEngine engine;
  HttpServer? server;

  Future<HttpServer> listen(void Function(HttpRequest r) handle, [int port = 0]) async {
    for (var i = 0; ; i++) {
      try {
        final h = await HttpServer.bind('127.0.0.1', port)
          ..listen(handle);
        addTearDown(() => h.close(force: true));
        return h;
      } on SocketException {
        if (i == 40) rethrow;
        await Future<void>.delayed(ms(50));
      }
    }
  }

  Future<void> serve([int port = 0]) async =>
      server = await listen((r) => unawaited(laptop.handle(r, engine, _key)), port);

  Future<void> until(FutureOr<bool> Function() ok, [String what = '']) async {
    for (var i = 0; i < 400 && !await ok(); i++) {
      await Future<void>.delayed(ms(20));
    }
    expect(await ok(), isTrue, reason: '$what; status: ${s.status.value}');
  }

  Future<Set<String>> titles(AppDatabase db) async => {for (final n in await db.select(db.notes).get()) n.title};
  Future<void> connect(HttpServer to, {SyncService? as, AppDatabase? db, String key = _key}) =>
      (as ?? s).configure(db ?? phone, mode: 'client', url: 'http://127.0.0.1:${to.port}', token: key);
  int synced() => laptop.log.entries.value.where((e) => e.ok).length;

  /// Connected, and the wait open.
  Future<void> live() async {
    await serve();
    await connect(server!);
    await until(() => laptop.waiting.count == 1, 'the phone waits');
    // The first two rounds compare everything.
    await Future<void>.delayed(ms(1300));
    await until(() => laptop.waiting.count == 1, 'the phone waits again');
  }

  setUp(() async {
    phone = AppDatabase(NativeDatabase.memory());
    computer = AppDatabase(NativeDatabase.memory());
    laptop = SyncService.another();
    engine = SyncEngine(computer);
    await engine.setRole('server');
    SyncService.advertisedHosts = () async => [];
    SyncService.settle = ms(100);
    WaitingDevices.quiet = ms(50);
    WaitingDevices.beat = ms(100);
  });
  tearDown(() async {
    await s.stop();
    await s.settled();
    await laptop.stop();
    s.inFront = () => true;
    SyncService.settle = const Duration(seconds: 4);
    SyncService.silence = const Duration(seconds: 25);
    SyncService.calm = const Duration(seconds: 10);
    SyncService.retryAfter = [
      for (final n in const [5, 15, 30, 60]) Duration(seconds: n),
    ];
    WaitingDevices.quiet = ms(500);
    WaitingDevices.beat = const Duration(seconds: 10);
    WaitingDevices.hold = const Duration(seconds: 45);
    WaitingDevices.most = 16;
    await phone.close();
    await computer.close();
  });

  group('news', () {
    test('a change on the computer, and a deletion, reach the phone without the timer', () async {
      await live();
      final clock = Stopwatch()..start();
      final id = await computer.saveNote(title: 'from the computer', body: 'x');
      await until(() async => (await titles(phone)).contains('from the computer'));
      printOnFailure('took ${clock.elapsedMilliseconds} ms');
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
      await until(() => laptop.waiting.count == 1);
      await (computer.delete(computer.notes)..where((n) => n.id.equals(id))).go();
      await until(() async => (await titles(phone)).isEmpty);
    });

    test('nothing to tell: the same phone asks again without a sync, and late news still comes', () async {
      WaitingDevices.hold = ms(1200);
      await live();
      final before = synced();
      await Future<void>.delayed(ms(3000));
      expect(synced(), before);
      expect(laptop.waiting.count, lessThanOrEqualTo(1));
      // Written past drift, as another program would: found when the time is up.
      await computer.customStatement("INSERT INTO notes (title, body) VALUES ('quietly', 'x')");
      await until(() async => (await titles(phone)).contains('quietly'));
    });

    test('one phone syncing its own change wakes nobody over and over, nor do two phones', () async {
      final second = SyncService.another();
      final tablet = AppDatabase(NativeDatabase.memory());
      addTearDown(tablet.close);
      addTearDown(second.stop);
      await live();
      await connect(server!, as: second, db: tablet);
      await until(() => laptop.waiting.count == 2);
      await Future<void>.delayed(ms(1500));
      await until(() => laptop.waiting.count == 2);
      final before = synced();
      await phone.saveNote(title: 'mine', body: 'x');
      await until(() async => (await titles(tablet)).contains('mine'));
      await Future<void>.delayed(ms(1500));
      // The phone that sent it and the tablet that was told, and no echo of either.
      expect(synced() - before, 2);
      expect(laptop.waiting.count, 2);
    });

    test('a computer that always has news does not get a sync without end', () async {
      final old = _Version12(engine, says: {'wait': true});
      var asked = 0;
      final always = await listen((r) async {
        if (r.uri.path == '/hello') return old.handle(r);
        final inner = (await old._seals.open(r, _key))!;
        if (inner.uri.path == '/wait') {
          asked++;
          inner.response.write('{"news":true}');
        } else {
          old.asked.add(inner.uri.path);
          await inner.drain<void>();
          inner.response.write(jsonEncode({'now': SyncEngine.now(), 'changes': <String, Object?>{}, 'wait': true}));
        }
        await inner.response.close();
      });
      await connect(always);
      await until(() => asked >= 4);
      await Future<void>.delayed(ms(1500));
      expect(asked, lessThanOrEqualTo(5));
    });

    test('a row ahead of the clock is not news for ever', () async {
      await computer.saveNote(title: 'x', body: 'x');
      await computer.customStatement('DROP TRIGGER notes_sync_upd');
      await computer.customStatement('UPDATE notes SET srv = ?', [SyncEngine.now() + 3600000]);
      final now = await engine.serve();
      expect(await engine.hasNews(now), isTrue);
      expect(await engine.hasNews(now, sendable: true), isFalse);
    });

    test('calendars that stay on the computer are no news', () async {
      final now = await engine.serve();
      await computer.customStatement("INSERT INTO calendars (name, color, phone) VALUES ('p', 1, 'x')");
      expect(await engine.hasNews(now, sendable: true), isFalse);
    });
  });

  group('older versions', () {
    test('a computer on 1.2 is never asked to wait', () async {
      final old = _Version12(engine);
      await connect(await listen(old.handle));
      await until(() => old.asked.isNotEmpty && s.failures.value == 0 && s.encrypted.value == true);
      await s.settled();
      await phone.saveNote(title: 'a', body: 'x');
      await until(() async => (await titles(computer)).contains('a'));
      expect(old.asked.toSet(), {'/sync'});
      expect(s.failures.value, 0);
    });

    test('after a 404 to the wait it is not asked again, and that is no failure', () async {
      final old = _Version12(engine, says: {'wait': true});
      await connect(await listen(old.handle));
      Future<int> waits() async {
        for (var i = 0; i < 3; i++) {
          await s.syncNow();
          await Future<void>.delayed(ms(300));
        }
        return old.asked.where((p) => p == '/wait').length;
      }

      // A sync hangs up on a question whose answer is still on its way, so under load it can take a second one.
      final first = await waits();
      expect(first, inInclusiveRange(1, 3));
      expect(await waits(), first);
      expect(s.failures.value, 0);
      expect(s.log.entries.value.where((e) => !e.ok), isEmpty);
    });
  });

  group('the computer', () {
    http.Client client() {
      final c = SealedClient(http.Client(), pinned: (_) async => true, onUsed: (_, {required sealed}) async {});
      addTearDown(c.close);
      return c;
    }

    Uri at(String path) => Uri.parse('http://127.0.0.1:${server!.port}$path');
    Future<News> ask(String me, {String key = _key, http.Client? by}) =>
        askForNews(by ?? client(), at('/wait'), key, since: SyncEngine.now() + 9999, me: me, silence: ms(3000));

    test('needs the key, also without encryption', () async {
      await serve();
      for (final headers in [
        <String, String>{},
        {'authorization': 'Bearer wrong'},
      ]) {
        final res = await http.post(at('/wait'), headers: headers, body: '{"since":0}');
        expect(res.statusCode, 401);
      }
      expect(laptop.waiting.count, 0);
      final res = await http.post(at('/wait'), headers: {'authorization': 'Bearer $_key'}, body: 'nonsense');
      expect(res.statusCode, 400);
    });

    test('keeps a bounded number, one for each device, and answers others meanwhile', () async {
      WaitingDevices.most = 2;
      await serve();
      final first = ask('a');
      await until(() => laptop.waiting.count == 1);
      final again = ask('a');
      expect(await first, News.no);
      final b = ask('b');
      await until(() => laptop.waiting.count == 2);
      expect(await ask('c'), News.later);
      final ping = Stopwatch()..start();
      final res = await client().get(at('/ping'), headers: {'authorization': 'Bearer $_key'});
      expect(res.statusCode, 200);
      expect(ping.elapsed, lessThan(ms(2000)));
      final ended = Future.wait([
        for (final f in [again, b]) f.then((_) {}, onError: (_) {}),
      ]);
      await laptop.stop();
      expect(laptop.waiting.count, 0);
      await server!.close(force: true);
      await ended;
    });

    test('lets go of a device that hung up, long before the time is up', () async {
      await serve();
      final c = client();
      final gone = ask('a', by: c);
      unawaited(gone.then((_) {}, onError: (_) {}));
      await until(() => laptop.waiting.count == 1);
      await Future<void>.delayed(ms(250));
      c.close();
      await until(() => laptop.waiting.count == 0, 'released');
    });

    test('a question still on its way in when sync stops is not kept', () async {
      final h = await listen((r) {
        unawaited(laptop.handle(r, engine, _key));
        if (r.uri.path != '/hello') unawaited(laptop.waiting.release());
      });
      final to = Uri.parse('http://127.0.0.1:${h.port}/wait');
      expect(await askForNews(client(), to, _key, since: 1 << 50, me: 'a', silence: ms(3000)), News.later);
      expect(laptop.waiting.count, 0);
    });

    test('one device asking again and again does not pile up while the database is busy', () async {
      WaitingDevices.most = 2;
      await serve();
      final busy = Completer<void>(), started = Completer<void>();
      final work = computer.transaction(() async {
        await computer.customSelect('SELECT 1').get();
        started.complete();
        await busy.future;
      });
      await started.future;
      var most = 0;
      final all = [
        for (var i = 0; i < 12; i++)
          http
              .post(
                at('/wait'),
                headers: {'authorization': 'Bearer $_key'},
                body: jsonEncode({'since': 1 << 50, 'me': 'a'}),
              )
              .then((r) => r.statusCode),
      ];
      for (var i = 0; i < 25; i++) {
        await Future<void>.delayed(ms(20));
        if (laptop.waiting.count > most) most = laptop.waiting.count;
      }
      busy.complete();
      await work;
      expect(most, inInclusiveRange(1, 4));
      await laptop.waiting.release();
      expect((await Future.wait(all)).where((c) => c == 503), isNotEmpty);
    });

    test('an answer outlives the ticket it was asked with', () async {
      var clock = Duration.zero;
      final seals = SealedServer(clock: () => clock);
      final h = await listen((r) async {
        if (r.uri.path == '/hello') {
          final n = r.uri.queryParameters['n']!;
          r.response.write(
            jsonEncode({
              ...helloAnswer(_key, n, host: '127.0.0.1', mine: const ['127.0.0.1']),
              'ticket': seals.ticket(n),
            }),
          );
          return r.response.close();
        }
        final inner = (await seals.open(r, _key))!;
        clock += const Duration(hours: 1);
        await inner.drain<void>();
        inner.response.write('{"news":true}');
        return inner.response.close();
      });
      final to = Uri.parse('http://127.0.0.1:${h.port}/wait');
      expect(await askForNews(client(), to, _key, since: 1, me: 'a', silence: ms(3000)), News.yes);
    });
  });

  group('stopping', () {
    test('stop ends the wait on both sides, and nothing follows', () async {
      await live();
      await s.stop();
      await s.settled();
      final before = synced();
      await until(() => laptop.waiting.count == 0);
      await computer.saveNote(title: 'later', body: 'x');
      await Future<void>.delayed(ms(500));
      expect(synced(), before);
      expect(await titles(phone), isEmpty);
    });

    test('out of sight there is no wait and no retry; back in sight there is', () async {
      await live();
      s.inFront = () => false;
      s.sightChanged();
      await until(() => laptop.waiting.count == 0);
      await s.syncNow();
      await Future<void>.delayed(ms(300));
      expect(laptop.waiting.count, 0);
      s.inFront = () => true;
      s.sightChanged();
      await until(() => laptop.waiting.count == 1);
    });

    test('set up again, only the new setup waits', () async {
      await live();
      await connect(server!);
      await until(() => laptop.waiting.count == 1);
      await Future<void>.delayed(ms(500));
      expect(laptop.waiting.count, 1);
    });
  });

  group('trying again', () {
    test('a computer that restarts during a wait is found again soon, without a failure', () async {
      SyncService.retryAfter = [for (var i = 0; i < 8; i++) ms(200)];
      await live();
      final port = server!.port;
      await laptop.stop();
      await server!.close(force: true);
      // Another process: new secrets, so the old session is worth nothing.
      laptop = SyncService.another();
      await Future<void>.delayed(ms(300));
      await computer.saveNote(title: 'after the restart', body: 'x');
      await serve(port);
      await until(() async => (await titles(phone)).contains('after the restart'));
      expect(s.failures.value, 0);
      expect(s.log.entries.value.where((e) => !e.ok), isEmpty);
      await until(() => laptop.waiting.count == 1);
    });

    test('grows, ends, and leaves the count, the log and the network alone', () async {
      SyncService.retryAfter = [ms(100), ms(300), ms(600)];
      final tried = <Duration>[], clock = Stopwatch()..start();
      final prove = s.prove, mayLook = s.mayLook, networks = s.networks;
      addTearDown(() {
        s.prove = prove;
        s.mayLook = mayLook;
        s.networks = networks;
      });
      var looked = 0;
      s.prove = (url, token) async {
        tried.add(clock.elapsed);
        throw const SocketException('off');
      };
      s.mayLook = () => true;
      s.networks = () async {
        looked++;
        return [];
      };
      await serve();
      await connect(server!);
      await Future<void>.delayed(ms(2500));
      expect(tried, hasLength(4), reason: '$tried');
      for (final (i, wait) in SyncService.retryAfter.indexed) {
        expect(tried[i + 1] - tried[i], greaterThanOrEqualTo(wait - ms(20)));
      }
      expect(s.failures.value, 1);
      expect(await SyncLog.read(phone), hasLength(1));
      expect(looked, 1);

      // The rounds there always were still count, and a good one starts it all over.
      await s.syncNow();
      expect(s.failures.value, 2);
      s.prove = prove;
      await s.syncNow();
      expect(s.failures.value, 0);
      tried.clear();
      s.prove = (url, token) async {
        tried.add(clock.elapsed);
        throw const SocketException('off');
      };
      await s.syncNow();
      await until(() => tried.length >= 4);
    });

    test('a usual sync asked for during a quick retry looks around as it always did', () async {
      SyncService.retryAfter = [ms(100)];
      final prove = s.prove, mayLook = s.mayLook, networks = s.networks;
      addTearDown(() {
        s.prove = prove;
        s.mayLook = mayLook;
        s.networks = networks;
      });
      var looked = 0, tries = 0;
      final gate = Completer<void>();
      s.prove = (url, token) async {
        if (++tries == 2) await gate.future;
        throw const SocketException('off');
      };
      s.mayLook = () => true;
      s.networks = () async {
        looked++;
        return [];
      };
      await serve();
      await connect(server!);
      await until(() => tries == 2, 'the quick retry runs');
      expect(looked, 1);
      await s.syncNow();
      gate.complete();
      await s.settled();
      expect(looked, 2);
      expect(s.failures.value, 2);
    });

    test('a wrong key and a computer that stopped encrypting are left to the timer', () async {
      SyncService.retryAfter = [ms(50), ms(50)];
      await serve();
      await connect(server!, key: 'another key');
      await until(() => s.failures.value == 1);
      await Future<void>.delayed(ms(500));
      expect(s.failures.value, 1);
      expect(s.log.entries.value.single.reason, 'Wrong key');

      await connect(server!);
      await until(() => laptop.waiting.count == 1);
      var hellos = 0;
      final plain = await listen((r) {
        hellos++;
        r.response.write(
          jsonEncode(helloAnswer(_key, r.uri.queryParameters['n'] ?? '', host: '127.0.0.1', mine: const ['127.0.0.1'])),
        );
        unawaited(r.response.close());
      });
      await connect(plain);
      await until(() => s.failures.value == 1);
      final before = hellos;
      await Future<void>.delayed(ms(500));
      expect(hellos, before);
      expect(s.status.value, NotSealedAnyMore.text);
    });
  });
}
