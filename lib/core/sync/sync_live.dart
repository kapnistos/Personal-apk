/// Hearing about changes at once: a device asks `POST /wait` with the time of its last sync, and the computer answers
/// when it has something newer, or that there is nothing after [WaitingDevices.hold].
///
/// The answer is only yes or no. Everything else still goes through /sync, so a wait that breaks, or a computer that
/// can't do this, costs nothing but time: the timer of the client is still there.
///
/// It is sealed like every other request (see sync_seal.dart). The number of a request is taken when it opens, and its
/// answer is sealed with keys the request itself holds, so it may stay open past the life of its ticket. After a restart
/// of the computer the connection is gone, and the next sync makes a new session.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../db/database.dart';
import 'sync_engine.dart';
import 'sync_schema.dart';

/// Every change to a table that is synced.
Stream<void> syncedChanges(AppDatabase db) =>
    db.tableUpdates(TableUpdateQuery.onAllTables(db.allTables.where((t) => syncedTables.contains(t.actualTableName))));

// The computer.

/// The devices that wait for news on this computer.
class WaitingDevices {
  /// The longest a request stays open. Under a minute, as routers forget a connection that does nothing.
  @visibleForTesting
  static Duration hold = const Duration(seconds: 45);

  /// How often an open request gets a space, which shows the phone that the computer is still there, and how often the
  /// computer looks whether the phone is.
  @visibleForTesting
  static Duration beat = const Duration(seconds: 10);

  /// A change is often one of many (an import, someone typing). They count as one after this much quiet, or after
  /// [longest].
  @visibleForTesting
  static Duration quiet = const Duration(milliseconds: 500);
  @visibleForTesting
  static Duration longest = const Duration(seconds: 3);

  /// How many may wait at once. More are sent away, and use their timer.
  @visibleForTesting
  static int most = 16;

  final _open = <_Wait>{};

  @visibleForTesting
  int get count => _open.length;

  /// Goes up at every [release], so a request that was on its way in by then is not kept.
  int round = 0;

  /// Lets everyone go. Done once nothing reads the database any more.
  Future<void> release() async {
    round++;
    final all = _open.toList();
    for (final w in all) {
      w.end();
    }
    await Future.wait([for (final w in all) w.done.future]);
  }

  /// Answers one request with [body], unless a [release] came after [round] was read.
  Future<void> serve(HttpRequest req, SyncEngine engine, Object? body, {required int round}) async {
    if (body is! Map || body['since'] is! int) throw const FormatException('Not a question for news');
    final device = body['me'], res = req.response;
    // The same device again: it has given up on the one before.
    if (device is String) _open.where((w) => w.device == device).toList().forEach((w) => w.end());
    // Those that gave up count too until they are done, only not as fast: one device asking again and again would
    // otherwise pile up questions to the database.
    if (round != this.round || _open.where((w) => !w.over).length >= most || _open.length >= most * 2) {
      res.statusCode = HttpStatus.serviceUnavailable;
      return;
    }
    final wait = _Wait(engine, body['since'] as int, device is String ? device : null);
    _open.add(wait);
    // Straight out, also what is not a whole frame.
    res.bufferOutput = false;
    // Writing to a phone that is gone gives no error, but its connection is no longer there.
    final beats = Timer.periodic(beat, (_) => req.connectionInfo == null ? wait.end() : res.write(' '));
    final bool news;
    try {
      news = await wait.news();
    } finally {
      beats.cancel();
      _open.remove(wait);
      wait.done.complete();
    }
    res.write(jsonEncode({'news': news}));
  }
}

class _Wait {
  _Wait(this.engine, this.since, this.device);
  final SyncEngine engine;
  final int since;
  final String? device;
  final done = Completer<void>();
  bool over = false, _timeUp = false;
  var _signal = Completer<void>();
  Timer? _settle;
  Stopwatch? _changing;

  void _wake() {
    if (!_signal.isCompleted) _signal.complete();
  }

  void end() {
    over = true;
    _wake();
  }

  void _changed() {
    final left = WaitingDevices.longest - (_changing ??= Stopwatch()..start()).elapsed;
    _settle?.cancel();
    _settle = Timer(left < WaitingDevices.quiet ? left : WaitingDevices.quiet, _wake);
  }

  /// Whether something newer came before the time was up. Asks the database at the start, after changes and at the end,
  /// where the end is for what another program wrote.
  Future<bool> news() async {
    // Listens first: what changes during the first question is not missed.
    final changes = syncedChanges(engine.db).listen((_) => _changed(), onDone: end);
    final time = Timer(WaitingDevices.hold, () {
      _timeUp = true;
      _wake();
    });
    try {
      while (true) {
        if (over) return false;
        _signal = Completer();
        _changing = null;
        final last = _timeUp;
        if (await engine.hasNews(since, sendable: true)) return !over;
        if (last || over) return false;
        if (!_timeUp) await _signal.future;
      }
    } finally {
      time.cancel();
      _settle?.cancel();
      await changes.cancel();
    }
  }
}

// The phone.

/// What the computer said to a [askForNews]: [later] when it can't now (too many wait), [never] when it does not know
/// the question.
enum News { yes, no, later, never }

/// Asks the computer at [to] whether it has something newer than [since], and waits for it. An error when the connection
/// breaks, or when nothing at all comes for [silence].
Future<News> askForNews(
  http.Client client,
  Uri to,
  String token, {
  required int since,
  required String me,
  required Duration silence,
}) async {
  final req = http.Request('POST', to)
    ..headers.addAll({'authorization': 'Bearer $token', 'content-type': 'application/json'})
    ..body = jsonEncode({'since': since, 'me': me});
  final res = await client.send(req).timeout(silence);
  if (res.statusCode == HttpStatus.notFound) return News.never;
  if (res.statusCode != HttpStatus.ok) return News.later;
  final bytes = <int>[];
  await for (final chunk in res.stream.timeout(silence)) {
    bytes.addAll(chunk);
    if (bytes.length > 4096) throw const FormatException('Not an answer');
  }
  return switch (jsonDecode(utf8.decode(bytes))) {
    {'news': true} => News.yes,
    {'news': false} => News.no,
    _ => throw const FormatException('Not an answer'),
  };
}
