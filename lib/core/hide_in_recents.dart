import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'lock/app_lock.dart';

const _channel = MethodChannel('app.hub.personal/recents');

/// Keeps what is open out of Android's list of recent apps while the app lock is on. iPhone is covered by the lock
/// itself, see lock_screen.dart.
void hideInRecents(AppLock lock) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  var told = false;
  void tell() {
    if (lock.enabled == told) return;
    told = lock.enabled;
    unawaited(_channel.invokeMethod<void>('hide', told).catchError((_) {}));
  }

  lock.addListener(tell);
  tell();
}
