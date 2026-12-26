// The app lock when Ember moves to another window (the talk panel over another app, and back).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/lock/app_lock.dart';
import 'package:hub/core/lock/lock_screen.dart';

class _NoDevice implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> confirm(String reason, {bool biometricOnly = true}) async => false;
}

void main() {
  late DateTime now;
  late AppLock lock;

  Future<void> open(WidgetTester t, {int after = 5}) async {
    now = DateTime(2026, 12, 25, 10);
    lock = AppLock(store: MemoryLockStore(), device: _NoDevice(), clock: () => now);
    await lock.load();
    await lock.setPin('1234');
    await lock.setLockAfter(after);
    await t.pumpWidget(
      MaterialApp(
        home: LockGate(lock: lock, child: const Text('private')),
      ),
    );
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  void go(WidgetTester t, List<AppLifecycleState> states) => states.forEach(t.binding.handleAppLifecycleStateChanged);

  // What Android sends when a window that is out of sight loses Ember to another one.
  const left = [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached,
  ];

  testWidgets('locks after a long time away, also when it comes back in another window', (t) async {
    await open(t);
    go(t, left);
    now = now.add(const Duration(hours: 3));
    go(t, [AppLifecycleState.resumed]);
    await t.pump();
    expect(lock.locked, isTrue);
    expect(find.text('private'), findsNothing);
  });

  testWidgets('stays open after a short time, and the next time away is counted anew', (t) async {
    await open(t);
    go(t, left);
    now = now.add(const Duration(minutes: 1));
    go(t, [AppLifecycleState.resumed]);
    await t.pump();
    expect(lock.locked, isFalse);
    now = now.add(const Duration(minutes: 30));
    go(t, left);
    now = now.add(const Duration(minutes: 1));
    go(t, [AppLifecycleState.resumed]);
    await t.pump();
    expect(lock.locked, isFalse);
    expect(find.text('private'), findsOneWidget);
  });
}
