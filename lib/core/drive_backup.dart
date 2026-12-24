import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'backup.dart';
import 'backup_crypto.dart';
import 'backup_health.dart';
import 'db/database.dart';
import 'settings.dart';

/// Settings keys for Google Drive backup preferences.
const autoDriveBackupKey = 'auto.driveBackup';
const lastDriveBackupKey = 'backup.lastDrive';

/// Stored Google Drive OAuth2 credentials. Kept only in device secure storage, never in SQLite or backups.
class DriveCredentials {
  const DriveCredentials({
    required this.clientId,
    this.clientSecret = '',
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    this.email = '',
  });

  final String clientId;
  final String clientSecret;
  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final String email;

  bool get isExpired => DateTime.now().isAfter(expiresAt.subtract(const Duration(minutes: 2)));

  DriveCredentials copyWith({String? accessToken, String? refreshToken, DateTime? expiresAt, String? email}) =>
      DriveCredentials(
        clientId: clientId,
        clientSecret: clientSecret,
        accessToken: accessToken ?? this.accessToken,
        refreshToken: refreshToken ?? this.refreshToken,
        expiresAt: expiresAt ?? this.expiresAt,
        email: email ?? this.email,
      );

  String toJson() => jsonEncode({
    'clientId': clientId,
    'clientSecret': clientSecret,
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt.millisecondsSinceEpoch,
    'email': email,
  });

  static DriveCredentials? fromJson(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw) as Map;
      final clientId = '${j['clientId'] ?? ''}';
      final accessToken = '${j['accessToken'] ?? ''}';
      final refreshToken = '${j['refreshToken'] ?? ''}';
      if (clientId.isEmpty || accessToken.isEmpty) return null;
      return DriveCredentials(
        clientId: clientId,
        clientSecret: '${j['clientSecret'] ?? ''}',
        accessToken: accessToken,
        refreshToken: refreshToken,
        expiresAt: DateTime.fromMillisecondsSinceEpoch((j['expiresAt'] as num?)?.toInt() ?? 0),
        email: '${j['email'] ?? ''}',
      );
    } catch (_) {
      return null;
    }
  }
}

/// Metadata for one backup stored in Google Drive's private `appDataFolder`.
class DriveBackupFile {
  const DriveBackupFile({required this.id, required this.name, required this.size, required this.modifiedTime});

  final String id;
  final String name;
  final int size;
  final DateTime modifiedTime;
}

abstract class DriveCredentialStore {
  Future<DriveCredentials?> read();
  Future<void> write(DriveCredentials? creds);
}

class _SecureDriveCredentialStore implements DriveCredentialStore {
  static const _key = 'ember.drive.auth';
  final _storage = const FlutterSecureStorage();

  @override
  Future<DriveCredentials?> read() async {
    try {
      return DriveCredentials.fromJson(await _storage.read(key: _key));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(DriveCredentials? creds) async {
    if (creds == null) {
      await _storage.delete(key: _key);
    } else {
      await _storage.write(key: _key, value: creds.toJson());
    }
  }
}

/// Direct Google Drive backup & restore using Google OAuth2 PKCE loopback flow and the
/// private `appDataFolder` space (so backups never clutter My Drive and only Ember can access them).
class DriveBackupService {
  DriveBackupService({DriveCredentialStore? store, http.Client? client})
    : _store = store ?? _SecureDriveCredentialStore(),
      _http = client ?? http.Client();

  static final DriveBackupService instance = DriveBackupService();

  final DriveCredentialStore _store;
  final http.Client _http;
  HttpServer? _server;

  /// A connection that stops answering must not leave the page waiting for good. A backup itself may take longer.
  static const _patience = Duration(seconds: 30);
  static const _transfer = Duration(minutes: 5);

  static const _scope = 'https://www.googleapis.com/auth/drive.appdata https://www.googleapis.com/auth/userinfo.email';
  static const _authEndpoint = 'https://accounts.google.com/o/oauth2/v2/auth';
  static const _tokenEndpoint = 'https://oauth2.googleapis.com/token';
  static const _driveFilesEndpoint = 'https://www.googleapis.com/drive/v3/files';
  static const _driveUploadEndpoint = 'https://www.googleapis.com/upload/drive/v3/files';

  Future<DriveCredentials?> credentials() => _store.read();

  Future<void> signOut() async {
    await _store.write(null);
  }

  void cancelSignIn() {
    unawaited(_server?.close(force: true));
    _server = null;
  }

  static String _url64(List<int> bytes) => base64UrlEncode(bytes).replaceAll('=', '');

  static String _randomToken(int bytes) {
    final r = Random.secure();
    return _url64(List<int>.generate(bytes, (_) => r.nextInt(256)));
  }

  /// Signs into Google Drive using OAuth2 PKCE on a local loopback callback (`http://127.0.0.1:<port>/callback`).
  Future<DriveCredentials> signIn({
    required String clientId,
    String clientSecret = '',
    required Future<bool> Function(Uri url) openBrowser,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final trimmedId = clientId.trim();
    if (trimmedId.isEmpty) {
      throw const FormatException('Enter your Google OAuth Client ID first.');
    }
    final verifier = _randomToken(48);
    final challenge = _url64(sha256.convert(utf8.encode(verifier)).bytes);
    final state = _randomToken(24);

    final server = _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirectUri = 'http://127.0.0.1:${server.port}/callback';
    try {
      final authUri = Uri.parse(_authEndpoint).replace(
        queryParameters: {
          'client_id': trimmedId,
          'redirect_uri': redirectUri,
          'response_type': 'code',
          'scope': _scope,
          'code_challenge': challenge,
          'code_challenge_method': 'S256',
          'state': state,
          'access_type': 'offline',
          'prompt': 'consent',
        },
      );
      final opened = await openBrowser(authUri);
      if (!opened) throw StateError('Could not open browser for Google sign-in');

      final codeCompleter = Completer<String>();
      server.listen((req) async {
        try {
          if (req.uri.path != '/callback') {
            req.response
              ..statusCode = HttpStatus.notFound
              ..close();
            return;
          }
          final params = req.uri.queryParameters;
          final error = params['error'];
          final returnedState = params['state'];
          final code = params['code'];
          if (error != null) {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.html
              ..write('<html><body><h3>Sign-in cancelled ($error). You can close this tab.</h3></body></html>');
            await req.response.close();
            if (!codeCompleter.isCompleted) codeCompleter.completeError(StateError('Google sign-in denied: $error'));
            return;
          }
          if (returnedState != state || code == null || code.isEmpty) {
            req.response
              ..statusCode = HttpStatus.badRequest
              ..write('Invalid sign-in response');
            await req.response.close();
            if (!codeCompleter.isCompleted) codeCompleter.completeError(StateError('Invalid OAuth callback state'));
            return;
          }
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..write(
              '<html><body style="font-family:sans-serif;padding:24px;">'
              '<h2>Connected to Ember</h2><p>Google Drive backup is ready. You can close this tab and return to Ember.</p>'
              '</body></html>',
            );
          await req.response.close();
          if (!codeCompleter.isCompleted) codeCompleter.complete(code);
        } catch (e) {
          if (!codeCompleter.isCompleted) codeCompleter.completeError(e);
        }
      });

      final code = await codeCompleter.future.timeout(
        timeout,
        onTimeout: () => throw TimeoutException('Google sign-in timed out'),
      );

      final body = <String, String>{
        'client_id': trimmedId,
        'code': code,
        'code_verifier': verifier,
        'grant_type': 'authorization_code',
        'redirect_uri': redirectUri,
        if (clientSecret.trim().isNotEmpty) 'client_secret': clientSecret.trim(),
      };
      final tokenRes = await _http.post(Uri.parse(_tokenEndpoint), body: body).timeout(_patience);
      if (tokenRes.statusCode != 200) {
        throw StateError('Google token exchange failed (${tokenRes.statusCode}): ${tokenRes.body}');
      }
      final tokenJson = jsonDecode(tokenRes.body) as Map<String, dynamic>;
      final accessToken = tokenJson['access_token'] as String? ?? '';
      final refreshToken = tokenJson['refresh_token'] as String? ?? '';
      final expiresIn = (tokenJson['expires_in'] as num?)?.toInt() ?? 3600;
      if (accessToken.isEmpty) throw StateError('No access token returned by Google');

      var email = '';
      try {
        final infoRes = await _http
            .get(
              Uri.parse('https://www.googleapis.com/oauth2/v2/userinfo'),
              headers: {'Authorization': 'Bearer $accessToken'},
            )
            .timeout(_patience);
        if (infoRes.statusCode == 200) {
          email = '${(jsonDecode(infoRes.body) as Map)['email'] ?? ''}';
        }
      } catch (_) {}

      final creds = DriveCredentials(
        clientId: trimmedId,
        clientSecret: clientSecret.trim(),
        accessToken: accessToken,
        refreshToken: refreshToken,
        expiresAt: DateTime.now().add(Duration(seconds: expiresIn)),
        email: email,
      );
      await _store.write(creds);
      return creds;
    } finally {
      await server.close(force: true);
      if (_server == server) _server = null;
    }
  }

  /// Returns a valid access token, refreshing it automatically when expired.
  Future<String> _validAccessToken() async {
    final creds = await _store.read();
    if (creds == null) throw StateError('Google Drive is not connected');
    if (!creds.isExpired) return creds.accessToken;
    if (creds.refreshToken.isEmpty) {
      throw StateError('Google Drive session expired. Please reconnect Google Drive.');
    }
    final res = await _http
        .post(
          Uri.parse(_tokenEndpoint),
          body: {
            'client_id': creds.clientId,
            'refresh_token': creds.refreshToken,
            'grant_type': 'refresh_token',
            if (creds.clientSecret.isNotEmpty) 'client_secret': creds.clientSecret,
          },
        )
        .timeout(_patience);
    if (res.statusCode != 200) {
      throw StateError('Could not refresh Google Drive token (${res.statusCode})');
    }
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    final newAccess = j['access_token'] as String? ?? '';
    final expiresIn = (j['expires_in'] as num?)?.toInt() ?? 3600;
    if (newAccess.isEmpty) throw StateError('Google did not return a refreshed access token');
    final updated = creds.copyWith(
      accessToken: newAccess,
      refreshToken: (j['refresh_token'] as String?) ?? creds.refreshToken,
      expiresAt: DateTime.now().add(Duration(seconds: expiresIn)),
    );
    await _store.write(updated);
    return newAccess;
  }

  /// Lists backup files in Google Drive's private `appDataFolder`, newest first.
  Future<List<DriveBackupFile>> listBackups() async {
    final token = await _validAccessToken();
    final uri = Uri.parse(_driveFilesEndpoint).replace(
      queryParameters: {
        'spaces': 'appDataFolder',
        'fields': 'files(id,name,size,modifiedTime)',
        'orderBy': 'modifiedTime desc',
        'pageSize': '50',
      },
    );
    final res = await _http.get(uri, headers: {'Authorization': 'Bearer $token'}).timeout(_patience);
    if (res.statusCode != 200) {
      throw StateError('Failed to list Google Drive backups (${res.statusCode})');
    }
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final files = (body['files'] as List?) ?? const [];
    return [
      for (final raw in files)
        if (raw is Map)
          DriveBackupFile(
            id: '${raw['id'] ?? ''}',
            name: '${raw['name'] ?? ''}',
            size: int.tryParse('${raw['size'] ?? 0}') ?? 0,
            modifiedTime: DateTime.tryParse('${raw['modifiedTime'] ?? ''}') ?? DateTime.fromMillisecondsSinceEpoch(0),
          ),
    ];
  }

  /// Uploads [content] as [fileName] into Google Drive `appDataFolder` and prunes old copies beyond [keep].
  Future<DriveBackupFile> uploadBackup(String fileName, String content, {int keep = 14}) async {
    final token = await _validAccessToken();
    final boundary = 'ember_${_randomToken(12)}';
    final meta = jsonEncode({
      'name': fileName,
      'parents': ['appDataFolder'],
      'mimeType': 'application/json',
    });
    final payload =
        '--$boundary\r\n'
        'Content-Type: application/json; charset=UTF-8\r\n\r\n'
        '$meta\r\n'
        '--$boundary\r\n'
        'Content-Type: application/json; charset=UTF-8\r\n\r\n'
        '$content\r\n'
        '--$boundary--';

    final uri = Uri.parse('$_driveUploadEndpoint?uploadType=multipart&fields=id,name,size,modifiedTime');
    final res = await _http
        .post(
          uri,
          headers: {'Authorization': 'Bearer $token', 'Content-Type': 'multipart/related; boundary=$boundary'},
          body: utf8.encode(payload),
        )
        .timeout(_transfer);
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw StateError('Google Drive upload failed (${res.statusCode}): ${res.body}');
    }
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    final uploaded = DriveBackupFile(
      id: '${j['id'] ?? ''}',
      name: '${j['name'] ?? fileName}',
      size: int.tryParse('${j['size'] ?? content.length}') ?? content.length,
      modifiedTime: DateTime.tryParse('${j['modifiedTime'] ?? ''}') ?? DateTime.now(),
    );

    if (keep > 0) {
      try {
        final existing = await listBackups();
        for (final old in existing.skip(keep)) {
          await deleteBackup(old.id);
        }
      } catch (_) {}
    }
    return uploaded;
  }

  /// Downloads the raw content (plain or encrypted JSON) of a Google Drive backup file.
  Future<String> downloadBackup(String fileId) async {
    final token = await _validAccessToken();
    final uri = Uri.parse('$_driveFilesEndpoint/$fileId?alt=media');
    final res = await _http.get(uri, headers: {'Authorization': 'Bearer $token'}).timeout(_transfer);
    if (res.statusCode != 200) {
      throw StateError('Google Drive download failed (${res.statusCode})');
    }
    return utf8.decode(res.bodyBytes);
  }

  /// Deletes a backup file from Google Drive `appDataFolder`.
  Future<void> deleteBackup(String fileId) async {
    final token = await _validAccessToken();
    await _http
        .delete(Uri.parse('$_driveFilesEndpoint/$fileId'), headers: {'Authorization': 'Bearer $token'})
        .timeout(_patience);
  }

  /// Uploads today's backup to Google Drive if connected and not yet uploaded today.
  Future<DriveBackupFile?> syncDailyIfNeeded(AppDatabase db, AppSettings settings, {bool force = false}) async {
    final creds = await credentials();
    if (creds == null) return null;
    if (!force && settings.raw(autoDriveBackupKey) == 'off') return null;
    final today = AppDatabase.dayKey(DateTime.now());
    if (!force && settings.raw(lastDriveBackupKey)?.startsWith(today) == true) return null;

    final password = await BackupPasswordStore.instance.read();
    final content = await backupJson(db, password: password, useStoredPassword: password == null);
    final verification = await verifyBackup(content, password: password);
    if (!verification.ok) {
      throw StateError('Backup verification failed before Drive upload: ${verification.error}');
    }
    final uploaded = await uploadBackup('ember-backup-$today.json', content);
    await settings.setRaw(lastDriveBackupKey, '${DateTime.now().toIso8601String()}|${uploaded.size}', quiet: true);
    await markBackedUp(settings, 'drive');
    return uploaded;
  }
}
