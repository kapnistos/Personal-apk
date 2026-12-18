// The non-urgent start-up work waits until after the first frames, and a failure in it never breaks start-up.
import 'package:fake_async/fake_async.dart'; // ignore: depend_on_referenced_packages
import 'package:flutter_test/flutter_test.dart';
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
}
