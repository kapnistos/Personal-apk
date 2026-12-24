// The non-urgent start-up work waits until after the first frames, and a failure in it never breaks start-up.
import 'package:fake_async/fake_async.dart'; // ignore: depend_on_referenced_packages
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/daily.dart';
import 'package:hub/core/startup.dart';

void main() {
  test('the housekeeping job does not run before the grace period is over', () {
    fakeAsync((async) {
      var ran = false;
      afterGrace(() => ran = true);
      async.elapse(startupGrace - const Duration(milliseconds: 1));
      expect(ran, isFalse);
      async.elapse(const Duration(milliseconds: 2));
      expect(ran, isTrue);
    });
  });

  test('an error in the job is reported and does not escape', () {
    fakeAsync((async) {
      Object? seen;
      Object? escaped;
      afterGrace(() => throw StateError('boom'), onError: (e, s) => seen = e).catchError((Object e) => escaped = e);
      async.elapse(startupGrace);
      expect(seen, isA<StateError>());
      expect(escaped, isNull);
    });
  });

  test('a step that fails does not stop the ones after it', () async {
    final ran = <String>[];
    final errors = <Object>[];
    Future<void> start(String name, {bool fails = false}) => attempt(() async {
      ran.add(name);
      if (fails) throw StateError(name);
    }, onError: (e, s) => errors.add(e));
    await start('sync', fails: true);
    await start('booking', fails: true);
    await start('reminders');
    expect(ran, ['sync', 'booking', 'reminders']);
    expect(errors, hasLength(2));
  });

  test('a daily job that failed is tried again the same day, one that worked is not', () async {
    var runs = 0;
    final daily = Daily(() async {
      if (++runs == 1) throw StateError('database is locked');
    }, clock: () => DateTime(2026, 12, 24, 9));
    await expectLater(daily.check(), throwsStateError);
    await daily.check();
    await daily.check();
    expect(runs, 2);
  });
}
