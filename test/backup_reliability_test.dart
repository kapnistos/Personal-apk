import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/backup_crypto.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/drive_backup.dart';

class _MemoryDriveStore implements DriveCredentialStore {
  DriveCredentials? value;

  @override
  Future<DriveCredentials?> read() async => value;

  @override
  Future<void> write(DriveCredentials? creds) async {
    value = creds;
  }
}

void main() {
  group('Backup AES-256-GCM encryption', () {
    test('encryptBackupJson and decryptBackupJson round-trip cleanly', () async {
      const plain = '{"app":"Hub","version":14,"tables":{"notes":[{"id":1,"title":"Secret"}]}}';
      final enc = await encryptBackupJson(plain, 'my-strong-pass', iterations: 1000);
      expect(isEncryptedBackup(enc), isTrue);
      expect(enc.contains('Secret'), isFalse);

      final dec = await decryptBackupJson(enc, 'my-strong-pass');
      expect(dec, plain);
    });

    test('decryptBackupJson throws BackupWrongPasswordException on wrong password or tampered bytes', () async {
      const plain = '{"app":"Hub","version":14,"tables":{}}';
      final enc = await encryptBackupJson(plain, 'correct-horse', iterations: 1000);

      await expectLater(
        () => decryptBackupJson(enc, 'wrong-horse'),
        throwsA(isA<BackupWrongPasswordException>()),
      );

      final map = jsonDecode(enc) as Map<String, dynamic>;
      final cipherBytes = base64Decode(map['ciphertext'] as String);
      cipherBytes[0] ^= 0xFF;
      map['ciphertext'] = base64Encode(cipherBytes);
      await expectLater(
        () => decryptBackupJson(jsonEncode(map), 'correct-horse'),
        throwsA(isA<BackupWrongPasswordException>()),
      );
    });
  });

  group('Backup dry-run restore verification', () {
    test('verifyBackup succeeds on plain and encrypted backups and validates SQLite integrity', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.addTodo('Buy coffee');
      await db.saveNote(title: 'Lab', body: 'Check specimen #14');

      final plain = await backupJson(db);
      final plainRes = await verifyBackup(plain);
      expect(plainRes.ok, isTrue);
      expect(plainRes.encrypted, isFalse);
      expect(plainRes.integrityOk, isTrue);
      expect(plainRes.rows, greaterThan(0));

      final encrypted = await encryptBackupJson(plain, 'verify-pass', iterations: 1000);
      final encRes = await verifyBackup(encrypted, password: 'verify-pass');
      expect(encRes.ok, isTrue);
      expect(encRes.encrypted, isTrue);
      expect(encRes.integrityOk, isTrue);
      expect(encRes.rows, plainRes.rows);

      final wrongRes = await verifyBackup(encrypted, password: 'nope');
      expect(wrongRes.ok, isFalse);
      expect(wrongRes.integrityOk, isFalse);
    });

    test('backupLabel formats pre-upgrade safety backups clearly', () {
      final f = File('/tmp/hub-2026-12-11-upgrade-v13-to-v14-130500.json');
      expect(backupLabel(f), contains('before upgrade v13→v14'));
    });
  });

  group('DriveBackupService', () {
    test('refreshes expired token, uploads backup, prunes old copies, and downloads', () async {
      final store = _MemoryDriveStore()
        ..value = DriveCredentials(
          clientId: 'client-123',
          accessToken: 'expired-tok',
          refreshToken: 'ref-456',
          expiresAt: DateTime.now().subtract(const Duration(minutes: 10)),
          email: 'user@example.com',
        );

      final deletedIds = <String>[];
      var refreshed = false;
      final client = MockClient((req) async {
        if (req.url.host == 'oauth2.googleapis.com' && req.url.path == '/token') {
          refreshed = true;
          return http.Response(jsonEncode({'access_token': 'fresh-tok', 'expires_in': 3600}), 200);
        }
        expect(req.headers['Authorization'], 'Bearer fresh-tok');
        if (req.method == 'POST' && req.url.path.contains('/upload/drive/v3/files')) {
          return http.Response(
            jsonEncode({
              'id': 'file-new',
              'name': 'ember-backup-2026-12-11.json',
              'size': '128',
              'modifiedTime': '2026-12-11T12:00:00.000Z',
            }),
            200,
          );
        }
        if (req.method == 'GET' && req.url.queryParameters['alt'] == 'media') {
          return http.Response('{"app":"Hub","encrypted":true}', 200);
        }
        if (req.method == 'GET' && req.url.path == '/drive/v3/files') {
          return http.Response(
            jsonEncode({
              'files': [
                {'id': 'file-new', 'name': 'ember-backup-2026-12-11.json', 'size': '128', 'modifiedTime': '2026-12-11T12:00:00Z'},
                {'id': 'file-2', 'name': 'ember-backup-2026-12-10.json', 'size': '120', 'modifiedTime': '2026-12-10T12:00:00Z'},
                {'id': 'file-old', 'name': 'ember-backup-2026-12-09.json', 'size': '110', 'modifiedTime': '2026-12-09T12:00:00Z'},
              ],
            }),
            200,
          );
        }
        if (req.method == 'DELETE' && req.url.path.startsWith('/drive/v3/files/')) {
          deletedIds.add(req.url.pathSegments.last);
          return http.Response('', 204);
        }
        return http.Response('unexpected ${req.method} ${req.url}', 404);
      });

      final drive = DriveBackupService(store: store, client: client);
      final uploaded = await drive.uploadBackup('ember-backup-2026-12-11.json', '{"app":"Hub"}', keep: 2);
      expect(refreshed, isTrue);
      expect(uploaded.id, 'file-new');
      expect(deletedIds, ['file-old']);
      expect(store.value?.accessToken, 'fresh-tok');

      final content = await drive.downloadBackup('file-new');
      expect(content, '{"app":"Hub","encrypted":true}');
    });
  });
}
