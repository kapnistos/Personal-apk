import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

/// Where the lock keeps its few values. The PIN is stored salted and hashed, never as typed, and only on this
/// device: lock settings are not part of backups or sync, so each phone or PC has its own PIN.
abstract class LockStore {
  Future<String?> read(String key);
  Future<void> write(String key, String? value);
}

class SecureLockStore implements LockStore {
  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String key, String? value) =>
      value == null ? _storage.delete(key: key) : _storage.write(key: key, value: value);
}

/// For tests.
class MemoryLockStore implements LockStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async => value == null ? values.remove(key) : values[key] = value;
}

/// Fingerprint, face or Windows Hello, through the system's own prompt.
abstract class DeviceAuth {
  /// Whether this device can show a fingerprint, face or Windows Hello prompt at all.
  Future<bool> available();

  /// Asks the system to confirm it's the owner. [biometricOnly] false also allows the phone's own PIN or pattern.
  Future<bool> confirm(String reason, {bool biometricOnly = true});
}

class LocalDeviceAuth implements DeviceAuth {
  final _auth = LocalAuthentication();

  @override
  Future<bool> available() async {
    if (kIsWeb) return false;
    try {
      return await _auth.isDeviceSupported() && await _auth.canCheckBiometrics;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> confirm(String reason, {bool biometricOnly = true}) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        biometricOnly: biometricOnly && defaultTargetPlatform != TargetPlatform.windows,
        persistAcrossBackgrounding: true,
      );
    } catch (_) {
      return false;
    }
  }
}

/// How long the app may sit in the background before it asks for the PIN again.
const lockAfterChoices = {0: 'Right away', 1: '1 min', 5: '5 min', 15: '15 min'};

/// The optional app lock: a PIN, plus fingerprint, face or Windows Hello when the device has it.
///
/// Off until the owner sets a PIN in Settings → Privacy. When on, the app opens locked and locks again after it has
/// been in the background for [lockAfterMinutes]. Other parts of the app can ask for the owner with [confirm]
/// before showing something private (Finance does).
class AppLock extends ChangeNotifier {
  AppLock({LockStore? store, DeviceAuth? device, DateTime Function()? clock})
    : _store = store ?? SecureLockStore(),
      device = device ?? LocalDeviceAuth(),
      _clock = clock ?? DateTime.now;

  static AppLock instance = AppLock();

  static const _pinKey = 'lock.pin';
  static const _bioKey = 'lock.bio';
  static const _afterKey = 'lock.after';

  /// Wrong PINs allowed before the keypad pauses.
  static const freeTries = 5;

  final LockStore _store;
  final DeviceAuth device;
  final DateTime Function() _clock;

  String? _pin;
  bool _loaded = false;
  bool _locked = false;
  bool biometrics = false;
  bool biometricsAvailable = false;
  int lockAfterMinutes = 1;
  DateTime? _leftAt;
  int _wrong = 0;
  DateTime? _waitUntil;

  /// True while a system prompt is up, so the pause it causes doesn't count as leaving the app.
  bool _prompting = false;

  bool get enabled => _pin != null;
  bool get locked => enabled && _locked;
  int get pinLength => _pin == null ? 0 : int.tryParse(_pin!.split(':').first) ?? 4;

  /// While the keypad is paused after too many wrong PINs, when it opens again.
  DateTime? get waitUntil => _waitUntil != null && _waitUntil!.isAfter(_clock()) ? _waitUntil : null;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    // The app waits for this before it draws anything, so the reads and the device check run side by side.
    final pin = _store.read(_pinKey), bio = _store.read(_bioKey), after = _store.read(_afterKey);
    final available = device.available();
    _pin = await pin;
    biometrics = await bio == 'on';
    lockAfterMinutes = int.tryParse(await after ?? '') ?? 1;
    _locked = enabled;
    biometricsAvailable = await available;
  }

  static String _hash(String salt, String pin) => sha256.convert(utf8.encode('$salt:$pin')).toString();

  /// Turns the lock on, or changes the PIN. [pin] is 4 to 8 digits.
  Future<void> setPin(String pin) async {
    assert(RegExp(r'^\d{4,8}$').hasMatch(pin));
    final rnd = Random.secure();
    final salt = base64Url.encode([for (var i = 0; i < 16; i++) rnd.nextInt(256)]);
    _pin = '${pin.length}:$salt:${_hash(salt, pin)}';
    _locked = false;
    _wrong = 0;
    await _store.write(_pinKey, _pin);
    notifyListeners();
  }

  /// Turns the lock off and forgets the PIN.
  Future<void> remove() async {
    _pin = null;
    _locked = false;
    biometrics = false;
    await _store.write(_pinKey, null);
    await _store.write(_bioKey, null);
    notifyListeners();
  }

  Future<void> setBiometrics(bool on) async {
    biometrics = on;
    await _store.write(_bioKey, on ? 'on' : 'off');
    notifyListeners();
  }

  Future<void> setLockAfter(int minutes) async {
    lockAfterMinutes = minutes;
    await _store.write(_afterKey, '$minutes');
    notifyListeners();
  }

  /// Whether [pin] is right, without unlocking. Wrong tries count towards the pause.
  bool matches(String pin) {
    final parts = _pin?.split(':');
    if (parts == null || parts.length != 3) return false;
    if (waitUntil != null) return false;
    if (_hash(parts[1], pin) == parts[2]) {
      _wrong = 0;
      _waitUntil = null;
      return true;
    }
    _wrong++;
    if (_wrong >= freeTries) {
      // 30 seconds, then a minute, two, and so on.
      final seconds = 30 * pow(2, _wrong - freeTries).toInt();
      _waitUntil = _clock().add(Duration(seconds: min(seconds, 3600)));
    }
    notifyListeners();
    return false;
  }

  /// Unlocks when [pin] is right.
  bool tryPin(String pin) {
    if (!matches(pin)) return false;
    unlock();
    return true;
  }

  void unlock() {
    if (!_locked) return;
    _locked = false;
    notifyListeners();
  }

  /// Locks straight away (the lock button, or tests).
  void lockNow() {
    if (!enabled || _locked) return;
    _locked = true;
    notifyListeners();
  }

  /// Asks for a fingerprint, face or Windows Hello. True when it worked.
  Future<bool> tryBiometrics({String reason = 'Unlock Ember'}) async {
    if (!enabled || !biometrics || !biometricsAvailable) return false;
    final ok = await _prompt(() => device.confirm(reason));
    if (ok) {
      _wrong = 0;
      _waitUntil = null;
      unlock();
    }
    return ok;
  }

  /// Forgot the PIN: the phone's own screen lock (or Windows Hello) proves it's the owner, and the app lock is
  /// switched off so a new PIN can be set. False when the device has no screen lock to check.
  Future<bool> resetWithDevice() async {
    final ok = await _prompt(() => device.confirm('Confirm it\'s you to reset the app PIN', biometricOnly: false));
    if (ok) await remove();
    return ok;
  }

  Future<bool> _prompt(Future<bool> Function() run) async {
    _prompting = true;
    try {
      return await run();
    } finally {
      // The resume that follows the prompt comes a moment later.
      Future<void>.delayed(const Duration(milliseconds: 800), () => _prompting = false);
    }
  }

  /// The app went to the background.
  void paused() {
    if (_prompting || !enabled || _locked) return;
    _leftAt ??= _clock();
  }

  /// The app is back. Locks when it was away for [lockAfterMinutes] or longer.
  void resumed() {
    final left = _leftAt;
    _leftAt = null;
    if (left == null || !enabled || _locked) return;
    if (_clock().difference(left) >= Duration(minutes: lockAfterMinutes)) {
      _locked = true;
      notifyListeners();
    }
  }

  /// Before something private (Finance, say): true right away when the lock is off; otherwise the owner confirms
  /// with biometrics, or the PIN through [askPin].
  Future<bool> confirm(Future<bool> Function() askPin, {String reason = 'Confirm it\'s you'}) async {
    if (!enabled) return true;
    if (biometrics && biometricsAvailable && await _prompt(() => device.confirm(reason))) return true;
    return askPin();
  }
}
