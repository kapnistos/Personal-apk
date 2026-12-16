import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../lock/app_lock.dart';
import 'shared_text.dart';

/// Text another app shared, as the phone handed it over.
class SharePayload {
  const SharePayload(this.text, {this.subject});
  final String text;
  final String? subject;
}

/// Where shares come from. On Android it is the system share sheet; tests give their own.
abstract class ShareSource {
  /// What was shared to start the app, once; null when it was opened normally.
  Future<SharePayload?> initial();

  /// Shares that come while the app is running.
  Stream<SharePayload> get incoming;
}

/// Android: ShareActivity and SharePlugin in android/app/src/main/kotlin.
class AndroidShareSource implements ShareSource {
  AndroidShareSource() {
    // Set before [initial] is asked, which tells the Android side that later shares can come straight here.
    _channel.setMethodCallHandler((call) async {
      final p = _read(call.arguments);
      if (call.method == 'shared' && p != null) _incoming.add(p);
    });
  }

  static const _channel = MethodChannel('app.hub.personal/share');
  final _incoming = StreamController<SharePayload>.broadcast();

  static SharePayload? _read(Object? args) {
    if (args is! Map) return null;
    final text = args['text'];
    if (text is! String || text.trim().isEmpty) return null;
    final subject = args['subject'];
    return SharePayload(text, subject: subject is String ? subject : null);
  }

  @override
  Future<SharePayload?> initial() async {
    try {
      return _read(await _channel.invokeMethod<Object?>('initial'));
    } catch (_) {
      return null;
    }
  }

  @override
  Stream<SharePayload> get incoming => _incoming.stream;
}

/// Windows and iPhone: nothing comes in yet (an iPhone share extension is future work).
class NoShareSource implements ShareSource {
  const NoShareSource();
  @override
  Future<SharePayload?> initial() async => null;
  @override
  Stream<SharePayload> get incoming => const Stream.empty();
}

ShareSource platformShareSource() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android ? AndroidShareSource() : const NoShareSource();

/// Takes shares from [source] and opens the "Save to Ember" sheet for each, through [open]. With the app lock on,
/// a share waits until the app is unlocked, so nothing shows over or under the lock screen.
class ShareIntake {
  ShareIntake({required this.source, required this.open, AppLock? lock}) : lock = lock ?? AppLock.instance;

  final ShareSource source;
  final AppLock lock;
  final Future<void> Function(SharedText shared) open;
  StreamSubscription<SharePayload>? _sub;

  Future<void> start() async {
    _sub = source.incoming.listen(take);
    final first = await source.initial();
    if (first != null) await take(first);
  }

  Future<void> take(SharePayload p) async {
    final shared = parseShared(p.text, subject: p.subject);
    if (shared.title.isEmpty && !shared.isLink) return;
    await _unlocked();
    await open(shared);
  }

  Future<void> _unlocked() {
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

  Future<void> dispose() async => _sub?.cancel();
}
