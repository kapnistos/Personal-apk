import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'lock/app_lock.dart';
import 'window_moves.dart';

/// What a quick-capture launch asks for: a long-press shortcut on the Ember icon, a button of a home screen widget, the
/// "Add task" tile in Android's Quick Settings, or both volume buttons held (or the "Talk to Ember" tile) to talk.
enum LaunchAction {
  newTask('task'),
  newNote('note'),
  addExpense('expense'),
  newEvent('event'),
  talk('talk');

  const LaunchAction(this.id);

  /// The name the Android side sends (QuickPlugin.kt).
  final String id;

  static LaunchAction? fromId(Object? id) {
    for (final a in values) {
      if (a.id == id) return a;
    }
    return null;
  }
}

/// Whether Ember now shows only its talk panel, over another app (TalkOverActivity.kt).
final talkOver = ValueNotifier<bool>(false);

/// Where launch actions come from. On Android it is the shortcuts and the tile; tests give their own.
abstract class LaunchActionSource {
  /// The action that started the app, once; null when it was opened normally.
  Future<LaunchAction?> initial();

  /// Actions that come while the app is running.
  Stream<LaunchAction> get incoming;
}

/// Android: QuickActivity, QuickTileService and QuickPlugin in android/app/src/main/kotlin.
class AndroidLaunchActionSource implements LaunchActionSource {
  AndroidLaunchActionSource() {
    // Set before [initial] is asked, which tells the Android side that later actions can come straight here.
    _channel.setMethodCallHandler((call) async {
      final a = LaunchAction.fromId(call.arguments);
      if (call.method == 'open' && a != null) _incoming.add(a);
      if (call.method == 'over') talkOver.value = call.arguments == true;
      if (call.method == 'left') windowMoves.value++;
    });
  }

  static const _channel = MethodChannel('app.hub.personal/quick');

  /// The talk panel over another app closed: takes its window away.
  static Future<void> leave() async {
    try {
      await _channel.invokeMethod<void>('leave');
    } catch (_) {}
  }

  /// Android's Accessibility settings, where the volume buttons are linked to the talk panel.
  static Future<void> shortcutSettings() async {
    try {
      await _channel.invokeMethod<void>('shortcutSettings');
    } catch (_) {}
  }

  final _incoming = StreamController<LaunchAction>.broadcast();

  @override
  Future<LaunchAction?> initial() async {
    try {
      return LaunchAction.fromId(await _channel.invokeMethod<Object?>('initial'));
    } catch (_) {
      return null;
    }
  }

  @override
  Stream<LaunchAction> get incoming => _incoming.stream;
}

/// Windows and iPhone: no shortcuts or tiles yet.
class NoLaunchActionSource implements LaunchActionSource {
  const NoLaunchActionSource();
  @override
  Future<LaunchAction?> initial() async => null;
  @override
  Stream<LaunchAction> get incoming => const Stream.empty();
}

LaunchActionSource platformLaunchActionSource() => !kIsWeb && defaultTargetPlatform == TargetPlatform.android
    ? AndroidLaunchActionSource()
    : const NoLaunchActionSource();

/// Done once [lock] is open: straight away when it is, or when the person unlocks.
Future<void> untilUnlocked(AppLock lock) {
  if (!lock.locked) return Future.value();
  final done = Completer<void>();
  void check() {
    if (lock.locked || done.isCompleted) return;
    lock.removeListener(check);
    done.complete();
  }

  lock.addListener(check);
  return done.future;
}

/// Takes actions from [source], on a cold start and while running, and opens the matching editor through [open].
/// With the app lock on, an action waits until the app is unlocked, so nothing shows over or under the lock screen.
class LaunchActions {
  LaunchActions({required this.source, required this.open, AppLock? lock}) : lock = lock ?? AppLock.instance;

  final LaunchActionSource source;
  final AppLock lock;
  final Future<void> Function(LaunchAction action) open;
  StreamSubscription<LaunchAction>? _sub;

  Future<void> start() async {
    _sub = source.incoming.listen(take);
    final first = await source.initial();
    if (first != null) await take(first);
  }

  Future<void> take(LaunchAction a) async {
    await untilUnlocked(lock);
    await open(a);
  }

  Future<void> dispose() async => _sub?.cancel();
}
