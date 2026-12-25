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

  test('a question for the microphone that went away with its window does not keep the microphone shut', () {
    final ask = RegExp(r'fun runWithPermission\(.*?\n    }\n', dotAll: true).firstMatch(kotlin('VoicePlugin'))![0]!;
    // "Busy" only while the question is on the window that is there now; else the old one is answered and forgotten.
    expect(ask, contains('if (pendingResult != null && activity != null && asking?.get() === activity) {'));
    expect(ask, matches(RegExp(r'pendingResult\?\.error\(.*pendingResult = result', dotAll: true)));
    expect(ask, contains('asking = WeakReference(activity)'));
  });

  test('Ember stays while it builds an app that was asked for in the talk panel', () {
    final stop = RegExp(r'val stop: Runnable = .*?\n    }\n', dotAll: true).firstMatch(kotlin('EmberEngine'))![0]!;
    expect(stop, matches(RegExp(r'MadeBuildService\.building -> stopSoon\(\).*else -> destroy\(\)', dotAll: true)));
  });

  test('a snoozed reminder whose time passed while the phone restarted still rings', () {
    final settle = RegExp(r'fun settle\(.*?\n    }\n', dotAll: true).firstMatch(kotlin('ReminderActions'))![0]!;
    expect(settle, contains('if (s.optLong("until") > now && s.optLong("tapped") !in unknown) drop('));
  });
}
