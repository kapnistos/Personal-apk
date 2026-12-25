// The Android side of Ember moving between its window and the talk panel's. There is no Android here, so these read the
// Kotlin: each stands for something that went wrong in 1.1.0.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String kotlin(String name) =>
    File('android/app/src/main/kotlin/app/hub/personal/$name.kt').readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('a tap on an alarm that opens a new window while Ember runs reaches Ember', () {
    final open = RegExp(
      r'fun configureFlutterEngine\(.*?\n    }\n',
      dotAll: true,
    ).firstMatch(kotlin('MainActivity'))![0]!;
    // Asked before attach, which starts Ember when it was not running.
    expect(
      open,
      matches(
        RegExp(r'val running = flutterEngine\.dartExecutor\.isExecutingDart.*EmberEngine\.attach\(', dotAll: true),
      ),
    );
    expect(
      open,
      contains(
        'if (fresh && running && intent.action in NOTIFICATION_TAPS) {\n'
        '            flutterEngine.activityControlSurface.onNewIntent(intent)\n',
      ),
    );
    expect(kotlin('MainActivity'), contains('setOf("SELECT_NOTIFICATION", "SELECT_FOREGROUND_NOTIFICATION")'));
  });
}
