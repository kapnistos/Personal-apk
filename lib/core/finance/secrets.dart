import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Keys for banks and brokers. They live only in this device's secure store (Android Keystore,
/// iOS Keychain, Windows Credential Manager), never in the database, backups or sync.
/// The device that holds them is the one that fetches finance data; the others receive it through sync.
class FinanceSecrets {
  FinanceSecrets([SecretStore? store]) : _s = store ?? SecureSecretStore();

  final SecretStore _s;

  static const _t212Key = 'fin.t212.key';
  static const _t212Secret = 'fin.t212.secret';
  static const _t212Demo = 'fin.t212.demo';
  static const _ebAppId = 'fin.eb.appId';
  static const _ebPem = 'fin.eb.pem';

  Future<(String, String, bool)?> trading212() async {
    final k = await _s.read(_t212Key);
    final s = await _s.read(_t212Secret);
    if (k == null || s == null || k.isEmpty || s.isEmpty) return null;
    return (k, s, await _s.read(_t212Demo) == '1');
  }

  Future<void> setTrading212(String key, String secret, {bool demo = false}) async {
    await _s.write(_t212Key, key.trim());
    await _s.write(_t212Secret, secret.trim());
    await _s.write(_t212Demo, demo ? '1' : '0');
  }

  Future<void> forgetTrading212() async {
    await _s.delete(_t212Key);
    await _s.delete(_t212Secret);
    await _s.delete(_t212Demo);
  }

  Future<(String, String)?> enableBanking() async {
    final id = await _s.read(_ebAppId);
    final pem = await _s.read(_ebPem);
    if (id == null || pem == null || id.isEmpty || pem.isEmpty) return null;
    return (id, pem);
  }

  Future<void> setEnableBanking(String appId, String pem) async {
    await _s.write(_ebAppId, appId.trim());
    await _s.write(_ebPem, pem.trim());
  }

  Future<void> forgetEnableBanking() async {
    await _s.delete(_ebAppId);
    await _s.delete(_ebPem);
  }

  static const _pending = 'fin.eb.pending';

  /// The bank link waiting for its code (state, bank, reconnect), as JSON.
  Future<String?> pendingLink() => _s.read(_pending);

  Future<void> setPendingLink(String? json) => json == null ? _s.delete(_pending) : _s.write(_pending, json);

  static const _finished = 'fin.eb.finished';

  /// The state of the last bank link that went through. Android can hand the same address over again later.
  Future<String?> finishedLink() => _s.read(_finished);

  Future<void> setFinishedLink(String state) => _s.write(_finished, state);

  /// True when this device holds any finance key, so it is the one that syncs.
  Future<bool> isSyncDevice() async => (await trading212()) != null || (await enableBanking()) != null;
}

abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureSecretStore implements SecretStore {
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
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// For tests.
class MemorySecretStore implements SecretStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}
