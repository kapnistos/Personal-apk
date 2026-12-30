import 'dart:async';
import 'dart:convert';
import 'dart:io' show InternetAddress;

import 'package:enough_mail/enough_mail.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/db/database.dart';
import '../../core/plain_http.dart' show isPrivateAddress;
import 'mail_errors.dart';
import 'mail_folders.dart';
import 'mail_parts.dart';
import 'mail_text.dart';
import 'mail_threads.dart';
import 'microsoft_auth.dart';

export 'mail_errors.dart';
export 'mail_folders.dart';
export 'mail_providers.dart';
export 'mail_text.dart';

part 'mail_box.dart';

/// One message in the unified inbox.
class MailItem {
  MailItem(
    this.account,
    this.message, {
    this.path = 'INBOX',
    this.separator = '/',
    this.validity,
    this.folder = MailFolder.inbox,
  });
  final MailboxAccount account;
  final MimeMessage message;

  /// The folder it is in, as the server writes it, and which of the ones I know that is. Null for any other.
  final String path;
  final MailFolder? folder;

  /// What stands between the names in [path]. Empty where folders have no folders in them.
  final String separator;

  /// The number of an email means something only as long as this one of the folder stays the same.
  final int? validity;

  // Read once: sorting and every redraw of the list ask for these again.
  late final DateTime date = _date();

  /// When it was written, or when it arrived if that is missing or lies in the future.
  DateTime _date() {
    DateTime? written, arrived;
    try {
      written = message.decodeDate()?.toLocal();
    } catch (_) {}
    if (written != null && written.isBefore(DateTime.now().add(const Duration(days: 1)))) return written;
    try {
      arrived = DateCodec.decodeDate(message.internalDate?.trim().replaceAll('-', ' '))?.toLocal();
    } catch (_) {}
    return arrived ?? written ?? DateTime.fromMillisecondsSinceEpoch(0);
  }

  late final String subject = switch (message.decodeSubject()?.trim()) {
    null || '' => '(no subject)',
    final s => s,
  };

  /// Never empty: the round picture in the list shows its first letter.
  late final String sender = [
    message.from?.firstOrNull?.personalName?.trim() ?? '',
    message.from?.firstOrNull?.email.trim() ?? '',
    'Unknown',
  ].firstWhere((s) => s.isNotEmpty);

  /// The name of its folder, as a person knows it.
  late final String place = Mailbox(
    encodedName: separator.isEmpty ? path : path.split(separator).last,
    encodedPath: path,
    flags: [],
    pathSeparator: separator,
  ).name;

  bool get unread => !message.isSeen;
  bool get starred => message.isFlagged;

  /// Who it went to, for the folders with what I wrote.
  late final String receivers = [
    for (final a in [...?message.to, ...?message.cc])
      if (a.personalName?.trim() case final n? when n.isNotEmpty) n else a.email.trim(),
  ].where((s) => s.isNotEmpty).join(', ');
}

class MailError {
  const MailError(this.account, this.message, {this.passing = false, String? title}) : title = title ?? message;
  final MailboxAccount account;
  final String message;

  /// What happened in a few words, without what to do about it.
  final String title;

  /// The connection or the server, so trying again may help and changing the account will not.
  final bool passing;
}

/// The connection ended after the email was handed over and before the server said yes or no.
class MailMaybeSent implements Exception {
  const MailMaybeSent();
  @override
  String toString() =>
      'The connection dropped while sending, so Ember can\'t tell whether this email went out. '
      'Look in your Sent folder before you send it again.';
}

/// A keystore entry, read back: a password (with an optional login name) or a Microsoft sign-in.
class MailSecret {
  const MailSecret({this.password, this.username, this.clientId, this.token});

  factory MailSecret.parse(String s) {
    try {
      if (s.startsWith('oauth:')) {
        final j = jsonDecode(s.substring(6)) as Map<String, dynamic>;
        return MailSecret(
          clientId: j['clientId'] as String,
          token: OauthToken.fromJson((j['token'] as Map).cast<String, dynamic>()),
        );
      }
      if (s.startsWith('login:')) {
        final j = jsonDecode(s.substring(6)) as Map<String, dynamic>;
        return MailSecret(password: j['password'] as String, username: j['user'] as String?);
      }
    } catch (_) {
      // Not one of ours after all; it is a plain password that happens to start that way.
    }
    return MailSecret(password: s);
  }

  final String? password;

  /// The login name when it isn't the email address.
  final String? username;
  final String? clientId;
  final OauthToken? token;

  bool get isMicrosoft => token != null;
}

class MailService {
  MailService._();
  static final instance = MailService._();

  final _storage = const FlutterSecureStorage();
  final _clients = <int, MailClient>{};

  /// Connections being made, so two questions at once share one instead of leaving a second one open.
  final _connecting = <int, Future<MailClient>>{};

  /// How many things a connection is doing. One that is no longer wanted closes once this is back to nothing.
  final _busy = <MailClient, int>{};
  final _unwanted = <MailClient>{};

  /// The last email leaving for each account, so a second one waits for it.
  final _sending = <int, Future<void>>{};

  /// How many Mail pages are open. Without one, no connection stays open.
  int _pages = 0;

  /// The last piece of work on each connection. Opening a folder and reading from it are two steps, and another
  /// piece of work in between would make the second one read from the wrong folder.
  final _turn = <MailClient, Future<void>>{};

  /// When each connection last answered.
  final _answered = <MailClient, DateTime>{};

  /// How long a connection may have been quiet before it is asked whether it still works.
  @visibleForTesting
  Duration quiet = const Duration(seconds: 15);

  /// The inbox of each account as it was last seen, for the next visit and for when it can't be reached.
  final _seen = <int, List<MailItem>>{};
  final _seenAt = <int, DateTime>{};

  /// When the inbox that is remembered of [accountId] was loaded.
  DateTime? loadedAt(int accountId) => _seenAt[accountId];

  /// Goes up when a sign-in was saved, which the list of accounts doesn't show.
  final signIns = ValueNotifier(0);

  MailClient Function(MailboxAccount a)? _debugClient;

  /// Stands in for the mail servers in tests, so nothing is ever sent or read for real.
  @visibleForTesting
  set debugClient(MailClient Function(MailboxAccount a)? make) {
    _debugClient = make;
    for (final m in [_clients, _connecting, _busy, _sending, _seen, _seenAt, _more, _turn, _answered, _boxes]) {
      m.clear();
    }
    _unwanted.clear();
  }

  Future<void> savePassword(int accountId, String password) =>
      _storage.write(key: 'mail-pass-$accountId', value: password);

  Future<String?> _password(int accountId) => _storage.read(key: 'mail-pass-$accountId');

  /// The saved keystore entry of [accountId] as stored, or null.
  Future<String?> savedSecret(int accountId) async {
    try {
      return await _password(accountId);
    } catch (_) {
      return null;
    }
  }

  Future<void> forget(int accountId) async {
    _connecting.remove(accountId);
    _seen.remove(accountId);
    _seenAt.remove(accountId);
    _more.remove(accountId);
    _boxes.remove(accountId);
    final client = _clients[accountId];
    if (client != null) _drop(accountId, client);
    await _storage.delete(key: 'mail-pass-$accountId');
  }

  /// The Microsoft app registration's client ID, kept so a second Outlook account doesn't ask for it again.
  Future<String?> savedMicrosoftClientId() async {
    try {
      return await _storage.read(key: 'mail-ms-client-id');
    } catch (_) {
      return null;
    }
  }

  Future<void> saveMicrosoftClientId(String id) => _storage.write(key: 'mail-ms-client-id', value: id);

  static SocketType _socket(String s) => s == 'starttls' ? SocketType.starttls : SocketType.ssl;

  /// What is kept in the keystore: a password, or for Outlook the client id and token.
  static String oauthSecret(String clientId, OauthToken token) =>
      'oauth:${jsonEncode({'clientId': clientId, 'token': token.toJson()})}';

  /// A password, with the login name only when it isn't the email address.
  static String passwordSecret(String password, {String? username}) {
    final u = username?.trim() ?? '';
    return u.isEmpty && !password.startsWith('oauth:') && !password.startsWith('login:')
        ? password
        : 'login:${jsonEncode({'user': u.isEmpty ? null : u, 'password': password})}';
  }

  static (String, OauthToken)? _parseOauth(String secret) {
    final s = MailSecret.parse(secret);
    return s.token == null ? null : (s.clientId!, s.token!);
  }

  static MailAccount buildAccount(MailboxAccount a, String secret) {
    final s = MailSecret.parse(secret);
    return MailAccount.fromManualSettingsWithAuth(
      name: a.name,
      email: a.email,
      userName: a.name,
      auth: s.token != null
          ? OauthAuthentication(a.email, s.token!)
          : PlainAuthentication(s.username ?? a.email, s.password ?? ''),
      incomingHost: a.imapHost,
      incomingPort: a.imapPort,
      incomingSocketType: _socket(a.imapSecurity),
      outgoingHost: a.smtpHost,
      outgoingPort: a.smtpPort,
      outgoingSocketType: _socket(a.smtpSecurity),
      outgoingClientDomain: 'hub.local',
    );
  }

  MailClient _newClient(MailboxAccount a, String secret) {
    final oauth = _parseOauth(secret);
    return MailClient(
      buildAccount(a, secret),
      // The library gives a server 5 seconds to open a folder and 2 to take a line. A big mailbox on mobile data
      // needs more.
      defaultResponseTimeout: const Duration(seconds: 30),
      defaultWriteTimeout: const Duration(seconds: 15),
      // Only a server on this computer or the home network (Proton Bridge) may use its own certificate.
      onBadCertificate: (_) => a.allowSelfSigned && isPrivateHost(a.imapHost),
      refresh: oauth == null ? null : (client, expired) => renew(a.id, oauth.$1, expired),
    );
  }

  /// One renewal at a time for each account.
  final _renewing = <int, Future<OauthToken>>{};

  /// A new Microsoft key for [expired]. Account 0 is one that isn't saved yet.
  @visibleForTesting
  Future<OauthToken> renew(int accountId, String clientId, OauthToken expired) {
    if (accountId <= 0) return MicrosoftAuth.refresh(clientId, expired);
    return _renewing[accountId] ??= () async {
      try {
        // Another connection may have renewed it already.
        final saved = _parseOauth(await savedSecret(accountId) ?? '');
        if (saved != null && saved.$1 == clientId && !saved.$2.willExpireIn(const Duration(minutes: 15))) {
          return saved.$2;
        }
        final fresh = await MicrosoftAuth.refresh(clientId, expired);
        // Signed in again or removed in the meantime: what was saved then stays.
        final now = _parseOauth(await savedSecret(accountId) ?? '');
        if (now != null && now.$1 == clientId && now.$2.refreshToken == expired.refreshToken) {
          await savePassword(accountId, oauthSecret(clientId, fresh));
        }
        return fresh;
      } finally {
        unawaited(_renewing.remove(accountId));
      }
    }();
  }

  /// A real address, not a name that starts like one: "10.example.com" is anyone's.
  static bool isPrivateHost(String h) {
    final address = InternetAddress.tryParse(h);
    return h == 'localhost' || (address != null && isPrivateAddress(address));
  }

  /// Signs in to both servers with [secret] without saving anything: reading mail (IMAP) first, then
  /// sending (SMTP). [onStep] hears "incoming" and "outgoing" as each one starts. Throws a [MailProblem].
  /// Gives back what to save: [secret], with the new key when Microsoft handed one out on the way.
  Future<String> test(MailboxAccount a, String secret, {void Function(String step)? onStep}) async {
    final oauth = _parseOauth(secret) != null;
    onStep?.call('incoming');
    final client = _debugClient?.call(a) ?? _newClient(a, secret);
    // As in [_connect]: one try is one sign-in, also when the server hangs up after a wrong password.
    final coming = _withoutReturning(client, () => client.connect(timeout: const Duration(seconds: 15)));
    try {
      await coming.timeout(const Duration(seconds: 40));
    } catch (e) {
      unawaited(coming.then((_) => _close(client), onError: (_) => _close(client)));
      throw describeMailError(e, provider: a.provider, host: a.imapHost, port: a.imapPort, oauth: oauth);
    } finally {
      _close(client);
    }
    onStep?.call('outgoing');
    // Not from [secret]: its key may have run out, and reading mail just got a new one.
    final account = client.account;
    final smtp = SmtpClient('hub.local', onBadCertificate: (_) => a.allowSelfSigned && isPrivateHost(a.smtpHost));
    try {
      await () async {
        final config = account.outgoing.serverConfig;
        await smtp.connectToServer(
          config.hostname,
          config.port,
          isSecure: config.socketType == SocketType.ssl,
          timeout: const Duration(seconds: 15),
        );
        await smtp.ehlo();
        if (config.socketType == SocketType.starttls) {
          // Never send the password in clear text.
          if (!smtp.serverInfo.supportsStartTls) throw 'STARTTLS is not supported by ${config.hostname}';
          await smtp.startTls();
        }
        await account.outgoing.authentication.authenticate(config, smtp: smtp);
      }().timeout(const Duration(seconds: 40));
    } catch (e) {
      throw describeMailError(
        e,
        provider: a.provider,
        host: a.smtpHost,
        port: a.smtpPort,
        outgoing: true,
        oauth: oauth,
      );
    } finally {
      unawaited(smtp.disconnect().catchError((_) {}));
    }
    final auth = account.incoming.authentication;
    return auth is OauthAuthentication ? oauthSecret(_parseOauth(secret)!.$1, auth.token) : secret;
  }

  static String explain(String raw, MailboxAccount a) =>
      describeMailError(raw, provider: a.provider, host: a.imapHost, port: a.imapPort).text;

  MailProblem _problem(Object e, MailboxAccount a, {bool oauth = false, bool outgoing = false}) => describeMailError(
    e,
    provider: a.provider,
    host: outgoing ? a.smtpHost : a.imapHost,
    port: outgoing ? a.smtpPort : a.imapPort,
    oauth: oauth,
    outgoing: outgoing,
    saved: true,
  );

  static bool _alive(MailClient c) => c.isConnected && c.lowLevelIncomingMailClient.isConnected;

  Future<MailClient> _client(MailboxAccount a) {
    final have = _clients[a.id];
    if (have != null) {
      if (_alive(have)) return Future.value(have);
      _drop(a.id, have);
    }
    if (_connecting[a.id] case final coming?) return coming;
    late final Future<MailClient> mine;
    mine = _connect(a)
        .then((client) {
          if (!identical(_connecting[a.id], mine)) {
            _close(client);
            throw 'The account was changed. Try again.';
          }
          return _clients[a.id] = client;
        })
        .whenComplete(() {
          if (identical(_connecting[a.id], mine)) unawaited(_connecting.remove(a.id));
        });
    return _connecting[a.id] = mine;
  }

  Future<MailClient> _connect(MailboxAccount a) async {
    final password = _debugClient == null ? await _password(a.id) : '';
    if (password == null) throw 'Password missing. Open the account under Accounts and enter it again.';
    final client = _debugClient?.call(a) ?? _newClient(a, password);
    client.eventStream.listen((e) {
      if (e is! MailConnectionLostEvent && e is! MailConnectionReEstablishedEvent) return;
      _drop(a.id, client);
      // At once, also when an email is still on its way out over the other line.
      unawaited(_imap(client).disconnect().catchError((_) {}));
    });
    final coming = _withoutReturning(client, client.connect);
    try {
      await coming.timeout(const Duration(seconds: 40));
    } catch (e) {
      _close(client);
      // One that gets through after all is not wanted any more.
      unawaited(coming.then((_) => _close(client), onError: (_) => _close(client)));
      throw _problem(e, a, oauth: _parseOauth(password) != null);
    }
    return client;
  }

  /// Runs [connect] so that the library never signs in again by itself. It does that at once and then for as long as
  /// Ember runs, whenever a line ends that it does not expect to end. Closing it then is too late for the first time.
  /// So the end is expected before anything that is heard on the line, its end included, is handled. An expected end
  /// tells nobody, so whoever waits for an answer is told here. The next question makes a new connection.
  static Future<void> _withoutReturning(MailClient client, Future<void> Function() connect) {
    final imap = _imap(client);
    var up = false, ended = false;
    R heard<R>(R Function() handle) {
      up = up || imap.isConnected;
      imap.isSocketClosingExpected = true;
      final R result;
      try {
        result = handle();
      } finally {
        up = up || imap.isConnected;
        if (up && !ended && !imap.isConnected) {
          ended = true;
          unawaited(imap.disconnect().catchError((_) {}));
        }
      }
      return result;
    }

    return runZoned(
      connect,
      zoneSpecification: ZoneSpecification(
        run: <R>(_, parent, zone, f) => heard(() => parent.run(zone, f)),
        runUnary: <R, T>(_, parent, zone, f, x) => heard(() => parent.runUnary(zone, f, x)),
        runBinary: <R, T, S>(_, parent, zone, f, x, y) => heard(() => parent.runBinary(zone, f, x, y)),
      ),
    );
  }

  void _drop(int accountId, MailClient client) {
    if (identical(_clients[accountId], client)) {
      _clients.remove(accountId);
      // A folder made or renamed since then shows up with the next connection.
      _boxes.remove(accountId);
    }
    _answered.remove(client);
    _busy.containsKey(client) ? _unwanted.add(client) : _close(client);
  }

  /// Ends a connection. A server that stopped answering holds up the polite way, so the lines under it are cut too.
  static void _close(MailClient client) {
    unawaited(client.disconnect().catchError((_) {}));
    unawaited(client.lowLevelIncomingMailClient.disconnect().catchError((_) {}));
    unawaited(client.lowLevelOutgoingMailClient.disconnect().catchError((_) {}));
  }

  Future<T> _using<T>(MailClient client, Future<T> Function() work) async {
    _busy.update(client, (n) => n + 1, ifAbsent: () => 1);
    try {
      return await work();
    } finally {
      final left = _busy[client]! - 1;
      if (left > 0) {
        _busy[client] = left;
      } else {
        _busy.remove(client);
        if (_unwanted.remove(client)) _close(client);
        if (_pages == 0) _rest();
      }
    }
  }

  static ImapClient _imap(MailClient c) => c.lowLevelIncomingMailClient as ImapClient;

  /// Does [work] on the connection of [a], one piece at a time. A connection that was quiet for a while is asked first
  /// whether it still works: after sleep, or going from Wi-Fi to mobile data, it can be dead without anyone saying so.
  /// Reading gets a second chance on a new connection. With [again] off nothing is done twice, for what must not be.
  Future<T> _with<T>(
    MailboxAccount a,
    Duration limit,
    Future<T> Function(MailClient client) work, {
    bool again = true,
  }) async {
    var failed = false;
    for (var tries = 1; ; tries++) {
      final had = _clients[a.id];
      final client = await _client(a);
      final before = _turn[client];
      final mine = Completer<void>();
      _turn[client] = mine.future;
      try {
        return await _using(client, () async {
          await before;
          await _check(client);
          final T done = await work(client).timeout(limit);
          _answered[client] = DateTime.now();
          return done;
        });
      } on _Dead {
        // Nothing was asked yet, so a new connection may try. Only one: a server that keeps hanging up may lock out who
        // keeps signing in.
        _drop(a.id, client);
        if (tries >= 2) throw TimeoutException('The connection keeps dropping');
      } on MailProblem {
        // The server answered; there is nothing wrong with the connection.
        rethrow;
      } catch (_) {
        _drop(a.id, client);
        if (!again || failed || !identical(client, had)) rethrow;
        failed = true;
      } finally {
        mine.complete();
        if (identical(_turn[client], mine.future)) unawaited(_turn.remove(client));
      }
    }
  }

  Future<void> _check(MailClient client) async {
    if (!_alive(client)) throw const _Dead();
    final last = _answered[client];
    if (last == null || DateTime.now().difference(last) < quiet) return;
    try {
      await _imap(client).noop().timeout(const Duration(seconds: 6));
    } catch (_) {
      throw const _Dead();
    }
  }

  /// Opens a folder. Not with the library's own way: that closes the one before, and on some servers closing a folder
  /// removes for good what another mail app had only marked as deleted.
  static Future<Mailbox> _open(MailClient client, String path) => _imap(client).selectMailbox(
    Mailbox(
      encodedName: path,
      encodedPath: path,
      flags: [],
      pathSeparator: _imap(client).serverInfo.pathSeparator ?? '/',
    ),
  );

  static bool _isGmail(MailClient client) => _imap(client).serverInfo.supports('X-GM-EXT-1');

  /// What a list needs to know of each email, asked by name: the server's own summary leaves out References, and some
  /// servers get names in it wrong.
  static String _summary(MailClient client) =>
      '(UID FLAGS RFC822.SIZE INTERNALDATE ${_isGmail(client) ? 'X-GM-MSGID X-GM-THRID ' : ''}'
      'BODY.PEEK[HEADER.FIELDS (DATE FROM TO CC REPLY-TO SUBJECT MESSAGE-ID IN-REPLY-TO REFERENCES)])';

  /// The emails in an answer. A server may slip in a line about another email that only says it was read somewhere
  /// else, and one marked as deleted is gone for the person who deleted it.
  static List<MailItem> _itemsOf(FetchImapResult r, MailboxAccount a, Mailbox box, MailFolder? folder) => [
    for (final m in r.messages)
      if (m.uid != null && (m.headers?.isNotEmpty ?? false) && !m.isDeleted)
        MailItem(a, m, path: box.encodedPath, separator: box.pathSeparator, validity: box.uidValidity, folder: folder),
  ];

  /// The newest [count] emails of the folder [path], and whether there are more.
  Future<(List<MailItem>, bool)> _newest(
    MailClient client,
    MailboxAccount a,
    String path,
    MailFolder? folder,
    int count,
  ) async {
    final box = await _open(client, path);
    final total = box.messagesExists;
    if (total <= 0) return (const <MailItem>[], false);
    final r = await _imap(client).fetchMessages(
      MessageSequence.fromRange(total > count ? total - count + 1 : 1, total),
      _summary(client),
      responseTimeout: const Duration(seconds: 60),
    );
    return (_itemsOf(r, a, box, folder), total > count);
  }

  /// What went wrong with [a], for the line above the list.
  MailError _error(Object e, MailboxAccount a) {
    if (e is TimeoutException) {
      return MailError(
        a,
        'The server took too long to answer. Try again.',
        passing: true,
        title: 'The server took too long to answer',
      );
    }
    final p = e is String ? null : _problem(e, a);
    return MailError(a, p?.text ?? '$e', passing: p?.passing ?? false, title: p?.title);
  }

  /// A Mail page opened, or closed. Connections last as long as one is open.
  void pageOpened() => _pages++;
  void pageClosed() {
    _pages--;
    if (_pages == 0) _rest();
  }

  void _rest() {
    for (final e in _clients.entries.toList()) {
      if (!_busy.containsKey(e.value)) _drop(e.key, e.value);
    }
  }

  /// What the inboxes of [accounts] held when they were last loaded, newest first. Null before the first time.
  List<MailItem>? remembered(List<MailboxAccount> accounts) {
    if (!accounts.any((a) => _seen.containsKey(a.id))) return null;
    return [for (final a in accounts) ...?_seen[a.id]]..sort((x, y) => y.date.compareTo(x.date));
  }

  /// Latest inbox messages of every account, newest first. An account that can't be reached keeps the ones it had.
  Future<(List<MailItem>, List<MailError>)> inbox(List<MailboxAccount> accounts, {int perAccount = 30}) async {
    final errors = <MailError>[];
    await Future.wait(
      accounts.map((a) async {
        try {
          // A server that stops answering shouldn't keep the inbox spinning forever.
          final (items, more) = await _with(
            a,
            const Duration(seconds: 70),
            (client) => _newest(client, a, 'INBOX', MailFolder.inbox, perAccount),
          ).timeout(const Duration(seconds: 120));
          _seen[a.id] = items;
          _seenAt[a.id] = DateTime.now();
          _more[a.id] = more;
        } catch (e) {
          errors.add(_error(e, a));
        }
      }),
    );
    return (remembered(accounts) ?? <MailItem>[], errors);
  }

  /// Whether an inbox holds more than was last loaded of it.
  final _more = <int, bool>{};

  /// The folders of each account, as its server listed them.
  final _boxes = <int, List<Mailbox>>{};

  /// Emails in the inbox of [accounts] whose sender or subject holds [query], newest first. Changes nothing there.
  Future<(List<MailItem>, List<MailError>)> search(
    List<MailboxAccount> accounts,
    String query, {
    DateTime? since,
    int perAccount = 20,
  }) async {
    final found = <MailItem>[], errors = <MailError>[];
    await Future.wait(
      accounts.map((a) async {
        try {
          final msgs = await _with(a, const Duration(seconds: 70), (client) async {
            final box = await _open(client, 'INBOX');
            final r = await client.searchMessages(
              MailSearch(query, SearchQueryType.fromOrSubject, since: since, pageSize: perAccount),
            );
            return [for (final m in r.messages) MailItem(a, m, validity: box.uidValidity)];
          }).timeout(const Duration(seconds: 120));
          found.addAll(msgs);
        } catch (e) {
          errors.add(_error(e, a));
        }
      }),
    );
    return (found..sort((x, y) => y.date.compareTo(x.date)), errors);
  }

  /// The whole message. Throws a [MailProblem], or a plain sentence. Without [markSeen] it stays as unread as it was.
  Future<MimeMessage> open(MailItem item, {bool markSeen = true}) async {
    final MimeMessage full;
    try {
      full = await _with(item.account, const Duration(minutes: 3), (client) async {
        await _openFor(client, item);
        final whole = await _download(client, item.message);
        if (markSeen && item.unread) {
          try {
            await _imap(client).uidStore(_uids([item]), [MessageFlags.seen], action: StoreAction.add, silent: true);
          } catch (e) {
            // A folder that can only be read. The email itself is here, so that is no reason to show an error.
            debugPrint('Mark as read: $e');
          }
        }
        return whole;
      });
    } catch (e) {
      if (e is String) rethrow;
      throw _problem(e, item.account);
    }
    // The server marks it read; the row in the list holds its own copy of the message.
    if (markSeen) {
      item.message.isSeen = true;
      // Found by searching, the same email can be in the remembered inbox under another number.
      final id = messageIdOf(item);
      for (final i in _seen[item.account.id] ?? const <MailItem>[]) {
        if (id != null && messageIdOf(i) == id) i.message.isSeen = true;
      }
    }
    return full;
  }

  static MessageSequence _uids(Iterable<MailItem> items) =>
      MessageSequence.fromIds([for (final i in items) i.message.uid!], isUid: true);

  /// Opens the folder [item] is in, and makes sure its number still means the same email there.
  static Future<Mailbox> _openFor(MailClient client, MailItem item) async {
    final box = await _open(client, item.path);
    if (item.message.uid == null || (item.validity != null && box.uidValidity != item.validity)) {
      throw const MailProblem(
        MailProblemKind.unknown,
        'The mailbox was renewed on the server',
        'Pull down in Mail to load the list again.',
      );
    }
    return box;
  }

  /// Up to this size an email comes whole. Of a larger one only the words are fetched, and each file when it is asked for.
  static const _whole = 1 << 20;

  static Future<MimeMessage> _download(MailClient client, MimeMessage m) async {
    final imap = _imap(client);
    final one = MessageSequence.fromId(m.uid!, isUid: true);
    Future<MimeMessage?> get(String what, Duration limit) async {
      final r = await imap.uidFetchMessages(one, what, responseTimeout: limit);
      // By number: the server may tell about another email in the same breath.
      return r.messages
          .where(
            (x) => (x.uid == null || x.uid == m.uid) && (x.mimeData != null || x.body != null || x.headers != null),
          )
          .firstOrNull;
    }

    if ((m.size ?? 0) > _whole) {
      final shape = (await get('(UID BODYSTRUCTURE)', const Duration(seconds: 60)))?.body;
      final words = shape == null ? const <BodyPart>[] : wordsOf(shape);
      if (shape != null && (shape.parts?.isNotEmpty ?? false) && words.every((w) => (w.size ?? 0) <= _whole)) {
        final got = await get(
          '(UID FLAGS BODY.PEEK[HEADER]${words.map((w) => ' BODY.PEEK[${w.fetchId}]').join()})',
          const Duration(seconds: 90),
        );
        try {
          if (got != null && got.headers != null) return assemble(got, shape);
        } catch (e) {
          // A shape nobody expects: then the whole of it after all.
          debugPrint('Parts: $e');
        }
      }
    }
    final whole = await get('(UID FLAGS RFC822.SIZE BODY.PEEK[])', const Duration(seconds: 170));
    if (whole != null) return sound(whole);
    throw const MailProblem(
      MailProblemKind.unknown,
      'This email isn\'t there any more',
      'It was moved or deleted somewhere else. Pull down in Mail to load the list again.',
    );
  }

  /// Sends [message] once, and never tries again by itself. Throws [MailMaybeSent] when nobody can tell whether it
  /// went out; anything else that is thrown means it did not.
  Future<void> send(MailboxAccount a, MimeMessage message) async {
    final before = _sending[a.id];
    final done = Completer<void>();
    _sending[a.id] = done.future;
    try {
      await before;
      final client = await _client(a);
      try {
        await _using(client, () => _send(client, a, message));
      } on MailMaybeSent {
        // Where the server files what it sends, it can simply be asked.
        if (!_filesSent(a) || !await _wentOut(a, message)) rethrow;
      }
    } finally {
      done.complete();
      if (identical(_sending[a.id], done.future)) unawaited(_sending.remove(a.id));
    }
    if (!_filesSent(a)) unawaited(_copyToSent(a, message));
  }

  /// Whether [message] is in the Sent folder.
  Future<bool> _wentOut(MailboxAccount a, MimeMessage message) async {
    final id = idsIn(message.getHeaderValue('message-id')).firstOrNull;
    if (id == null) return false;
    try {
      return await _with(a, const Duration(seconds: 20), (client) async {
        final sent = findFolder(await _foldersOf(client, a), MailFolder.sent, gmail: _isGmail(client));
        if (sent == null) return false;
        await _open(client, sent.encodedPath);
        return (await _byId(client, id)).isNotEmpty;
      }).timeout(const Duration(seconds: 40));
    } catch (e) {
      debugPrint('Look in Sent: $e');
      return false;
    }
  }

  /// The numbers of the emails called [id] in the open folder, the newest last.
  static Future<List<int>> _byId(MailClient client, String id) async {
    if (!RegExp(r'^<[\x21\x23-\x5b\x5d-\x7e]+>$').hasMatch(id)) return const [];
    final r = await _imap(client).uidSearchMessages(
      searchCriteria: 'UNDELETED HEADER Message-ID "$id"',
      responseTimeout: const Duration(seconds: 30),
    );
    return [...?r.matchingSequence?.toList()]..sort();
  }

  Future<List<Mailbox>> _foldersOf(MailClient client, MailboxAccount a) async =>
      _boxes[a.id] ??= await _imap(client).listMailboxes(recursive: true);

  Future<void> _send(MailClient client, MailboxAccount a, MimeMessage message) async {
    // A new line for each email. One left over from the last may be dead without knowing it, and then nobody can tell
    // whether this email went out.
    if (client.lowLevelOutgoingMailClient.isConnected) await client.lowLevelOutgoingMailClient.disconnect();
    try {
      // This signs in and hands nothing over yet, so whatever goes wrong here, the email is still on this device.
      await client.supports8BitEncoding().timeout(const Duration(seconds: 60));
    } catch (e) {
      _drop(a.id, client);
      throw _problem(e, a, outgoing: true);
    }
    try {
      // Never with the library's own copy to Sent: it runs beside the sending, so a full or missing Sent folder
      // says "not sent" about an email that went out, and an email that failed can still land in Sent.
      await client.sendMessage(message, appendToSent: false).timeout(const Duration(minutes: 2));
    } on TimeoutException {
      _drop(a.id, client);
      throw const MailMaybeSent();
    } on MailException catch (e) {
      _drop(a.id, client);
      final said = e.message ?? '';
      if (['connection lost', 'client disconnected', 'unable to send command'].any(said.contains)) {
        throw const MailMaybeSent();
      }
      throw _problem(e, a, outgoing: true);
    } catch (_) {
      _drop(a.id, client);
      rethrow;
    }
  }

  /// The email is out by now, so a copy that fails is no reason to say otherwise.
  Future<void> _copyToSent(MailboxAccount a, MimeMessage message) async {
    try {
      await _with(a, const Duration(seconds: 90), (client) async {
        // Not every server says which folder is Sent.
        final sent = findFolder(await _foldersOf(client, a), MailFolder.sent);
        try {
          await (sent == null
              ? client.appendMessageToFlag(message, MailboxFlag.sent, flags: [MessageFlags.seen])
              : client.appendMessage(message, sent, flags: [MessageFlags.seen]));
        } catch (e) {
          // Not again on a new connection: the server may have kept the first copy.
          debugPrint('Copy to Sent: $e');
        }
      });
    } catch (e) {
      debugPrint('Copy to Sent: $e');
    }
  }

  /// Proton Bridge does it too, and that is always on this computer or the home network, whatever its address.
  static bool _filesSent(MailboxAccount a) => a.provider == 'proton' || filesSentItself(a.smtpHost);

  /// Gmail and Outlook put every email sent through them in Sent, so a second copy would show twice.
  static bool filesSentItself(String smtpHost) => const [
    'gmail.com',
    'googlemail.com',
    'outlook.com',
    'office365.com',
  ].any((d) => smtpHost.toLowerCase() == d || smtpHost.toLowerCase().endsWith('.$d'));

  static MailAddress addressOf(MailboxAccount a) => MailAddress(a.name, a.email);
}

/// The connection stopped working before anything was asked of it.
class _Dead implements Exception {
  const _Dead();
}
