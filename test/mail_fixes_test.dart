// Sending, reading and drafts in Mail, against a stand-in for the mail server. Nothing here ever leaves the test.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:enough_mail/enough_mail.dart';
// Only to make a stand-in; the library doesn't show it.
// ignore: implementation_imports
import 'package:enough_mail/src/private/util/client_base.dart' show ConnectionInfo;
// Comes with flutter_test.
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/mail/mail_attachments.dart';
import 'package:hub/apps/mail/mail_page.dart';
import 'package:hub/apps/mail/mail_service.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/drafts.dart';
import 'package:hub/core/kept_files.dart';
import 'package:hub/core/settings.dart';

import 'flows_test.dart' as flows;

const account = MailboxAccount(
  id: 1,
  provider: 'imap',
  name: 'Alex',
  email: 'alex@example.org',
  imapHost: 'imap.example.org',
  imapPort: 993,
  imapSecurity: 'ssl',
  smtpHost: 'smtp.example.org',
  smtpPort: 465,
  smtpSecurity: 'ssl',
  color: 0xFF336699,
  allowSelfSigned: false,
);

/// The line under a [FakeClient].
class FakeLine extends Fake implements SmtpClient {
  FakeLine(this.up);
  final bool Function() up;
  @override
  bool get isConnected => up();
  @override
  Future<void> disconnect() async {}
}

/// The reading side of a [FakeClient].
class FakeImap extends Fake implements ImapClient {
  FakeImap(this.of);
  final FakeClient of;
  @override
  late final serverInfo = ImapServerInfo(const ConnectionInfo('imap.example.org', 993, isSecure: true));
  @override
  bool isSocketClosingExpected = false;
  @override
  bool get isConnected => of.up;
  @override
  Future<void> disconnect() async {}
  @override
  Future<Mailbox?> noop() async => null;

  @override
  Future<List<Mailbox>> listMailboxes({
    String path = '""',
    bool recursive = false,
    List<String>? mailboxPatterns,
    List<String>? selectionOptions,
    List<ReturnOption>? returnOptions,
  }) async => of.folders;

  @override
  Future<Mailbox> selectMailbox(Mailbox box, {bool enableCondStore = false, QResyncParameters? qresync}) async =>
      box..messagesExists = of.many ?? 1;

  @override
  Future<FetchImapResult> fetchMessages(
    MessageSequence sequence,
    String? fetchContentDefinition, {
    int? changedSinceModSequence,
    Duration? responseTimeout,
  }) async {
    final got = await of.fetchMessages(count: sequence.length);
    for (final (i, m) in got.indexed) {
      m.uid ??= i + 1;
    }
    return FetchImapResult(got, null);
  }

  @override
  Future<FetchImapResult> uidFetchMessages(
    MessageSequence sequence,
    String? fetchContentDefinition, {
    int? changedSinceModSequence,
    Duration? responseTimeout,
  }) async => FetchImapResult([await of.fetchMessageContents(MimeMessage())], null);

  @override
  Future<StoreImapResult> uidStore(
    MessageSequence sequence,
    List<String> flags, {
    StoreAction? action,
    bool? silent,
    int? unchangedSinceModSequence,
  }) async {
    of.stored.addAll(flags);
    return StoreImapResult();
  }
}

/// Records what would be sent and answers from memory.
class FakeClient extends Fake implements MailClient {
  final sent = <MimeMessage>[];
  final copies = <MimeMessage>[];
  final tried = <MimeMessage>[];

  /// What was marked.
  final stored = <String>[];
  bool? askedForCopy;
  Object? sendError;
  Object? copyError;

  /// Holds the sending until it completes, to do things in between.
  Future<void>? wait;
  MimeMessage? inboxMessage;
  MimeMessage? fullMessage;

  /// What went wrong when connecting, and when signing in to send.
  Object? connectError;
  Object? outgoingError;
  Object? readError;
  int? many;
  int? asked;
  int connects = 0;
  int closed = 0;
  bool up = false;
  Future<void>? connecting;
  final events = StreamController<MailEvent>.broadcast();
  List<Mailbox> folders = const [];

  @override
  Stream<MailEvent> get eventStream => events.stream;

  @override
  bool get isConnected => up;

  @override
  late final ImapClient lowLevelIncomingMailClient = FakeImap(this);
  @override
  late final SmtpClient lowLevelOutgoingMailClient = FakeLine(() => up);

  @override
  Future<void> connect({Duration timeout = const Duration(seconds: 20)}) async {
    connects++;
    await connecting;
    if (connectError case final e?) throw e;
    up = true;
  }

  @override
  Future<void> disconnect() async {
    closed++;
    up = false;
  }

  @override
  Future<bool> supports8BitEncoding() async {
    if (outgoingError case final e?) throw e;
    return true;
  }

  @override
  Future<List<Mailbox>> listMailboxes({List<MailboxFlag>? order}) async => folders;

  @override
  Future<UidResponseCode?> appendMessage(MimeMessage message, Mailbox targetMailbox, {List<String>? flags}) async {
    copies.add(message);
    return null;
  }

  @override
  Future<Mailbox> selectInbox({bool enableCondStore = false, QResyncParameters? qresync}) async =>
      Mailbox(encodedName: 'INBOX', encodedPath: 'INBOX', flags: [], pathSeparator: '/');

  @override
  Future<List<MimeMessage>> fetchMessages({
    Mailbox? mailbox,
    int count = 20,
    int page = 1,
    FetchPreference fetchPreference = FetchPreference.fullWhenWithinSize,
  }) async {
    if (readError case final e?) throw e;
    asked = count;
    if (many case final n?) {
      return [
        for (var i = 0; i < min(n, count); i++)
          MimeMessage.parseFromText('From: a@x.org\r\nSubject: No $i\r\nDate: 1 Dec 2026 09:00:00 +0000\r\n\r\nx'),
      ];
    }
    return [inboxMessage!];
  }

  @override
  Future<MimeMessage> fetchMessageContents(
    MimeMessage message, {
    int? maxSize,
    bool markAsSeen = false,
    List<MediaToptype>? includedInlineTypes,
    Duration? responseTimeout,
  }) async {
    if (readError case final e?) throw e;
    return fullMessage!;
  }

  @override
  Future<void> sendMessage(
    MimeMessage message, {
    MailAddress? from,
    bool appendToSent = true,
    bool supportUnicode = false,
    Mailbox? sentMailbox,
    bool use8BitEncoding = false,
    List<MailAddress>? recipients,
  }) async {
    askedForCopy = appendToSent;
    tried.add(message);
    await wait;
    if (sendError case final e?) throw e;
    sent.add(message);
    if (appendToSent) await appendMessageToFlag(message, MailboxFlag.sent);
  }

  @override
  Future<UidResponseCode?> appendMessageToFlag(
    MimeMessage message,
    MailboxFlag targetMailboxFlag, {
    List<String>? flags,
  }) async {
    if (copyError case final e?) throw e;
    copies.add(message);
    return null;
  }
}

/// The message as the receiver's mail app would read it.
MimeMessage arrived(MimeMessage m) => MimeMessage.parseFromText(m.renderMessage());

MimeMessage withFiles() {
  final b = MessageBuilder.prepareMultipartMixedMessage()
    ..from = [MailAddress('Sam', 'sam@example.org')]
    ..to = [MailAddress('Alex', 'alex@example.org')]
    ..subject = 'Lecture notes'
    ..addTextPlain('The notes are attached.')
    ..addBinary(
      Uint8List.fromList(utf8.encode('page one')),
      MediaType.fromSubtype(MediaSubtype.applicationPdf),
      filename: 'Notes week 3.pdf',
    )
    ..addBinary(
      Uint8List.fromList([1, 2, 3]),
      MediaType.fromSubtype(MediaSubtype.applicationOctetStream),
      filename: 'viewer.exe',
    );
  return arrived(b.buildMimeMessage());
}

void main() {
  late FakeClient client;
  setUp(() {
    client = FakeClient();
    MailService.instance.debugClient = (_) => client;
  });
  tearDown(() => MailService.instance.debugClient = null);

  MimeMessage message(String id, String subject) => MessageBuilder.buildSimpleTextMessage(
    MailAddress('Sam', 'sam@example.org'),
    [MailAddress('Alex', 'alex@example.org')],
    'See you at ten.',
    subject: subject,
    date: DateTime(2026, 12, 1, 9),
    messageId: '<$id@example.org>',
  );

  MimeMessage? replyTo;
  Widget opener() => Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => openCompose(context, const [account], replyTo: replyTo),
          child: const Text('open'),
        ),
      ),
    ),
  );
  Finder field(String hint) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint);
  String typed(WidgetTester t, String hint) => t.widget<TextField>(field(hint)).controller!.text;
  Future<AppDatabase> start(WidgetTester t, [Widget Function()? page, bool demo = false]) {
    replyTo = null;
    return flows.pumpPage(t, (const Size(412, 915), false, 1.0), page ?? opener, demo: demo);
  }

  Future<void> open(WidgetTester t) async {
    await t.tap(find.text('open'));
    await flows.settle(t);
  }

  Future<void> write(WidgetTester t, {String to = 'sam@example.org', String body = 'Friday at one?'}) async {
    await t.enterText(field('To'), to);
    await t.enterText(field('Subject'), 'Lunch');
    await t.enterText(field('Write your message'), body);
    await t.pump();
  }

  group('sending', () {
    testWidgets('the email carries the text that was typed, in any alphabet', (t) async {
      final db = await start(t);
      await open(t);
      const body = 'Καλημέρα Sam,\n\nFriday at one? Tot dan, één koffie €3 = fine.';
      await write(t, body: body);
      await t.tap(find.text('Send'));
      await flows.settle(t);
      expect(find.text('Sent'), findsOneWidget);
      final got = arrived(client.sent.single);
      expect(got.decodeTextPlainPart()!.replaceAll('\r\n', '\n').trim(), body);
      expect(got.decodeSubject(), 'Lunch');
      expect(got.to!.single.email, 'sam@example.org');
      expect(got.from!.single.email, 'alex@example.org');
      await flows.done(t, db);
    });

    testWidgets('a reply names the email it answers and quotes it', (t) async {
      final db = await start(t);
      replyTo = message('first', 'Meeting');
      await open(t);
      await t.tap(find.text('Send'));
      await flows.settle(t);
      final got = arrived(client.sent.single);
      expect(got.getHeaderValue('in-reply-to'), '<first@example.org>');
      expect(got.decodeTextPlainPart(), contains('> See you at ten.'));
      await flows.done(t, db);
    });

    testWidgets('a Sent folder that refuses the copy does not say "not sent"', (t) async {
      client.copyError = 'over quota';
      final db = await start(t);
      await open(t);
      await write(t);
      await t.tap(find.text('Send'));
      await flows.settle(t);
      expect(client.askedForCopy, isFalse);
      expect(client.sent, hasLength(1));
      expect(find.text('Sent'), findsOneWidget);
      expect(find.textContaining('Not sent'), findsNothing);
      expect(find.text('open'), findsOneWidget, reason: 'the page closed');
      await flows.done(t, db);
    });

    test('a copy goes to Sent only after sending, and not where the server files it itself', () async {
      await MailService.instance.send(account, message('a', 'One'));
      await pumpEventQueue();
      expect(client.copies, hasLength(1));

      client.sendError = StateError('refused');
      await expectLater(MailService.instance.send(account, message('b', 'Two')), throwsStateError);
      await pumpEventQueue();
      expect(client.copies, hasLength(1), reason: 'nothing in Sent that never went out');

      client.sendError = null;
      for (final host in ['smtp.gmail.com', 'smtp-mail.outlook.com', 'smtp.office365.com']) {
        await MailService.instance.send(account.copyWith(smtpHost: host), message('c', 'Three'));
      }
      await pumpEventQueue();
      expect(client.copies, hasLength(1));
      expect(MailService.filesSentItself('smtp.notgmail.com'), isFalse);
    });

    testWidgets('closing the page while it sends leaves the page below open', (t) async {
      final gate = Future<void>.delayed(const Duration(seconds: 3));
      client.wait = gate;
      final db = await start(
        t,
        () => Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => opener())),
              child: const Text('below'),
            ),
          ),
        ),
      );
      await t.tap(find.text('below'));
      await flows.settle(t);
      await open(t);
      await write(t);
      await t.tap(find.text('Send'));
      await t.pump();
      await t.tap(find.byIcon(Icons.close_rounded));
      await flows.settle(t);
      await t.pump(const Duration(seconds: 4));
      await flows.settle(t);
      expect(client.sent, hasLength(1));
      expect(find.text('open'), findsOneWidget);
      expect(find.text('below'), findsNothing);
      // It went out, so nothing is offered back.
      await open(t);
      expect(find.textContaining('Restore your unsaved'), findsNothing);
      await flows.done(t, db);
    });

    testWidgets('a wrong address is named, and nobody is left out in silence', (t) async {
      final db = await start(t);
      await open(t);
      await write(t, to: 'sam@example.org, kim');
      await t.tap(find.text('Send'));
      await flows.settle(t);
      expect(find.text('"kim" is not an email address.'), findsOneWidget);
      expect(client.sent, isEmpty);

      await t.enterText(field('To'), 'Sam Berg <sam@example.org>; kim@example.org');
      await t.tap(find.text('Send'));
      await flows.settle(t);
      final to = arrived(client.sent.single).to!;
      expect(to.map((a) => a.email), ['sam@example.org', 'kim@example.org']);
      expect(to.first.personalName, 'Sam Berg');
      await flows.done(t, db);
    });
  });

  group('connections', () {
    final mail = MailService.instance;
    const other = FormatException('odd');

    test('two questions at once share one connection, and closing Mail closes it', () async {
      client
        ..inboxMessage = message('first', 'Hi')
        ..connecting = Future.delayed(const Duration(milliseconds: 10));
      mail.pageOpened();
      await Future.wait([
        mail.inbox([account]),
        mail.inbox([account]),
      ]);
      expect(client.connects, 1);
      expect(client.closed, 0);
      mail.pageClosed();
      expect(client.closed, greaterThan(0));
    });

    test('a refused sign-in closes the line, or the library would try again forever', () async {
      client.connectError = MailException(client, 'NO LOGIN failed');
      final (_, errors) = await mail.inbox([account]);
      expect(errors.single.message, contains('no longer accepted'));
      expect(errors.single.passing, isFalse);
      expect(client.closed, greaterThan(0));
    });

    test('a connection the server ended is closed, not kept trying', () async {
      client.inboxMessage = message('first', 'Hi');
      mail.pageOpened();
      addTearDown(mail.pageClosed);
      await mail.inbox([account]);
      client.events.add(MailConnectionLostEvent(client));
      await pumpEventQueue();
      expect(client.closed, greaterThan(0));
    });

    test('one that died while the phone slept is replaced', () async {
      final made = <FakeClient>[];
      mail.debugClient = (_) {
        made.add(FakeClient()..inboxMessage = message('m${made.length}', 'Mail ${made.length}'));
        return made.last;
      };
      mail.pageOpened();
      addTearDown(mail.pageClosed);
      await mail.inbox([account]);
      made.single.readError = other;
      final (items, errors) = await mail.inbox([account]);
      expect(made, hasLength(2));
      expect(errors, isEmpty);
      expect(items.single.subject, 'Mail 1');
    });

    test('an account that can not be reached keeps what it showed', () async {
      client.inboxMessage = message('first', 'Kept');
      await mail.inbox([account]);
      client.connectError = const SocketException('Connection refused');
      final (items, errors) = await mail.inbox([account]);
      expect(items.single.subject, 'Kept');
      expect(errors.single.passing, isTrue);
    });

    test('a sender without a name or address still has a letter to show', () {
      final m = message('first', 'Hi')..from = [const MailAddress('', '')];
      expect(MailItem(account, m).sender, 'Unknown');
    });
  });

  group('sent or not', () {
    final mail = MailService.instance;
    MailException smtp(String line) =>
        MailException.fromSmtp(client, SmtpException(SmtpClient('x'), SmtpResponse([line])));

    test('a line that drops while sending is neither sent nor "not sent"', () async {
      client.sendError = MailException.fromSmtp(client, SmtpException.message(SmtpClient('x'), 'connection lost: x'));
      await expectLater(mail.send(account, message('a', 'One')), throwsA(isA<MailMaybeSent>()));
      expect(client.copies, isEmpty);
    });

    test('a server that never answers does not keep it sending forever', () {
      fakeAsync((time) {
        client.wait = Completer<void>().future;
        Object? error;
        mail.send(account, message('a', 'One')).catchError((Object e) => error = e);
        time.elapse(const Duration(minutes: 3));
        expect(error, isA<MailMaybeSent>());
        // And the next email is not stuck behind it.
        client.wait = null;
        var sent = false;
        mail.send(account, message('b', 'Two')).then((_) => sent = true);
        time.elapse(const Duration(seconds: 1));
        expect(sent, isTrue);
      });
    });

    test('a refusal, and a problem before anything was handed over, are "not sent" with the reason', () async {
      client.sendError = smtp('550 5.1.1 No such user here');
      await expectLater(
        mail.send(account, message('a', 'One')),
        throwsA(
          isA<MailProblem>().having((p) => p.text, 'text', 'The mail server refused it. 550 5.1.1 No such user here'),
        ),
      );
      client.outgoingError = TimeoutException('slow');
      await expectLater(
        mail.send(account, message('a', 'One')),
        throwsA(isA<MailProblem>().having((p) => p.kind, 'kind', MailProblemKind.unreachable)),
      );
    });

    test('a server that does not mark its Sent folder still gets the copy', () async {
      client.folders = [Mailbox(encodedName: 'Sent Items', encodedPath: 'Sent Items', flags: [], pathSeparator: '/')];
      client.copyError = 'no folder with that flag';
      await mail.send(account, message('a', 'One'));
      await pumpEventQueue();
      expect(client.copies, hasLength(1));
    });

    test('a slow server is not a wrong password because of a name in the stack trace', () {
      final p = describeMailError(
        MailException(
          client,
          'null:  timeout',
          stackTrace: StackTrace.fromString('#0      PlainAuthentication.authenticate (package:enough_mail/x.dart:1)'),
        ),
        provider: 'gmail',
        host: 'imap.gmail.com',
        port: 993,
      );
      expect(p.kind, MailProblemKind.unreachable);
    });
  });

  group('Microsoft sign-in', () {
    OauthToken token(String name, {bool old = false}) => OauthToken(
      accessToken: 'key-$name',
      expiresIn: 3600,
      refreshToken: 'renew-$name',
      scope: 'x',
      tokenType: 'Bearer',
      created: DateTime.now().toUtc().subtract(Duration(hours: old ? 2 : 0)),
    );
    var asked = 0;
    Future<OauthToken> renew(OauthToken t, {Future<void> Function()? during}) => http.runWithClient(
      () => MailService.instance.renew(1, 'app', t),
      () => MockClient((_) async {
        asked++;
        await during?.call();
        return http.Response(
          jsonEncode({
            'access_token': 'key-new',
            'refresh_token': 'renew-new',
            'expires_in': 3600,
            'scope': 'x',
            'token_type': 'Bearer',
          }),
          200,
        );
      }),
    );
    Future<String?> saved() async =>
        MailSecret.parse((await MailService.instance.savedSecret(1)) ?? '').token?.accessToken;
    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      asked = 0;
      FlutterSecureStorage.setMockInitialValues({'mail-pass-1': MailService.oauthSecret('app', token('a', old: true))});
    });

    test('is renewed once for everyone who asks', () async {
      final got = await Future.wait([renew(token('a', old: true)), renew(token('a', old: true))]);
      expect(got.map((t) => t.accessToken), ['key-new', 'key-new']);
      expect(asked, 1);
      expect(await saved(), 'key-new');
      // Someone still holding the old one gets what is saved.
      expect((await renew(token('a', old: true))).accessToken, 'key-new');
      expect(asked, 1);
    });

    test('does not write over a sign-in made in the meantime, or bring back a removed one', () async {
      await renew(
        token('a', old: true),
        during: () => MailService.instance.savePassword(1, MailService.oauthSecret('app', token('b'))),
      );
      expect(await saved(), 'key-b');

      FlutterSecureStorage.setMockInitialValues({'mail-pass-1': MailService.oauthSecret('app', token('a', old: true))});
      await renew(token('a', old: true), during: () => MailService.instance.forget(1));
      expect(await MailService.instance.savedSecret(1), isNull);
    });

    test('without a connection it does not ask to sign in again', () {
      MailProblemKind kind(String why) => describeMailError(
        'MailException: Unable to refresh token: $why',
        provider: 'outlook',
        host: 'x',
        port: 993,
        oauth: true,
      ).kind;
      expect(kind("ClientException with SocketException: Failed host lookup: 'login'"), MailProblemKind.unreachable);
      expect(kind('AADSTS70000: The grant was revoked'), MailProblemKind.signInExpired);
    });
  });

  testWidgets('when it is not known whether it went out, that is said, and the same email keeps its name', (t) async {
    client.sendError = MailException.fromSmtp(client, SmtpException.message(SmtpClient('x'), 'connection lost: x'));
    final db = await start(t);
    await open(t);
    await write(t);
    await t.tap(find.text('Send'));
    await flows.settle(t);
    expect(find.text('Was it sent?'), findsOneWidget);
    expect(find.textContaining('Look in your Sent folder'), findsOneWidget);
    await t.tap(find.text('OK'));
    await flows.settle(t);
    client.sendError = null;
    await t.tap(find.text('Send'));
    await flows.settle(t);
    expect(client.tried, hasLength(2));
    expect({for (final m in client.tried) m.getHeaderValue('message-id')}, hasLength(1));
    await flows.done(t, db);
  });

  testWidgets('an email still on its way out is not offered back to be sent twice', (t) async {
    client.wait = Future<void>.delayed(const Duration(seconds: 5));
    final db = await start(t);
    await open(t);
    await write(t);
    await t.tap(find.text('Send'));
    await t.pump();
    await t.tap(find.byIcon(Icons.close_rounded));
    await flows.settle(t);
    await open(t);
    expect(find.textContaining('Restore your unsaved'), findsNothing);
    // Another one, kept while the first is still leaving, is not lost when that one arrives.
    await write(t, body: 'Something else');
    await t.tap(find.byIcon(Icons.close_rounded));
    await flows.settle(t);
    await t.pump(const Duration(seconds: 6));
    expect(client.sent, hasLength(1));
    await flows.settle(t);
    await open(t);
    await t.tap(find.text('Restore'));
    await flows.settle(t);
    expect(typed(t, 'Write your message'), 'Something else');
    await flows.done(t, db);
  });

  group('reply to all', () {
    MimeMessage group(String from) => MimeMessage.parseFromText(
      'From: $from\r\nTo: Alex <alex@example.org>, kim@example.org\r\nCc: Lee <lee@example.org>, SAM@example.org\r\n'
      'Subject: Trip\r\nMessage-ID: <g@example.org>\r\n\r\nWho drives?',
    );

    test('reaches everyone once, and never myself', () {
      final m = group('sam@example.org');
      expect('${replyRecipients(m, 'alex@example.org')}', '([sam@example.org], [])');
      expect(
        '${replyRecipients(m, 'Alex@example.org', all: true)}',
        '([sam@example.org, kim@example.org], [lee@example.org])',
      );
      expect(hasOthers(m, 'alex@example.org'), isTrue);
      expect(hasOthers(message('a', 'x'), 'alex@example.org'), isFalse);
      // My own email: on to the people it went to.
      expect(replyRecipients(group('alex@example.org'), 'alex@example.org').$1, ['kim@example.org']);
    });

    test('leaves out every address that is mine, and nobody is on it twice', () {
      MimeMessage mail(String head) => MimeMessage.parseFromText('$head\r\nSubject: x\r\n\r\nx');
      final m = mail(
        'From: sam@example.org\r\nReply-To: list@example.org\r\n'
        'To: alex+shop@example.org, List@example.org, work@example.net\r\nCc: kim@example.org, KIM@example.org',
      );
      expect(
        '${replyRecipients(m, 'alex@example.org', all: true, own: {'alex@example.org', 'Work@example.net'})}',
        '([list@example.org], [kim@example.org])',
      );
      // Something I sent with only copies: to those people, not to me as well.
      final sent = mail('From: alex@example.org\r\nCc: kim@example.org');
      expect('${replyRecipients(sent, 'alex@example.org', all: true)}', '([], [kim@example.org])');
      // A note to myself still has someone to go to.
      final self = mail('From: alex@example.org\r\nTo: alex@example.org');
      expect('${replyRecipients(self, 'alex@example.org', all: true)}', '([alex@example.org], [])');
      expect(hasOthers(self, 'alex@example.org'), isFalse);
    });

    test('what goes over the line names nobody from Bcc, while they do get it', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final heard = StringBuffer();
      server.listen((s) {
        s.write('220 hi\r\n');
        var data = false;
        var chunk = 0;
        final buffer = StringBuffer();
        s.listen((bytes) {
          heard.write(latin1.decode(bytes));
          buffer.write(latin1.decode(bytes));
          while (true) {
            final all = buffer.toString();
            if (chunk > 0) {
              if (all.length < chunk) return;
              buffer
                ..clear()
                ..write(all.substring(chunk));
              chunk = 0;
              s.write('250 ok\r\n');
              continue;
            }
            final until = data ? all.indexOf('\r\n.\r\n') : all.indexOf('\r\n');
            if (until < 0) return;
            buffer
              ..clear()
              ..write(all.substring(until + (data ? 5 : 2)));
            final said = all.substring(0, until).toUpperCase();
            if (!data && said.startsWith('BDAT')) {
              chunk = int.parse(said.split(' ')[1]);
              continue;
            }
            final start = !data && said == 'DATA';
            s.write(
              start
                  ? '354 go\r\n'
                  : !data && said.startsWith('EHLO')
                  ? '250-here\r\n250 CHUNKING\r\n'
                  : '250 ok\r\n',
            );
            data = start;
          }
        });
      });
      // Enough of them that the header is folded over several lines.
      final hidden = [for (var i = 0; i < 12; i++) 'secret.person$i@example.org'];
      final m =
          (MessageBuilder(text: 'Hello', characterSet: CharacterSet.utf8)
                ..from = [const MailAddress('Alex', 'alex@example.org')]
                ..to = [const MailAddress('Sam', 'sam@example.org')]
                ..bcc = [for (final h in hidden) MailAddress('Hidden Name', h)]
                ..subject = 'Trip')
              .buildMimeMessage();
      // The email itself has them, for the copy in Sent.
      expect(m.renderMessage(), contains('Bcc: '));
      final smtp = SmtpClient('hub.local');
      await smtp.connectToServer('127.0.0.1', server.port, isSecure: false);
      await smtp.ehlo();
      for (final send in [smtp.sendMessage, (MimeMessage m) => smtp.sendChunkedMessage(m, supportUnicode: false)]) {
        heard.clear();
        await send(m);
        final lines = '$heard'.split('\r\n');
        for (final h in hidden) {
          expect(lines.where((l) => l.contains(h)).toList(), [startsWith('RCPT TO:')], reason: h);
        }
        expect('$heard', contains('Subject: Trip'));
        expect('$heard'.toLowerCase(), isNot(contains('bcc')));
        expect('$heard', isNot(contains('Hidden')));
      }
      await smtp.disconnect();
    });

    testWidgets('all lines fit a small phone with large text', (t) async {
      const long = 'a.very.long.name.of.someone@students.university.example.org';
      final db = await flows.pumpPage(
        t,
        (const Size(320, 640), false, 2.0),
        () => Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                openCompose(context, [account.copyWith(email: long), account.copyWith(id: 2, email: long)]),
            child: const Text('open'),
          ),
        ),
        demo: false,
      );
      await open(t);
      expect(t.takeException(), isNull);
      expect(t.getSize(field('To')).width, greaterThan(250));
      await t.tap(find.text('Cc/Bcc'));
      await flows.settle(t);
      for (final hint in ['To', 'Cc', 'Bcc']) {
        await t.enterText(field(hint), '$long, sam@example.org');
        await t.pump();
        expect(t.getRect(field(hint)).right, lessThanOrEqualTo(320));
        expect(t.getSize(field(hint)).height, greaterThanOrEqualTo(44), reason: hint);
      }
      expect(t.takeException(), isNull);
      await flows.done(t, db);
    });

    testWidgets('fills in Cc, and Bcc stays out of what others see', (t) async {
      replyTo = group('sam@example.org');
      final db = await start(
        t,
        () => Builder(
          builder: (context) => TextButton(
            onPressed: () => openCompose(context, const [account], replyTo: group('sam@example.org'), all: true),
            child: const Text('open'),
          ),
        ),
      );
      await open(t);
      expect(typed(t, 'To'), 'sam@example.org, kim@example.org');
      expect(typed(t, 'Cc'), 'lee@example.org');
      await t.enterText(field('Bcc'), 'max@example.org');
      await t.tap(find.text('Send'));
      await flows.settle(t);
      final m = client.sent.single;
      expect(m.recipientAddresses, ['sam@example.org', 'kim@example.org', 'lee@example.org', 'max@example.org']);
      await flows.done(t, db);
    });
  });

  test('an email made to be slow is read quickly', () async {
    for (final evil in ['<!--', '<style>', '<', '<a href=x>', '\n<br>', '<a ']) {
      final watch = Stopwatch()..start();
      htmlToSpans(evil * (300000 ~/ evil.length));
      expect(watch.elapsedMilliseconds, lessThan(3000), reason: evil);
    }
    expect(htmlToText('5 < 6 and <b>7</b> > 6'), '5 < 6 and 7 > 6');
    final long = await readMessage(message('a', 'x')..mimeData = null);
    expect(long, isEmpty);
    final m = MimeMessage.parseFromText('Subject: x\r\n\r\n${'word ' * 60000}');
    final spans = await readMessage(m);
    expect(spans.last.text, contains('The rest is not shown'));
    expect(spans.map((s) => s.text).join().length, lessThan(201000));
  });

  test('recipients as people type them', () {
    List<String> emails(String s) => parseRecipients(s).$1.map((a) => a.email).toList();
    expect(emails('a@x.org b@x.org,c@x.org;\nd@x.org'), ['a@x.org', 'b@x.org', 'c@x.org', 'd@x.org']);
    expect(emails('"Berg, Sam" <sam@x.org>, '), ['sam@x.org']);
    expect(parseRecipients('"Berg, Sam" <sam@x.org>').$1.single.personalName, 'Berg, Sam');
    expect(parseRecipients('Sam sam@x.org').$2, 'Sam sam@x.org');
    expect(parseRecipients('Sam <sam>').$2, 'Sam <sam>');
    expect(parseRecipients('a@b@c').$2, 'a@b@c');
    expect(emails('  '), isEmpty);
    expect(parseRecipients('  ').$2, isNull);
  });

  testWidgets('unsent replies to two emails are both kept', (t) async {
    final db = await start(t);
    for (final id in ['first', 'second']) {
      replyTo = message(id, 'Meeting $id');
      await open(t);
      await t.enterText(field('Write your message'), 'Answer to $id');
      await t.pump();
      await t.tap(find.byIcon(Icons.close_rounded));
      await flows.settle(t);
    }
    for (final id in ['first', 'second']) {
      replyTo = message(id, 'Meeting $id');
      await open(t);
      await t.tap(find.text('Restore'));
      await flows.settle(t);
      expect(typed(t, 'Write your message'), 'Answer to $id');
      await t.tap(find.byIcon(Icons.close_rounded));
      await flows.settle(t);
    }
    await flows.done(t, db);
  });

  testWidgets('kept replies: the one from the older version is found, and old ones make room', (t) async {
    final db = await start(t);
    final settings = t.element(find.text('open')).settingsOnce;
    const store = Draft('draft.test');
    const replies = ReplyDrafts(store, max: 3);
    store.write(settings, {'reply': '<old@x>', 'body': 'from before'});
    expect(replies.read(settings, '<old@x>')!['body'], 'from before');
    for (final id in ['a', 'b', 'c']) {
      replies.write(settings, id, {'body': id});
    }
    expect(replies.read(settings, '<old@x>'), isNull);
    expect(replies.read(settings, 'a')!['body'], 'a');
    replies.clear(settings, 'a');
    expect(replies.read(settings, 'a'), isNull);
    expect(replies.read(settings, 'c')!['body'], 'c');
    await flows.done(t, db);
  });

  group('text', () {
    test('characters written as codes or names read as characters, once', () {
      expect(
        htmlToText('<p>It&rsquo;s 5&deg;, caf&eacute; &#x27;Zo&euml;&#39; &#8211; &hellip; &alpha;&Omega; &#146;</p>'),
        "It’s 5°, café 'Zoë' – … αΩ ’",
      );
      expect(htmlToText('Write &amp;lt;b&amp;gt; &unknown; for bold'), 'Write &lt;b&gt; &unknown; for bold');
      // Numbers that are no character once broke the whole page.
      expect(htmlToText('a&#99999999999999999999;b&#x110000;c&#xD800;d&#0;'), 'abcd');
    });

    test('links in HTML keep where they go, without cluttering the text', () {
      const html =
          '<p>Hi, <a class="b" href="https://shop.example/t?a=1&amp;b=2"> track it </a>now.</p>'
          "<a href='mailto:help@shop.example?subject=x'>Ask us</a> <a href=\"javascript:alert(1)\">no</a> "
          '<a href="file:///C:/x.bat">nor this</a><a href="https://p.example"><img src="x"></a>';
      expect(htmlToText(html), 'Hi, track it now.\nAsk us no nor this');
      final links = htmlToSpans(html).where((s) => s.link != null).toList();
      expect(links.map((s) => s.text), ['track it', 'Ask us']);
      expect('${links.first.link}', 'https://shop.example/t?a=1&b=2');
      expect(mailtoAddress(links.last.link!), 'help@shop.example');
      // A message can't make up a link by writing the marks itself.
      expect(htmlToSpans('&#xE000;7&#xE001;x&#xE002;').any((s) => s.link != null), isFalse);
      expect(htmlToText('<a href="https://a.example">one <a href="https://b.example">two</a> end'), 'one two end');
    });

    test('addresses written out in plain text', () {
      final s = findLinks('See https://a.example/x_(y), or www.b.example. Mail (sam@example.org)!');
      expect(s.map((x) => x.text).join(), 'See https://a.example/x_(y), or www.b.example. Mail (sam@example.org)!');
      expect(s.where((x) => x.link != null).map((x) => '${x.link}'), [
        'https://a.example/x_(y)',
        'https://www.b.example',
        'mailto:sam@example.org',
      ]);
    });

    test('a link whose words name another site is caught', () {
      bool lies(String text, String to) => linkLies(MailSpan(text, Uri.parse(to)));
      expect(lies('www.bank.example', 'https://bank.example.evil.test/login'), isTrue);
      expect(lies('https://bank.example/login', 'https://evil.test'), isTrue);
      expect(lies('bank.example', 'https://www.bank.example/x'), isFalse);
      expect(lies('Log in', 'https://evil.test'), isFalse);
      expect(lies('sam@example.org', 'mailto:other@evil.test'), isTrue);
      expect(lies('sam@example.org', 'mailto:sam@example.org'), isFalse);
    });
  });

  group('reading', () {
    Future<AppDatabase> inbox(WidgetTester t, {bool demo = false}) async {
      client.inboxMessage ??= message('first', 'Lecture notes');
      final db = await start(t, () => const MailPage(), demo);
      await t.runAsync(
        () => db.saveMailAccount(
          MailboxAccountsCompanion.insert(
            provider: 'imap',
            name: 'Alex',
            email: 'alex@example.org',
            imapHost: 'imap.example.org',
            imapPort: 993,
            imapSecurity: 'ssl',
            smtpHost: 'smtp.example.org',
            smtpPort: 465,
            smtpSecurity: 'ssl',
            color: 0xFF336699,
          ),
        ),
      );
      await flows.settle(t, 8);
      return db;
    }

    testWidgets('an email that was read stops being bold in the list', (t) async {
      client.fullMessage = message('first', 'Lecture notes');
      final db = await inbox(t);
      FontWeight weight() => t.widget<Text>(find.text('Lecture notes')).style!.fontWeight!;
      expect(weight(), FontWeight.w600);
      await t.tap(find.text('Lecture notes'));
      await flows.settle(t);
      await t.pageBack();
      await flows.settle(t);
      expect(weight(), FontWeight.w400);
      await flows.done(t, db);
    });

    testWidgets('what could not be loaded can be tried again, on the list and in an email', (t) async {
      client.connectError = const SocketException('Connection refused');
      final db = await inbox(t);
      expect(find.textContaining("Can't reach"), findsOneWidget);
      expect(find.text('Fix'), findsNothing);
      client.connectError = null;
      await t.tap(find.text('Try again'));
      await flows.settle(t);
      expect(find.textContaining("Can't reach"), findsNothing);

      client.readError = MailException(client, 'null:  timeout');
      await t.tap(find.text('Lecture notes'));
      await flows.settle(t);
      expect(find.textContaining("Can't reach"), findsOneWidget);
      client
        ..readError = null
        ..fullMessage = message('first', 'Lecture notes');
      await t.tap(find.text('Try again'));
      await flows.settle(t);
      expect(find.textContaining('See you at ten'), findsOneWidget);
      await flows.done(t, db);
    });

    testWidgets('older mail that could not be loaded can be asked for again', (t) async {
      client.many = 45;
      final db = await inbox(t);
      final older = find.text('Show older');
      await t.scrollUntilVisible(older, 600, scrollable: find.byType(Scrollable).first);
      client.readError = const SocketException('gone');
      await t.tap(older);
      await flows.settle(t);
      client.readError = null;
      await t.scrollUntilVisible(older, 600, scrollable: find.byType(Scrollable).first);
      await t.tap(older);
      await flows.settle(t);
      expect(client.asked, 45);
      expect(older, findsNothing);
      await flows.done(t, db);
    });

    testWidgets('older mail comes in pages', (t) async {
      client.many = 45;
      final db = await inbox(t);
      expect(client.asked, 30);
      await t.scrollUntilVisible(find.text('Show older'), 600, scrollable: find.byType(Scrollable).first);
      await t.tap(find.text('Show older'));
      await flows.settle(t);
      expect(client.asked, 45);
      expect(find.text('Show older'), findsNothing);
      await flows.done(t, db);
    });

    testWidgets('a link first shows where it goes, and an address starts an email', (t) async {
      final launched = <String>[];
      const launcher = MethodChannel('plugins.flutter.io/url_launcher');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, (c) async {
        launched.add('${c.arguments}');
        return true;
      });
      addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, null));
      client.fullMessage = MimeMessage.parseFromText(
        'From: Sam <sam@example.org>\r\nSubject: Lecture notes\r\nContent-Type: text/html; charset=utf-8\r\n\r\n'
        '<p><a href="https://evil.test/login">www.bank.example</a></p><p>Or mail kim@example.org</p>',
      );
      final db = await inbox(t);
      await t.tap(find.text('Lecture notes'));
      await flows.settle(t);

      void tapWords(String words) {
        final body = t.widget<SelectableText>(find.byWidgetPredicate((w) => w is SelectableText && w.textSpan != null));
        body.textSpan!.visitChildren((s) {
          if (s is TextSpan && s.text == words) (s.recognizer! as TapGestureRecognizer).onTap!();
          return true;
        });
      }

      tapWords('www.bank.example');
      await flows.settle(t);
      expect(find.text('Open this link?'), findsOneWidget);
      expect(find.text('evil.test'), findsOneWidget);
      expect(find.text('https://evil.test/login'), findsOneWidget);
      expect(find.text('The email shows a different site: www.bank.example'), findsOneWidget);
      expect(launched, isEmpty, reason: 'nothing opens before it is confirmed');
      await t.tapAt(const Offset(200, 20));
      await flows.settle(t);

      tapWords('kim@example.org');
      await flows.settle(t);
      await t.tap(find.text('Write').last);
      await flows.settle(t);
      expect(find.text('New email'), findsOneWidget);
      expect(typed(t, 'To'), 'kim@example.org');
      await flows.done(t, db);
    });

    testWidgets('attachments are listed, and one can be kept in a space', (t) async {
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final root = Directory.systemTemp.createTempSync('mailfiles');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        paths,
        (c) async => '${root.path}${Platform.pathSeparator}${c.method == 'getTemporaryDirectory' ? 'tmp' : 'support'}',
      );
      addTearDown(() {
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, null);
        root.deleteSync(recursive: true);
      });
      client.fullMessage = withFiles();
      final db = await inbox(t);
      final space = (await t.runAsync(
        () => db.customSelect("SELECT id FROM spaces WHERE name = 'University'").getSingle(),
      ))!.read<int>('id');
      await t.tap(find.text('Lecture notes'));
      await flows.settle(t);
      expect(find.text('2 attachments'), findsOneWidget);
      expect(find.text('Notes week 3.pdf'), findsOneWidget);
      expect(find.text('8 B'), findsOneWidget);
      expect(find.text('This file can run a program, so it stays closed'), findsOneWidget);
      expect(find.byTooltip('Save to a space'), findsOneWidget, reason: 'not for the program');

      await t.tap(find.byTooltip('Save to a space'));
      await flows.settle(t);
      await t.tap(find.text('University'));
      for (var i = 0; i < 60 && find.text('Saved in University').evaluate().isEmpty; i++) {
        await flows.settle(t, 1);
      }
      expect(find.text('Saved in University'), findsOneWidget);
      final item = (await t.runAsync(() => db.select(db.spaceItems).getSingle()))!;
      expect(item.spaceId, space);
      expect(item.kind, 'file');
      expect(item.title, 'Notes week 3.pdf');
      expect(item.body, contains('Lecture notes'));
      expect(await t.runAsync(() async => (await KeptFiles.fileOf(item.url)).readAsString()), 'page one');
      await flows.done(t, db);
    });

    test('names from an email can not lead elsewhere or hide what a file is', () {
      expect(cleanFileName(r'..\..\Startup\run.pdf'), 'run.pdf');
      expect(cleanFileName('../../hub.sqlite'), 'hub.sqlite');
      expect(cleanFileName('invoice\u202Efdp.exe'), 'invoicefdp.exe');
      expect(cleanFileName('a:b?.pdf. '), 'a_b_.pdf');
      expect(cleanFileName('..'), 'file');
      expect(cleanFileName('${'x' * 300}.pdf'), hasLength(120));
      expect(cleanFileName('nul.pdf'), '_nul.pdf');
      expect(cleanFileName('run.exe\u200B'), 'run.exe');
      final long = cleanFileName('${'ἀ' * 200}.pdf');
      expect(utf8.encode(long).length, lessThanOrEqualTo(240));
      expect(long, endsWith('ἀ.pdf'));
      expect(isProgram('Invoice.pdf.EXE'), isTrue);
      expect(isProgram('Invoice.pdf'), isFalse);
    });
  });
}
