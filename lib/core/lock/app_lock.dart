import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path_provider/path_provider.dart';

import '../window_moves.dart';

/// Where the lock keeps its few values. The PIN is stored salted and hashed, never as typed, and only on this
/// device: lock settings are not part of backups or sync, so each phone or PC has its own PIN.
abstract class LockStore {
  Future<String?> read(String key);
  Future<void> write(String key, String? value);
}

/// The system's safe place could not be read, and there is a PIN in it. Not the same as having no PIN.
class LockUnreadable implements Exception {
  const LockUnreadable();
}

class SecureLockStore implements LockStore {
  SecureLockStore({FlutterSecureStorage? storage, Future<File> Function()? marker})
    : _storage = storage ?? const FlutterSecureStorage(),
      _marker = marker ?? _defaultMarker;

  final FlutterSecureStorage _storage;

  /// An empty file that is there while a PIN is set, so that a failed read isn't taken for "no PIN" (nor the other way
  /// around, on a device where the safe place never works).
  final Future<File> Function() _marker;

  static Future<File> _defaultMarker() async =>
      File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}lock.on');

  @override
  Future<String?> read(String key) async {
    try {
      final v = await _storage.read(key: key);
      if (key == AppLock._pinKey) await _mark(v != null);
      return v;
    } catch (_) {
      if (key == AppLock._pinKey && await _marked()) throw const LockUnreadable();
      return null;
    }
  }

  @override
  Future<void> write(String key, String? value) async {
    value == null ? await _storage.delete(key: key) : await _storage.write(key: key, value: value);
    if (key == AppLock._pinKey) await _mark(value != null);
  }

  Future<bool> _marked() async {
    try {
      return await (await _marker()).exists();
    } catch (_) {
      return false;
    }
  }

  Future<void> _mark(bool on) async {
    try {
      final f = await _marker();
      if (on == await f.exists()) return;
      on ? await f.create(recursive: true) : await f.delete();
    } catch (_) {
      // Only a help for a later failed read.
    }
  }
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
  LocalDeviceAuth({LocalAuthentication? auth}) : _auth = auth ?? LocalAuthentication();
  final LocalAuthentication _auth;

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
    // The prompt goes with the window it was opened in, and then never answers.
    final left = Completer<bool>();
    void moved() {
      if (!left.isCompleted) left.complete(false);
    }

    windowMoves.addListener(moved);
    try {
      return await Future.any([
        _auth.authenticate(
          localizedReason: reason,
          biometricOnly: biometricOnly && defaultTargetPlatform != TargetPlatform.windows,
          persistAcrossBackgrounding: true,
        ),
        left.future,
      ]);
    } catch (_) {
      return false;
    } finally {
      windowMoves.removeListener(moved);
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
  static const _triesKey = 'lock.tries';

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

  /// There is a PIN, but it could not be read. The app stays locked, with [retry], [unlockWithDevice] and in the end
  /// [openAnyway] as ways in.
  bool get unreadable => _unreadable;
  bool _unreadable = false;
  int _retries = 0;

  /// After this many failed [retry]s the app can be opened without the PIN: a broken safe place must not keep the
  /// owner out for good.
  static const retriesBeforeOpen = 3;
  bool get canOpenAnyway => _unreadable && _retries >= retriesBeforeOpen;

  bool get enabled => _pin != null || _unreadable;
  bool get locked => enabled && _locked;
  int get pinLength => _pin == null ? 0 : int.tryParse(_pin!.split(':').first) ?? 4;

  /// While the keypad is paused after too many wrong PINs, when it opens again.
  DateTime? get waitUntil => _waitUntil != null && _waitUntil!.isAfter(_clock()) ? _waitUntil : null;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    // The app waits for this before it draws anything, so the reads and the device check run side by side.
    final pin = _readPin(), bio = _store.read(_bioKey), after = _store.read(_afterKey), tries = _store.read(_triesKey);
    final available = device.available();
    await pin;
    _readTries(await tries);
    biometrics = await bio == 'on';
    lockAfterMinutes = int.tryParse(await after ?? '') ?? 1;
    _locked = enabled;
    biometricsAvailable = await available;
  }

  /// Reads the PIN; a safe place that is not ready yet gets a moment.
  Future<void> _readPin() async {
    for (var i = 0; ; i++) {
      try {
        _pin = await _store.read(_pinKey);
        _unreadable = false;
        return;
      } on LockUnreadable {
        if (i == 2) {
          _unreadable = true;
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }
  }

  /// Tries again to read a PIN that was [unreadable]. True when it worked.
  Future<bool> retry() async {
    await _readPin();
    if (_unreadable) {
      _retries++;
    } else if (!enabled) {
      _locked = false;
    }
    notifyListeners();
    return !_unreadable;
  }

  /// The phone's own screen lock (or Windows Hello) opens the app while the PIN is [unreadable]. The PIN stays set.
  Future<bool> unlockWithDevice() async {
    if (!_unreadable) return false;
    final ok = await _prompt(() => device.confirm('Unlock Ember', biometricOnly: false));
    if (ok) unlock();
    return ok;
  }

  void openAnyway() {
    if (canOpenAnyway) unlock();
  }

  /// Wrong tries are kept, so closing the app doesn't end the pause.
  void _saveTries() {
    final value = _wrong == 0 ? null : '$_wrong|${_waitUntil?.millisecondsSinceEpoch ?? 0}';
    unawaited(_store.write(_triesKey, value).catchError((_) {}));
  }

  void _readTries(String? raw) {
    final parts = (raw ?? '').split('|');
    if (parts.length != 2) return;
    _wrong = int.tryParse(parts[0]) ?? 0;
    final until = int.tryParse(parts[1]) ?? 0;
    if (until == 0) return;
    // Never longer than the longest pause, also when the clock was changed in between.
    final most = _clock().add(const Duration(seconds: _longestPause));
    final at = DateTime.fromMillisecondsSinceEpoch(until);
    _waitUntil = at.isAfter(most) ? most : at;
  }

  static const _longestPause = 3600;

  static String _hash(String salt, String pin) => sha256.convert(utf8.encode('$salt:$pin')).toString();

  /// Turns the lock on, or changes the PIN. [pin] is 4 to 8 digits.
  Future<void> setPin(String pin) async {
    assert(RegExp(r'^\d{4,8}$').hasMatch(pin));
    final rnd = Random.secure();
    final salt = base64Url.encode([for (var i = 0; i < 16; i++) rnd.nextInt(256)]);
    _pin = '${pin.length}:$salt:${_hash(salt, pin)}';
    _locked = false;
    _unreadable = false;
    _tryAgainFree();
    await _store.write(_pinKey, _pin);
    notifyListeners();
  }

  /// Turns the lock off and forgets the PIN.
  Future<void> remove() async {
    _pin = null;
    _locked = false;
    _unreadable = false;
    biometrics = false;
    _tryAgainFree();
    await _store.write(_pinKey, null);
    await _store.write(_bioKey, null);
    notifyListeners();
  }

  void _tryAgainFree() {
    if (_wrong == 0 && _waitUntil == null) return;
    _wrong = 0;
    _waitUntil = null;
    _saveTries();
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
      _tryAgainFree();
      return true;
    }
    _wrong++;
    if (_wrong >= freeTries) {
      // 30 seconds, then a minute, two, and so on.
      final seconds = 30 * pow(2, min(_wrong - freeTries, 10)).toInt();
      _waitUntil = _clock().add(Duration(seconds: min(seconds, _longestPause)));
    }
    _saveTries();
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
      _tryAgainFree();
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

  /// Whether a system prompt was up as the app went to the background.
  bool _leftForPrompt = false;

  /// The app went to the background.
  void paused() {
    if (!enabled || _locked) return;
    if (_leftAt == null) _leftForPrompt = _prompting;
    _leftAt ??= _clock();
  }

  /// The app is back. Locks when it was away for [lockAfterMinutes] or longer.
  void resumed() {
    final left = _leftAt;
    _leftAt = null;
    if (left == null || !enabled || _locked) return;
    // The prompt itself sends the app away for a moment, but it also stays up when the phone is put down.
    final minutes = _leftForPrompt ? max(1, lockAfterMinutes) : lockAfterMinutes;
    final away = _clock().difference(left);
    // Less than nothing: the clock was set back, so nobody knows how long it was.
    if (away.isNegative || away >= Duration(minutes: minutes)) {
      _locked = true;
      notifyListeners();
    }
  }

  /// Before something private (Finance, say): true right away when the lock is off; otherwise the owner confirms
  /// with biometrics, or the PIN through [askPin].
  Future<bool> confirm(Future<bool> Function() askPin, {String reason = 'Confirm it\'s you'}) async {
    if (!enabled) return true;
    // No PIN to compare with: only the device itself can tell.
    if (_unreadable && !await retry()) return _prompt(() => device.confirm(reason, biometricOnly: false));
    if (!enabled) return true;
    if (biometrics && biometricsAvailable && await _prompt(() => device.confirm(reason))) return true;
    return askPin();
  }
}
