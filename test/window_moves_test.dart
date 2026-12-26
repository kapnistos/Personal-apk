// One Ember, two Android windows (its own and the talk panel's): what is left behind in the old one.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/launch_actions.dart';
import 'package:hub/core/lock/app_lock.dart';
import 'package:hub/core/lock/lock_screen.dart';
import 'package:hub/core/theme.dart';
import 'package:local_auth/local_auth.dart';

/// A prompt that went with its window: it never answers.
class _Gone implements LocalAuthentication {
  var asked = 0;

  @override
  Future<bool> isDeviceSupported() async => true;
  @override
  Future<bool> get canCheckBiometrics async => true;

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName != #authenticate) return super.noSuchMethod(i);
    asked++;
    return Completer<bool>().future;
  }
}

void main() {
  /// As QuickPlugin.kt says it.
  Future<void> native(String method, [Object? args]) =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        'app.hub.personal/quick',
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );

  testWidgets('a fingerprint prompt left in the other window ends, and is offered again in the new one', (t) async {
    AndroidLaunchActionSource();
    final prompts = _Gone();
    final store = MemoryLockStore();
    await AppLock(
      store: store,
      device: LocalDeviceAuth(auth: prompts),
    ).setPin('1234');
    store.values['lock.bio'] = 'on';
    final lock = AppLock(
      store: store,
      device: LocalDeviceAuth(auth: prompts),
    );
    await lock.load();
    expect(lock.locked, isTrue);

    final back = <Object?>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'SystemNavigator.setFrameworkHandlesBack') back.add(c.arguments);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        builder: (_, child) => LockGate(lock: lock, child: child!),
        home: const Text('Home'),
      ),
    );
    await t.pump();
    expect(prompts.asked, 1);

    var answered = false;
    unawaited(lock.tryBiometrics().then((ok) => answered = !ok));
    await t.pump();
    expect(answered, isFalse);
    expect(prompts.asked, 2);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    await native('left');
    await t.pump();
    expect(answered, isTrue, reason: 'whoever asked does not wait for ever');
    expect(prompts.asked, 2, reason: 'not before there is a window');

    back.clear();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(prompts.asked, 3);
    expect(back, [false], reason: 'the new window hears who takes Back');

    // Coming back to the same window asks for nothing more.
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(prompts.asked, 3);
    await native('left');
    await t.pump(const Duration(seconds: 2));
  });
}
