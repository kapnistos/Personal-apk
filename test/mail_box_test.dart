// Mail against a small mail server on this computer: what happens on a bad line, and that nothing is lost or sent
// twice. No real mailbox is ever touched.
import 'dart:convert';
import 'dart:io';

import 'package:enough_mail/enough_mail.dart' show Mailbox, MailboxFlag, MimeMessage;
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/mail/mail_attachments.dart';
import 'package:hub/apps/mail/mail_core.dart';
import 'package:hub/apps/mail/mail_threads.dart';

import 'mail_server_fake.dart';

void main() {
  final mail = MailService.instance;
  final box = MailBox.instance;
  late FakeMailServer server;

  Future<void> serve(FakeMailServer s) async {
    server = s;
    await s.start();
    mail.debugClient = s.client;
    mail.pageOpened();
    addTearDown(() async {
      mail
        ..pageClosed()
        ..debugClient = null
        ..quiet = const Duration(seconds: 15);
      await s.stop();
    });
  }

  FakeMailServer plain({String can = 'MOVE UIDPLUS UNSELECT', List<Letter>? inbox}) => FakeMailServer([
    Folder('INBOX', '', inbox ?? [Letter(letter('a', 'First')), Letter(letter('b', 'Second'))]),
    Folder('Sent', r'\Sent'),
    Folder('Archive', r'\Archive'),
    Folder('Trash', r'\Trash'),
    Folder('Drafts', r'\Drafts'),
    Folder('Projects/Boat'),
  ], can: can);

  FakeMailServer gmail(List<Letter> inbox, {List<Letter>? all}) => FakeMailServer([
    Folder('INBOX', '', inbox),
    Folder('[Gmail]', r'\Noselect'),
    Folder('[Gmail]/All Mail', r'\All', all ?? [for (final l in inbox) Letter(l.text, thread: l.thread)]),
    Folder('[Gmail]/Bin', r'\Trash'),
    Folder('[Gmail]/Sent Mail', r'\Sent'),
    Folder('Work'),
  ], can: 'MOVE UIDPLUS UNSELECT X-GM-EXT-1');

  Future<List<MailItem>> inbox([int count = 30]) async {
    final (items, errors) = await mail.inbox([server.account()], perAccount: count);
    expect(errors.map((e) => e.message), isEmpty);
    return items;
  }

  MailItem named(List<MailItem> items, String subject) => items.singleWhere((i) => i.subject == subject);

  group('a bad line', () {
    test('a line that died without a word is noticed soon, and the list still comes', () async {
      await serve(plain());
      await inbox();
      server.goSilent();
      mail.quiet = Duration.zero;
      final clock = Stopwatch()..start();
      expect(await inbox(), hasLength(2));
      expect(clock.elapsed, lessThan(const Duration(seconds: 12)));
      expect(server.connections, 2);
    });

    test('a server that hangs up on a quiet line is not called back until there is a question', () async {
      await serve(plain());
      await inbox();
      server.hangUp();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect((server.open, server.connections), (0, 1));
      expect(await inbox(), hasLength(2));
      expect(server.connections, 2);
    });

    test('a server that hangs up gets one new line, not a crowd of them', () async {
      await serve(plain());
      await inbox();
      server.hangUp();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(await inbox(), hasLength(2));
      // The library would keep a second one going by itself.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(server.connections, 2);
      expect(await inbox(), hasLength(2));
      final now = server.connections;
      await inbox();
      expect(server.connections, now);
    });

    test('a line that drops halfway through a list is tried once more', () async {
      await serve(plain());
      await inbox();
      server.hangUpOn = 'FETCH';
      expect(await inbox(), hasLength(2));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // The one that dropped and the one of the second try.
      expect((server.connections, server.open), (2, 1));
    });

    for (final (at, how) in [('LOGIN', 'while signing in'), ('SELECT', 'at the first question')]) {
      test('a server that always hangs up $how gets one sign-in for each question', () async {
        await serve(
          plain()
            ..hangUpOn = at
            ..always = true,
        );
        for (var asked = 1; asked <= 2; asked++) {
          final (_, errors) = await mail.inbox([server.account()]);
          expect(errors.single.passing, isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 700));
          expect((server.connections, server.open), (asked, 0));
        }
      });
    }

    test('trying out an account is one sign-in, also when the server hangs up on it', () async {
      await serve(
        plain()
          ..hangUpOn = 'LOGIN'
          ..always = true,
      );
      await expectLater(mail.test(server.account(), 'made-up'), throwsA(isA<MailProblem>()));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect((server.connections, server.open), (1, 0));
    });

    test('a server that starts to hang up every time gets one new sign-in, not a row', () async {
      await serve(plain());
      await inbox();
      server
        ..hangUpOn = 'FETCH'
        ..always = true;
      final (kept, errors) = await mail.inbox([server.account()]);
      expect(errors.single.passing, isTrue);
      expect(kept, hasLength(2));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect((server.connections, server.open), (2, 0));
    });

    test('opening an email while another folder loads reads the right one', () async {
      await serve(
        plain(inbox: [Letter(letter('a', 'In the inbox', body: 'inbox words'))])
          ..at('Archive').add(Letter(letter('z', 'In the archive', body: 'archive words'))),
      );
      final item = (await inbox()).single;
      server.slow = const Duration(milliseconds: 20);
      final got = await Future.wait([
        box.load([server.account()], MailFolder.archive),
        mail.open(item).then((m) => MailList([MailItem(server.account(), m)])),
        box.load([server.account()], MailFolder.archive),
      ]);
      expect(got[0].items.single.subject, 'In the archive');
      expect(messageText(got[1].items.single.message), 'inbox words');
      expect(got[2].items.single.subject, 'In the archive');
      expect(server.connections, 1);
    });

    test('without a page open no line stays open, and none comes back by itself', () async {
      await serve(plain());
      await inbox();
      expect(server.open, 1);
      mail.pageClosed();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.open, 0);
      final item = named(await inbox(), 'First');
      await box.undo(await box.move([item], MailFolder.bin));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final made = server.connections;
      server.hangUp();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect((server.open, server.connections), (0, made));
      mail.pageOpened();
    });

    test('a revoked password says what happened and how to fix it', () async {
      await serve(plain()..refuse = '[AUTHENTICATIONFAILED] Invalid credentials (Failure)');
      final (_, errors) = await mail.inbox([server.account(provider: 'gmail')]);
      expect(errors.single.passing, isFalse);
      expect(errors.single.message, startsWith('Google no longer accepts the app password'));
      expect(errors.single.message, contains('Make a new one'));
    });

    test('too many connections is not a wrong password', () async {
      await serve(plain()..refuse = '[ALERT] Too many simultaneous connections. (Failure)');
      final (_, errors) = await mail.inbox([server.account(provider: 'gmail')]);
      expect(errors.single.passing, isTrue);
      expect(errors.single.message, contains('busy'));
    });

    test('looking at a folder never removes what another app marked as deleted', () async {
      // Without UNSELECT the library closes a folder, and closing removes.
      await serve(
        plain(
          can: 'UIDPLUS',
          inbox: [
            Letter(letter('a', 'Marked'), flags: {r'\Deleted'}),
            Letter(letter('b', 'Kept')),
          ],
        ),
      );
      expect((await inbox()).map((i) => i.subject), ['Kept']);
      await box.load([server.account()], MailFolder.archive);
      await inbox();
      expect(server.at('INBOX').subjects, ['Marked', 'Kept']);
    });

    test('a folder that was renewed never shows another email under an old number', () async {
      await serve(plain());
      final old = named(await inbox(), 'First');
      server.at('INBOX')
        ..validity = 8
        ..letters.first.uid = 99
        ..letters.last.uid = 1;
      await expectLater(mail.open(old), throwsA(isA<MailProblem>()));
      await expectLater(box.move([old], MailFolder.bin), throwsA(isA<MailProblem>()));
      expect(server.at('INBOX').letters, hasLength(2));
    });
  });

  group('sending', () {
    MimeMessage note() => MimeMessage.parseFromText(letter('out-1', 'Lunch', from: 'Alex <alex@example.org>'));
    setUp(() async {
      await serve(plain());
    });

    test('a line left over from the last email is not used again', () async {
      await mail.send(server.account(), note());
      server.goSilent();
      mail.quiet = Duration.zero;
      final clock = Stopwatch()..start();
      await mail.send(server.account(), note());
      expect(clock.elapsed, lessThan(const Duration(seconds: 10)));
      expect(server.mailed, hasLength(2));
    });

    test('a line that drops after the handover is never followed by a second try', () async {
      server.dropAfterMail = true;
      await expectLater(mail.send(server.account(), note()), throwsA(isA<MailMaybeSent>()));
      expect(server.mailed, hasLength(1));
    });

    test('Proton Bridge files it itself: no second copy, and after a drop Ember looks there', () async {
      // Its address is only this computer.
      final a = server.account(provider: 'proton');
      server.filesSent = true;
      MimeMessage bridge(String id) => MimeMessage.parseFromText(letter(id, id, from: 'Alex <alex@example.org>'));
      await mail.send(a, bridge('One'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // Only this one: the copy of an email from the test before may still come in.
      expect(server.said.where((s) => s.startsWith('APPEND') && s.contains('Subject: One')), isEmpty);
      expect(server.at('Sent').subjects.where((s) => s == 'One'), hasLength(1));
      server.dropAfterMail = true;
      await mail.send(a, bridge('Two'));
      expect(server.mailed, hasLength(2));
    });

    test('where the server files what it sends, Ember looks there before it doubts', () async {
      // Only the name counts for that; the line itself still goes to the made-up server.
      final a = server.account().copyWith(smtpHost: 'smtp.gmail.com');
      server
        ..dropAfterMail = true
        ..filesSent = true;
      await mail.send(a, note());
      expect(server.mailed, hasLength(1));
      server.filesSent = false;
      server.at('Sent').letters.clear();
      await expectLater(mail.send(a, note()), throwsA(isA<MailMaybeSent>()));
      expect(server.mailed, hasLength(2));
    });
  });

  group('archive, bin, star and read', () {
    test('to the bin and back', () async {
      await serve(plain());
      final undo = await box.move([named(await inbox(), 'First')], MailFolder.bin);
      expect(server.at('INBOX').subjects, ['Second']);
      expect(server.at('Trash').subjects, ['First']);
      expect(mail.remembered([server.account()])!.map((i) => i.subject), ['Second']);
      await box.undo(undo);
      expect(server.at('INBOX').subjects, ['Second', 'First']);
      expect(server.at('Trash').letters, isEmpty);
    });

    test('a server that can not move: copied first, and only that one is removed', () async {
      for (final can in ['UIDPLUS', 'IDLE']) {
        await serve(
          plain(
            can: can,
            inbox: [
              Letter(letter('a', 'First')),
              Letter(letter('m', 'Marked elsewhere'), flags: {r'\Deleted'}),
            ],
          ),
        );
        final undo = await box.move([(await inbox()).single], MailFolder.archive);
        expect(server.at('Archive').subjects, ['First']);
        expect(server.at('INBOX').subjects, contains('Marked elsewhere'), reason: can);
        expect(await inbox(), isEmpty);
        // Without UIDPLUS it is found again by its name.
        await box.undo(undo);
        expect((await inbox()).single.subject, 'First');
      }
    });

    test('an old one that can not be removed after the copy: it did move, and Undo works', () async {
      await serve(plain(can: 'UIDPLUS')..sayNoTo = 'UID EXPUNGE');
      final undo = await box.move([named(await inbox(), 'First')], MailFolder.archive);
      expect(server.at('Archive').subjects, ['First']);
      expect((await inbox()).map((i) => i.subject), ['Second']);
      await box.undo(undo);
      expect((await inbox()).map((i) => i.subject), containsAll(['First', 'Second']));
    });

    test('Undo by name leaves alone what was deleted in the new folder', () async {
      await serve(plain(can: 'IDLE'));
      final undo = await box.move([named(await inbox(), 'First')], MailFolder.archive);
      server.at('Archive').add(Letter(letter('a', 'First', body: 'deleted there'), flags: {r'\Deleted'}));
      await box.undo(undo);
      final back = named(await inbox(), 'First');
      expect(messageText(await mail.open(back)), 'Hi');
    });

    test('a copy that is refused leaves the email where it was', () async {
      await serve(plain(can: 'UIDPLUS')..sayNoTo = 'UID COPY');
      await expectLater(box.move([named(await inbox(), 'First')], MailFolder.bin), throwsA(isA<MailProblem>()));
      expect(await inbox(), hasLength(2));
    });

    test('a line that drops during a move does not move twice', () async {
      await serve(plain(can: 'UIDPLUS'));
      final item = named(await inbox(), 'First');
      server
        ..hangUpOn = 'UID COPY'
        ..doItFirst = true;
      await expectLater(box.move([item], MailFolder.archive), throwsA(isA<MailMaybeMoved>()));
      expect(server.at('Archive').subjects, ['First']);
      expect(server.at('INBOX').subjects, ['First', 'Second'], reason: 'twice is better than gone');
    });

    test('without a bin nothing is deleted', () async {
      await serve(
        FakeMailServer([
          Folder('INBOX', '', [Letter(letter('a', 'First'))]),
        ]),
      );
      await expectLater(
        box.move(await inbox(), MailFolder.bin),
        throwsA(isA<MailProblem>().having((p) => p.text, 'text', contains('Nothing was deleted'))),
      );
      expect(server.at('INBOX').letters.single.flags, isEmpty);
    });

    test('an email that is gone already is not said to be moved, and the others still go', () async {
      await serve(
        plain(
          inbox: [
            for (final n in ['One', 'Two', 'Three']) Letter(letter(n, n)),
          ],
        ),
      );
      final items = await inbox();
      server.at('INBOX').letters.removeWhere((l) => l.subject == 'One');
      await expectLater(
        box.move([named(items, 'One')], MailFolder.bin),
        throwsA(isA<MailProblem>().having((p) => p.text, 'text', contains('isn\'t there any more'))),
      );
      await expectLater(box.mark([named(items, 'One')], starred: true), throwsA(isA<MailProblem>()));
      final undo = await box.move([named(items, 'One'), named(items, 'Two')], MailFolder.bin);
      expect(undo.count, 1);
      expect(server.at('INBOX').subjects, ['Three']);
      expect(server.at('Trash').subjects, ['Two']);
    });

    test('new mail in the meantime changes nothing about which email is meant', () async {
      await serve(plain());
      final first = named(await inbox(), 'First');
      server.at('INBOX')
        ..letters.insert(0, Letter(letter('n', 'New'))..uid = 50)
        ..add(Letter(letter('m', 'Newer')));
      await box.move([first], MailFolder.archive);
      expect(server.at('Archive').subjects, ['First']);
      expect(server.at('INBOX').subjects, ['New', 'Second', 'Newer']);
    });

    test('back to the inbox means the inbox, not a folder that is called the same', () async {
      await serve(
        FakeMailServer([
          Folder('Old/Inbox'),
          Folder('INBOX'),
          Folder('Junk', r'\Junk', [Letter(letter('a', 'Not spam'))]),
        ]),
      );
      final spam = await box.load([server.account()], MailFolder.spam);
      await box.move(spam.items, MailFolder.inbox);
      expect(server.at('INBOX').subjects, ['Not spam']);
      expect(server.at('Old/Inbox').letters, isEmpty);
    });

    test('a folder made after Ember looked is found', () async {
      await serve(
        FakeMailServer([
          Folder('INBOX', '', [Letter(letter('a', 'First'))]),
        ]),
      );
      expect((await box.load([server.account()], MailFolder.bin)).missing, isTrue);
      server.folders.add(Folder('Trash'));
      expect((await box.load([server.account()], MailFolder.bin)).missing, isFalse);
      await box.move(await inbox(), MailFolder.bin);
      expect(server.at('Trash').subjects, ['First']);
    });

    test('Gmail: a deleted conversation comes back with each email under its own labels', () async {
      await serve(
        gmail([
          Letter(letter('a', 'Rent'), thread: 5, labels: {'Work'}),
          Letter(letter('b', 'Re: Rent'), thread: 5),
        ], all: []),
      );
      final undo = await box.move(await inbox(), MailFolder.bin);
      expect(server.at('[Gmail]/Bin').letters, hasLength(2));
      await box.undo(undo);
      expect(server.at('INBOX').subjects.toSet(), {'Rent', 'Re: Rent'});
      expect(server.at('Work').subjects, ['Rent']);
    });

    test('when only some can be put back, that is said', () async {
      await serve(plain(can: 'MOVE'));
      final undo = await box.move(await inbox(), MailFolder.bin);
      server.at('Trash').letters.removeAt(0);
      await expectLater(
        box.undo(undo),
        throwsA(isA<MailProblem>().having((p) => p.title, 'title', contains('Only 1 of 2'))),
      );
      expect(server.at('INBOX').subjects, ['Second']);
    });

    test('numbers from the server are no proof: Undo looks what is still there', () async {
      await serve(plain());
      final undo = await box.move(await inbox(), MailFolder.bin);
      server.at('Trash').letters.removeWhere((l) => l.subject == 'First');
      await expectLater(
        box.undo(undo),
        throwsA(isA<MailProblem>().having((p) => p.title, 'title', contains('Only 1 of 2'))),
      );
      expect(server.at('INBOX').subjects, ['Second']);
      final again = await box.move(await inbox(), MailFolder.bin);
      server.at('Trash').letters.clear();
      await expectLater(
        box.undo(again),
        throwsA(isA<MailProblem>().having((p) => p.title, 'title', contains('Couldn\'t find it'))),
      );
    });

    test('an answered email is marked as such, for every mail app', () async {
      await serve(plain());
      final item = named(await inbox(), 'First');
      await box.answered(item);
      expect(server.at('INBOX').letters.first.flags, {r'\Answered'});
      expect(item.message.isAnswered, isTrue);
      server.sayNoTo = 'UID STORE';
      await box.answered(item);
    });

    test('star and unread, there and back', () async {
      await serve(plain());
      final item = named(await inbox(), 'First');
      await mail.open(item);
      final there = server.at('INBOX').letters.first;
      expect(there.flags, {r'\Seen'});
      await box.mark([item], read: false, starred: true);
      expect(there.flags, {r'\Flagged'});
      expect(item.unread, isTrue);
      expect(item.starred, isTrue);
      await box.mark([item], starred: false);
      expect(there.flags, isEmpty);
    });

    test('opening for the assistant leaves an email unread', () async {
      await serve(plain());
      await mail.open(named(await inbox(), 'First'), markSeen: false);
      expect(server.at('INBOX').letters.first.flags, isEmpty);
      expect(server.said.where((s) => s.contains('STORE') || s.contains(' BODY[')), isEmpty);
    });

    test('Gmail: archiving keeps it in All Mail, and Undo shows it in the inbox again', () async {
      await serve(gmail([Letter(letter('a', 'First'), thread: 5)], all: []));
      final undo = await box.move(await inbox(), MailFolder.archive);
      expect(server.at('[Gmail]/All Mail').subjects, ['First']);
      expect(server.at('INBOX').letters, isEmpty);
      await box.undo(undo);
      expect(server.at('INBOX').subjects, ['First']);
      expect(server.at('[Gmail]/All Mail').subjects, ['First'], reason: 'never taken out of All Mail');
    });

    test('Gmail: deleted from a search, Undo puts it back in the inbox and under its labels', () async {
      await serve(
        gmail(
          [],
          all: [
            Letter(letter('a', 'Rent'), labels: {r'\Inbox', 'Work'}),
          ],
        ),
      );
      final found = await box.search([server.account()], 'rent');
      final undo = await box.move(found.items, MailFolder.bin);
      expect(server.at('[Gmail]/Bin').subjects, ['Rent']);
      await box.undo(undo);
      expect(server.at('INBOX').subjects, ['Rent']);
      expect(server.at('Work').subjects, ['Rent']);
      expect(server.at('[Gmail]/Bin').letters, isEmpty);
    });
  });

  group('search', () {
    test('looks for every word in every folder but the bin, spam and drafts', () async {
      await serve(
        plain()
          ..at('INBOX').add(Letter(letter('c', 'Boat trip', body: 'We sail on Friday')))
          ..at('Projects/Boat').add(Letter(letter('d', 'Sails', body: 'New sail for the boat, friday')))
          ..at('Sent').add(Letter(letter('e', 'Re: Boat', body: 'Not this week')))
          ..at('Trash').add(Letter(letter('f', 'Old boat', body: 'sail friday'))),
      );
      final got = await box.search([server.account()], 'boat FRIDAY');
      expect(got.errors, isEmpty);
      expect(got.items.map((i) => i.subject).toSet(), {'Boat trip', 'Sails'});
      expect(named(got.items, 'Sails').place, 'Boat');
      expect(messageText(await mail.open(named(got.items, 'Sails'))), contains('New sail'));
    });

    test('other alphabets, quotes and line ends stay part of the question', () async {
      final greek = latin1.decode(utf8.encode('Καλημέρα από την Αθήνα'));
      await serve(plain(inbox: [Letter(letter('g', 'Hello', body: greek))]));
      expect((await box.search([server.account()], 'Αθήνα')).items, hasLength(1));
      expect((await box.search([server.account()], 'nothing" LOGOUT "\r\na9 DELETE INBOX')).items, isEmpty);
      expect(server.said.where((s) => s.startsWith('DELETE') || s.startsWith('LOGOUT')), isEmpty);
      expect(server.said.where((s) => s.contains('SEARCH')).last, contains('LOGOUT'));
      expect(searchFor(r'a "b c" d\e'), r'UNDELETED TEXT "a" TEXT "b c" TEXT "d\\e"');
    });

    test('Gmail gets its own kind of question, in All Mail', () async {
      await serve(gmail([Letter(letter('a', 'Rent'))]));
      expect((await box.search([server.account()], 'from:sam "rent"')).errors, isEmpty);
      expect(server.said, contains(r'UID SEARCH X-GM-RAW "from:sam \"rent\""'));
      expect(server.said, contains('SELECT "[Gmail]/All Mail"'));
      expect((await box.search([server.account()], 'rent')).items, hasLength(1));
    });

    test('without a word in it finds nothing, not everything', () async {
      for (final s in [
        plain(),
        gmail([Letter(letter('a', 'Rent'))]),
      ]) {
        await serve(s);
        for (final asked in ['""', '" "', '"', '   ', '" " "']) {
          expect((await box.search([server.account()], asked)).items, isEmpty, reason: asked);
        }
        expect(server.said.where((x) => x.contains('SEARCH')), isEmpty);
      }
    });

    test('without folders in folders, a name that starts like the bin is searched too', () {
      Mailbox folder(String name, String separator, [MailboxFlag? flag]) =>
          Mailbox(encodedName: name, encodedPath: name, flags: [?flag], pathSeparator: separator);
      List<String> searched(String separator) => [
        for (final b in searchable([
          folder('INBOX', separator),
          folder('Bin', separator, MailboxFlag.trash),
          folder('Binoculars', separator),
          folder('Bin/Old', separator),
        ]))
          b.encodedPath,
      ];
      expect(searched(''), ['INBOX', 'Binoculars', 'Bin/Old']);
      expect(searched('/'), ['INBOX', 'Binoculars']);
    });

    test('an email that is in a folder and under a label shows once', () async {
      final note = letter('p', 'Boat plan');
      await serve(
        plain(inbox: [Letter(note)])
          ..folders.addAll([
            Folder('Labels/Boat', '', [Letter(note)]),
            Folder('All Mail', r'\All', [Letter(note)]),
          ]),
      );
      final got = await box.search([server.account()], 'plan');
      expect(got.items.single.folder, MailFolder.inbox);
    });

    test('reading what was found makes the same email in the inbox read as well', () async {
      await serve(gmail([Letter(letter('a', 'Rent'))]));
      final item = (await inbox()).single;
      await mail.open((await box.search([server.account()], 'rent')).items.single);
      expect(item.unread, isFalse);
    });

    test('a server that only knows plain letters says so', () async {
      await serve(plain()..sayNoTo = 'UID SEARCH CHARSET');
      final got = await box.search([server.account()], 'Αθήνα');
      expect(got.errors.single.message, contains('can\'t search for that'));
    });

    test('many results come in pages, newest first', () async {
      await serve(plain(inbox: [for (var i = 0; i < 12; i++) Letter(letter('n$i', 'Bill $i'))]));
      final got = await box.search([server.account()], 'bill', count: 5);
      expect(got.items.map((i) => i.subject).toSet(), {for (var i = 7; i < 12; i++) 'Bill $i'});
      expect(got.older, {1});
      expect((await box.search([server.account()], 'bill', count: 50)).older, isEmpty);
    });
  });

  group('conversations', () {
    String answer(String id, String subject, List<String> to, {String from = 'Sam <sam@example.org>'}) => letter(
      id,
      subject,
      from: from,
      more:
          'In-Reply-To: <${to.last}@example.org>\r\nReferences: ${to.map((t) => '<$t@example.org>').join('\r\n ')}\r\n',
    );

    test('answers join what they answer, also when one in between is missing; the same subject does not', () async {
      await serve(
        plain(
          inbox: [
            Letter(letter('a', 'Question')),
            Letter(letter('x', 'Question', from: 'Kim <kim@example.org>')),
            Letter(answer('c', 'Re: Question', ['a', 'b'])),
          ],
        ),
      );
      final threads = threadsOf(await inbox());
      expect(threads, hasLength(2));
      final long = threads.singleWhere((t) => t.items.length == 2);
      expect(long.subject, 'Question');
      expect(long.unread, isTrue);
    });

    test('my own answer joins from Sent, once', () async {
      await serve(
        plain(inbox: [Letter(letter('a', 'Question'))])
          ..at('Sent').add(Letter(answer('b', 'Re: Question', ['a'], from: 'Alex <alex@example.org>')))
          ..at('Sent').add(Letter(letter('z', 'Something else'))),
      );
      final items = await inbox();
      final rest = await box.rest(items);
      expect(rest.single.subject, 'Re: Question');
      expect(rest.single.folder, MailFolder.sent);
      expect(await box.rest([...items, ...rest]), isEmpty);
    });

    test('an answer still being written is not part of it yet', () async {
      await serve(
        gmail(
          [Letter(letter('a', 'Question'), thread: 5)],
          all: [
            Letter(letter('a', 'Question'), thread: 5),
            Letter(letter('d', 'Re: Question', from: 'Alex <alex@example.org>'), thread: 5, flags: {r'\Draft'}),
          ],
        ),
      );
      expect(await box.rest(await inbox()), isEmpty);
    });

    test('Gmail says itself what belongs together', () async {
      await serve(
        gmail(
          [
            Letter(letter('a', 'Question'), thread: 5),
            Letter(letter('b', 'Another name'), thread: 5),
            Letter(letter('c', 'Alone'), thread: 6),
          ],
          all: [
            Letter(letter('a', 'Question'), thread: 5),
            Letter(letter('mine', 'Re: Question', from: 'Alex <alex@example.org>'), thread: 5),
          ],
        ),
      );
      final threads = threadsOf(await inbox());
      expect(threads.map((t) => t.items.length).toSet(), {1, 2});
      final rest = await box.rest(threads.singleWhere((t) => t.items.length == 2).items);
      expect(rest.map((i) => i.subject), ['Re: Question']);
    });

    test('an answer names the one before and the first, on a line of a sane length', () {
      final h = answerHeaders(
        MimeMessage.parseFromText(answer('last', 'Re: x', [for (var i = 0; i < 80; i++) 'id$i'])),
      )!;
      expect(h.inReplyTo, '<last@example.org>');
      expect(h.references, startsWith('<id0@example.org> '));
      expect(h.references, endsWith('<id79@example.org> <last@example.org>'));
      expect(h.references.length, lessThan(900));
      // Only In-Reply-To to go by.
      final short = answerHeaders(
        MimeMessage.parseFromText(letter('b', 'x', more: 'In-Reply-To: <a@example.org>\r\n')),
      )!;
      expect(short.references, '<a@example.org> <b@example.org>');
      expect(answerHeaders(MimeMessage.parseFromText('Subject: x\r\n\r\nx')), isNull);
    });

    test('thousands of made-up references do not make it slow', () {
      final a = server.account();
      final clock = Stopwatch()..start();
      final items = [
        for (var i = 0; i < 300; i++)
          MailItem(a, MimeMessage.parseFromText(answer('m$i', 'x', [for (var j = 0; j < 400; j++) 'r${i * 50 + j}']))),
      ];
      expect(threadsOf(items), hasLength(1));
      expect(clock.elapsed, lessThan(const Duration(seconds: 6)));
    });
  });

  group('folders', () {
    test('are found by what the server says, or by their name', () async {
      await serve(
        FakeMailServer([
          Folder('INBOX'),
          Folder('INBOX/Verzonden items', '', [Letter(letter('s', 'Mine'))]),
          Folder('INBOX/Archief'),
        ]),
      );
      final sent = await box.load([server.account()], MailFolder.sent);
      expect(sent.items.single.subject, 'Mine');
      expect(sent.items.single.receivers, 'Alex');
      expect((await box.load([server.account()], MailFolder.archive)).missing, isFalse);
      expect((await box.load([server.account()], MailFolder.bin)).missing, isTrue);
    });

    test('in any alphabet: found, moved to and named', () async {
      String wire(String name) => Mailbox.encode(name, '.');
      await serve(
        FakeMailServer([
          Folder('INBOX', '', [Letter(letter('a', 'First'))]),
          Folder(wire('Κάδος')),
          Folder(wire('Отправленные'), '', [Letter(letter('s', 'Mine'))]),
          Folder('${wire('Έργα')}.${wire('Βάρκα & πανί')}', '', [Letter(letter('b', 'Sails'))]),
        ])..separator = '.',
      );
      expect((await box.load([server.account()], MailFolder.sent)).items.single.subject, 'Mine');
      final sails = (await box.search([server.account()], 'sails')).items.single;
      expect(sails.place, 'Βάρκα & πανί');
      final undo = await box.move([sails], MailFolder.bin);
      expect(server.at(wire('Κάδος')).subjects, ['Sails']);
      await box.undo(undo);
      expect(server.folders.last.subjects, ['Sails']);
      expect(MailItem(server.account(), sails.message, path: 'Work/v1.2').place, 'v1.2');
    });

    test('also when the server writes them as they are', () async {
      // What Gmail does. Then "&" is only a sign, not the start of letters.
      String wire(String name) => latin1.decode(utf8.encode(name));
      await serve(
        FakeMailServer([
          Folder('INBOX', '', [Letter(letter('a', 'First'))]),
          Folder(wire('Κάδος')),
          Folder(wire('Έργα/Βάρκα & πανί'), '', [Letter(letter('b', 'Sails'))]),
        ], can: 'MOVE UIDPLUS ENABLE UTF8=ACCEPT'),
      );
      final sails = (await box.search([server.account()], 'sails')).items.single;
      expect(sails.place, 'Βάρκα & πανί');
      final undo = await box.move([sails], MailFolder.bin);
      expect(server.at(wire('Κάδος')).subjects, ['Sails']);
      await box.undo(undo);
      expect(server.folders.last.subjects, ['Sails']);
    });

    test('of a very large folder only the newest are asked for', () async {
      await serve(plain(inbox: [for (var i = 0; i < 5000; i++) Letter(letter('n$i', 'No $i'))]));
      expect(await inbox(), hasLength(30));
      expect(server.said.where((s) => s.contains('FETCH')).single, startsWith('FETCH 4971:5000 '));
    });

    test('older emails are offered as long as there are more', () async {
      await serve(plain(inbox: [for (var i = 0; i < 7; i++) Letter(letter('n$i', 'No $i'))]));
      expect((await box.load([server.account()], MailFolder.inbox, count: 5)).older, {1});
      expect((await box.load([server.account()], MailFolder.inbox, count: 7)).older, isEmpty);
    });
  });

  group('reading', () {
    test('of a large email only the words come, and a file when it is asked for', () async {
      final file = base64.encode(utf8.encode('page one'));
      await serve(
        plain(
          inbox: [
            Letter(
              letter('big', 'Scans', more: 'Content-Type: multipart/mixed; boundary="b"\r\n'),
              size: 30 << 20,
              shape:
                  '(("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "QUOTED-PRINTABLE" 40 1 NIL NIL NIL NIL)'
                  '("APPLICATION" "PDF" ("NAME" "Scan.pdf") NIL NIL "BASE64" 40000000 NIL '
                  '("ATTACHMENT" ("FILENAME" "Scan.pdf")) NIL NIL) "MIXED" ("BOUNDARY" "b") NIL NIL NIL)',
              parts: {'1': 'Here you are, caf=C3=A9', '2': file},
            ),
          ],
        ),
      );
      final item = (await inbox()).single;
      final m = await mail.open(item);
      expect(messageText(m), 'Here you are, café');
      expect(m.decodeSubject(), 'Scans');
      final a = attachmentsOf(m).single;
      expect(a.name, 'Scan.pdf');
      expect(a.size, greaterThan(20 << 20));
      expect(a.bytes, isNull);
      expect(server.said.where((s) => s.contains('PEEK[2]') || s.contains('PEEK[]')), isEmpty);
      await box.fetchFile(item, a.part);
      expect(utf8.decode(a.bytes!), 'page one');
      expect(a.remote, isNull);
    });

    test('text after a picture is not lost, and HTML does not show twice', () {
      String part(String type, String body) => '--b\r\nContent-Type: $type\r\n\r\n$body\r\n';
      final m = MimeMessage.parseFromText(
        'Subject: x\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n'
        '${part('text/plain', 'Before')}${part('image/png; name=a.png', 'x')}${part('text/plain', 'After')}--b--\r\n',
      );
      expect(messageText(m), 'Before\n\nAfter');
      final both = MimeMessage.parseFromText(
        'Subject: x\r\nContent-Type: multipart/alternative; boundary=b\r\n\r\n'
        '${part('text/plain', 'Plain')}${part('text/html', '<p>Fancy</p>')}--b--\r\n',
      );
      expect(messageText(both), 'Plain');
    });

    test('an alphabet nobody knows still shows something', () {
      for (final how in ['x-made-up', 'utf-7']) {
        final m = MimeMessage.parseFromText(
          'Subject: x\r\nContent-Type: text/plain; charset=$how\r\n\r\nplain letters',
        );
        expect(messageText(m), contains('plain letters'), reason: how);
      }
      final bad = MimeMessage.parseFromText(
        'Subject: x\r\nContent-Type: text/plain\r\nContent-Transfer-Encoding: base64\r\n\r\n%%%not base64%%%',
      );
      expect(() => messageText(bad), returnsNormally);
    });

    test('a header made to trip the reader does not hide the email', () async {
      String part(String type, String body) => '--b\r\nContent-Type: $type\r\n\r\n$body\r\n';
      await serve(
        plain(
          inbox: [
            Letter(letter('q', 'One', more: 'Content-Type: text/plain; charset="\r\n', body: 'still here')),
            Letter(
              letter(
                'r',
                'Two',
                more: 'Content-Type: multipart/mixed; boundary=b\r\n',
                body: '${part('text/plain; charset="', 'also here')}--b--',
              ),
            ),
          ],
        ),
      );
      final items = await inbox();
      expect(messageText(await mail.open(named(items, 'One'))), 'still here');
      expect(messageText(await mail.open(named(items, 'Two'))), 'also here');
    });

    test('an email dated in the future is listed by when it came', () async {
      await serve(plain(inbox: [Letter(letter('f', 'Buy now').replaceFirst('01 Dec 2026', '01 Dec 2099'))]));
      expect((await inbox()).single.date.year, 2026);
    });
  });

  test('the assistant can reach nothing that moves, marks or deletes', () {
    for (final f in Directory('lib/apps/ai').listSync(recursive: true).whereType<File>()) {
      final code = f.readAsStringSync();
      for (final word in ['mail_core', 'mail_box', 'mail_folders', 'MailBox.', 'mail_views']) {
        expect(code, isNot(contains(word)), reason: f.path);
      }
    }
    final open = File('lib/apps/mail/mail_service.dart').readAsStringSync();
    expect(open, contains("export 'mail_core.dart' show MailError, MailItem, MailMaybeSent, MailSecret, MailService;"));
    // What MailService itself can do. A new name here needs a thought about who may use it.
    final core = File('lib/apps/mail/mail_core.dart').readAsStringSync();
    final service = core.substring(core.indexOf('class MailService {'), core.indexOf('class _Dead'));
    for (final word in ['uidMove', 'uidCopy', 'expunge', 'Expunge', 'deleted]', 'flagged']) {
      expect(service, isNot(contains(word)));
    }
  });
}
