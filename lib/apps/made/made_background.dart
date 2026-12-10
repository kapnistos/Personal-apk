import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/db/database.dart';
import '../../core/reminders.dart';
import 'made_builder.dart';

/// What happens to a build when Ember is not in front: the phone lets it go on, and a notification says it ended.
abstract final class MadeBackground {
  static const _channel = MethodChannel('ember/building');
  static const _notifications = 591000;

  static bool get inFront {
    final s = WidgetsBinding.instance.lifecycleState;
    return s == null || s == AppLifecycleState.resumed;
  }

  static DateTime? _back;

  /// A page out of sight may run slower than usual: Ember is not in front, or was not a moment ago.
  static bool get slow => !inFront || (_back != null && DateTime.now().difference(_back!).inSeconds < 60);

  static String? _shown;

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
    void tell() {
      final jobs = builds.running;
      final line = switch (jobs.length) {
        0 => null,
        1 => '${jobs.first.change ? 'Changing' : 'Building'} ${jobs.first.name.isEmpty ? 'your app' : jobs.first.name}',
        final n => 'Building $n apps',
      };
      if (line == _shown) return;
      _shown = line;
      unawaited(_channel.invokeMethod<void>('show', line).catchError((_) {}));
    }

    builds.addListener(tell);
    tell();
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
