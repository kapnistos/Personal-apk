import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Thrown when decrypting an encrypted Ember backup fails because the password
/// is incorrect or the file was modified.
class BackupWrongPasswordException implements Exception {
  const BackupWrongPasswordException([this.message = 'Wrong backup password or corrupted backup file']);
  final String message;

  @override
  String toString() => message;
}

/// Default PBKDF2-HMAC-SHA256 work factor for user-chosen backup passwords.
const defaultBackupKdfIterations = 210000;

/// Returns true if [raw] is a JSON-encoded encrypted Ember/Hub backup envelope.
bool isEncryptedBackup(String raw) {
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map && decoded['app'] == 'Hub' && decoded['encrypted'] == true;
  } catch (_) {
    return false;
  }
}

List<int> _randomBytes(int length) {
  final rng = Random.secure();
  return List<int>.generate(length, (_) => rng.nextInt(256));
}

/// Encrypts a plain Ember backup JSON string using PBKDF2-HMAC-SHA256 + AES-256-GCM. Beside the app, not in it: this is
/// seconds of work for a big backup, and the daily one is made while someone is using Ember.
Future<String> encryptBackupJson(
  String plainJson,
  String password, {
  int iterations = defaultBackupKdfIterations,
}) async {
  if (password.isEmpty) {
    throw ArgumentError.value(password, 'password', 'Backup password cannot be empty');
  }
  return Isolate.run(() => _encrypt(plainJson, password, iterations));
}

Future<String> _encrypt(String plainJson, String password, int iterations) async {
  final salt = _randomBytes(16);
  final nonce = _randomBytes(12);
  final kdf = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256);
  final key = await kdf.deriveKeyFromPassword(password: password, nonce: salt);
  final cipher = AesGcm.with256bits();
  final box = await cipher.encrypt(utf8.encode(plainJson), secretKey: key, nonce: nonce);
  return jsonEncode({
    'app': 'Hub',
    'encrypted': true,
    'kdf': 'pbkdf2-sha256',
    'iterations': iterations,
    'cipher': 'aes-256-gcm',
    'salt': base64Encode(salt),
    'nonce': base64Encode(box.nonce),
    'ciphertext': base64Encode(box.cipherText),
    'mac': base64Encode(box.mac.bytes),
    'createdAt': DateTime.now().toIso8601String(),
  });
}

/// Decrypts an encrypted Ember backup JSON envelope with [password].
/// Throws [FormatException] if the file is not a valid envelope, or
/// [BackupWrongPasswordException] if authentication fails.
Future<String> decryptBackupJson(String raw, String password) => Isolate.run(() => _decrypt(raw, password));

Future<String> _decrypt(String raw, String password) async {
  final decoded = jsonDecode(raw);
  if (decoded is! Map || decoded['app'] != 'Hub' || decoded['encrypted'] != true) {
    throw const FormatException('Not an encrypted Ember backup');
  }
  if (password.isEmpty) {
    throw const BackupWrongPasswordException('Enter your backup password to decrypt this file');
  }
  try {
    final iterations = (decoded['iterations'] as num?)?.toInt() ?? defaultBackupKdfIterations;
    final salt = base64Decode(decoded['salt'] as String);
    final nonce = base64Decode(decoded['nonce'] as String);
    final ciphertext = base64Decode(decoded['ciphertext'] as String);
    final macBytes = base64Decode(decoded['mac'] as String);

    final kdf = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256);
    final key = await kdf.deriveKeyFromPassword(password: password, nonce: salt);
    final cipher = AesGcm.with256bits();
    final clear = await cipher.decrypt(
      SecretBox(ciphertext, nonce: nonce, mac: Mac(macBytes)),
      secretKey: key,
    );
    return utf8.decode(clear);
  } on SecretBoxAuthenticationError {
    throw const BackupWrongPasswordException();
  } on FormatException {
    rethrow;
  } catch (e) {
    throw BackupWrongPasswordException('Could not decrypt backup: $e');
  }
}

/// The device would not say whether there is a backup password. What leaves the device must then not go out readable.
class BackupPasswordUnreadable implements Exception {
  const BackupPasswordUnreadable();
  @override
  String toString() => 'The backup password could not be read on this device. Try again, or set it again.';
}

/// Abstracts secure storage for the local backup password so tests can inject an in-memory store.
abstract class BackupPasswordStore {
  /// Null when none is set. Throws [BackupPasswordUnreadable] when that can't be told.
  Future<String?> read();
  Future<void> write(String? password);

  static BackupPasswordStore instance = _SecureBackupPasswordStore();

  /// The password for a copy that stays in the app's own folder, beside the database it was made from. There a copy
  /// without a password is better than no copy.
  static Future<String?> forLocalCopy() async {
    try {
      return await instance.read();
    } on BackupPasswordUnreadable {
      return null;
    }
  }
}

class _SecureBackupPasswordStore implements BackupPasswordStore {
  static const _storageKey = 'ember.backup.password';
  final _storage = const FlutterSecureStorage();

  @override
  Future<String?> read() async {
    try {
      final v = await _storage.read(key: _storageKey);
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      throw const BackupPasswordUnreadable();
    }
  }

  @override
  Future<void> write(String? password) async {
    if (password == null || password.isEmpty) {
      await _storage.delete(key: _storageKey);
    } else {
      await _storage.write(key: _storageKey, value: password);
    }
  }
}
