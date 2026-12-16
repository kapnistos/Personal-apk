import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/db/database.dart';
import '../../core/notification_ids.dart';
import '../../core/reminders.dart';
import 'made_builder.dart';

/// What happens to a build when Ember is not in front: the phone lets it go on, and a notification says it ended.
abstract final class MadeBackground {
  static const _channel = MethodChannel('ember/building');
  static const _notifications = madeIds;

  static bool get inFront {
    final s = WidgetsBinding.instance.lifecycleState;
    return s == null || s == AppLifecycleState.resumed;
  }

  static DateTime? _back;

  /// A page out of sight may run slower than usual: Ember is not in front, or was not a moment ago.
  static bool get slow => !inFront || (_back != null && DateTime.now().difference(_back!).inSeconds < 60);

  static String? _shown;

  /// Something short Ember waits for while another app is in front, such as a sign-in in the browser.
  static String? _waiting;
  static void wait(String? line) {
    _waiting = line;
    _tell();
  }

  static List<MadeJob> Function() _running = () => const [];

  static void _tell() {
    if (!Platform.isAndroid) return;
    final jobs = _running();
    final line = switch (jobs.length) {
      0 => _waiting,
      1 => '${jobs.first.change ? 'Changing' : 'Building'} ${jobs.first.name.isEmpty ? 'your app' : jobs.first.name}',
      final n => 'Building $n apps',
    };
    if (line == _shown) return;
    _shown = line;
    final more = jobs.isEmpty ? 'Come back when you have signed in' : 'Ember tells you when it is ready';
    unawaited(_channel.invokeMethod<void>('show', line == null ? null : '$line\n$more').catchError((_) {}));
  }

  /// Follows the builds from here on. Only Android pauses an app that is not in front and lets it ask for more time;
  /// a computer keeps going, and on an iPhone a build that was cut short starts again when Ember opens.
  static void follow(MadeBuilds builds) {
    AppLifecycleListener(onResume: () => _back = DateTime.now());
    if (!Platform.isAndroid && !Platform.isIOS) return;
    // The first build is when it is clear what a notification is for.
    var asked = false;
    builds.addListener(() {
      if (asked || !inFront || builds.running.isEmpty) return;
      asked = true;
      unawaited(Reminders.instance.askToNotify().catchError((_) {}));
    });
    if (!Platform.isAndroid) return;
    _running = () => builds.running;
    builds.addListener(_tell);
    _tell();
  }

  static Future<void> notify(MadeApp app, MadeJob job) => Reminders.instance.showNow(
    _notifications + app.uid.hashCode % 1000,
    doneText(app, job),
    job.running ? 'Tap to open it.' : job.error,
    payload: 'made:${app.uid}',
  );

  static String doneText(MadeApp app, MadeJob job) => job.running
      ? '${app.name} is ${job.change ? 'changed' : 'ready'}'
      : '${job.change || app.name != 'New app' ? app.name : 'Your app'} could not be ${job.change ? 'changed' : 'built'}';
}
