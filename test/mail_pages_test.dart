// The pages of Mail against the small mail server on this computer: what a tap does to the mailbox, what stays on
// screen when something fails, and whether everything fits. Nothing here is a real mailbox.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/mail/mail_core.dart';
import 'package:hub/apps/mail/mail_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/load_banner.dart';
import 'package:hub/core/press.dart';

import '../screenshots/screenshots_test.dart' show loadFonts;
import 'flows_test.dart' as flows;
import 'mail_server_fake.dart';

const phone = (Size(412, 915), false, 1.0);

void main() {
  setUpAll(loadFonts);
  late FakeMailServer server;
  late AppDatabase db;

  FakeMailServer usual() => FakeMailServer([
    Folder('INBOX', '', [
      Letter(letter('a', 'Boat trip', body: 'We sail on Friday')),
      Letter(
        letter(
          'b',
          'Lecture notes of the third week about long bridges',
          from: 'Kim van der Lange-Achternaam <kim@example.org>',
        ).replaceFirst('01 Dec', '02 Dec'),
      ),
      Letter(
        letter(
          'c',
          'Re: Boat trip',
          more: 'In-Reply-To: <a@example.org>\r\nReferences: <a@example.org>\r\n',
          body: 'Bring a coat',
        ).replaceFirst('01 Dec', '03 Dec'),
        flags: {r'\Flagged'},
      ),
    ]),
    Folder('Sent', r'\Sent', [Letter(letter('s', 'My own note', from: 'Alex <alex@example.org>'))]),
    Folder('Archive', r'\Archive'),
    Folder('Trash', r'\Trash'),
    Folder('Drafts', r'\Drafts', [Letter(letter('d', 'Half a thought', from: 'Alex <alex@example.org>'))]),
  ]);

  Future<void> start(
    WidgetTester t, {
    (Size, bool, double) c = phone,
    FakeMailServer? mailbox,
    int accounts = 1,
    Widget Function()? page,
  }) async {
    server = mailbox ?? usual();
    await t.runAsync(server.start);
    MailService.instance.debugClient = server.client;
    addTearDown(() => MailService.instance.debugClient = null);
    db = await flows.pumpPage(t, c, page ?? () => const MailPage(), demo: false);
    for (var i = 0; i < accounts; i++) {
      final a = server.account(email: i == 0 ? 'alex@example.org' : 'alex.with.a.long.name$i@mail.example.org');
      await t.runAsync(() => db.saveMailAccount(a.toCompanion(false).copyWith(id: const Value.absent())));
    }
    await flows.settle(t, 12);
  }

  Future<void> done(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    // The mail library leaves the clocks of its commands running after the answer came.
    await t.pump(const Duration(minutes: 5));
    await flows.done(t, db);
    await t.runAsync(server.stop);
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    // The words of a menu let a tap through to the row under them.
    await t.tap(f, warnIfMissed: false);
    await flows.settle(t, 10);
  }

  Future<void> choose(WidgetTester t, String subject, String act) async {
    await t.longPress(find.text(subject));
    await flows.settle(t);
    await tap(t, find.text(act));
  }

  testWidgets('Delete moves exactly that email to the bin, and Undo brings it back', (t) async {
    await start(t);
    final notes = find.textContaining('Lecture notes');
    // New mail came since the list was loaded.
    server.at('INBOX').letters.insert(0, Letter(letter('n', 'New'))..uid = 90);
    await t.longPress(notes);
    await flows.settle(t);
    await tap(t, find.text('Delete'));
    expect(notes, findsNothing);
    expect(find.text('Moved to the bin'), findsOneWidget);
    expect(server.at('Trash').subjects.single, startsWith('Lecture notes'));
    expect(server.at('INBOX').subjects, ['New', 'Boat trip', 'Re: Boat trip']);
    await tap(t, find.text('Undo'));
    expect(notes, findsOneWidget);
    expect(server.at('Trash').letters, isEmpty);
    await done(t);
  });

  testWidgets('Undo after Search was closed shows the email in the list again', (t) async {
    await start(t);
    await tap(t, find.byTooltip('Search mail'));
    await t.enterText(find.byType(TextField), 'bridges');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await flows.settle(t, 12);
    final notes = find.textContaining('Lecture notes');
    await t.longPress(notes.last);
    await flows.settle(t);
    await tap(t, find.text('Delete'));
    expect(server.at('Trash').letters, hasLength(1));
    Navigator.of(t.element(find.byType(TextField))).pop();
    await flows.settle(t, 12);
    expect(notes, findsNothing);
    await tap(t, find.text('Undo'));
    await flows.settle(t, 12);
    expect(server.at('Trash').letters, isEmpty);
    expect(notes, findsOneWidget);
    await done(t);
  });

  testWidgets('what the server refuses is said, and the email is back in the list', (t) async {
    await start(t);
    server.sayNoTo = 'UID MOVE';
    await choose(t, 'Boat trip', 'Archive');
    expect(find.textContaining('Not done'), findsOneWidget);
    expect(find.text('Boat trip'), findsOneWidget);
    expect(server.at('INBOX').letters, hasLength(3));
    await done(t);
  });

  testWidgets('a move that broke off halfway says so and shows how it is now', (t) async {
    await start(t);
    server
      ..hangUpOn = 'UID MOVE'
      ..doItFirst = true;
    await choose(t, 'Boat trip', 'Archive');
    expect(find.textContaining('dropped halfway'), findsOneWidget);
    expect(find.textContaining('Not done'), findsNothing);
    expect(find.text('Boat trip'), findsNothing);
    expect(server.at('Archive').letters, hasLength(2));
    await done(t);
  });

  testWidgets('a conversation is one row, opens whole, and is archived whole', (t) async {
    await start(t);
    expect(find.text('Re: Boat trip'), findsNothing);
    await tap(t, find.text('Boat trip'));
    expect(find.textContaining('Bring a coat'), findsOneWidget);
    expect(find.textContaining('We sail on Friday'), findsOneWidget);
    await tap(t, find.byTooltip('Archive'));
    expect(find.text('Archived 2 emails'), findsOneWidget);
    expect(server.at('Archive').subjects.toSet(), {'Boat trip', 'Re: Boat trip'});
    expect(server.at('INBOX').letters, hasLength(1));
    await done(t);
  });

  testWidgets('when it can not be updated the list stays, with how old it is', (t) async {
    await start(t);
    server
      ..refuse = '[UNAVAILABLE] try again later'
      ..hangUp();
    await t.fling(find.text('Boat trip'), const Offset(0, 400), 1000);
    await flows.settle(t, 12);
    expect(find.byType(StaleBanner), findsOneWidget);
    expect(find.textContaining("Couldn't update your mail"), findsOneWidget);
    expect(find.text('Boat trip'), findsOneWidget);
    // Opened again: still there at once.
    await t.pumpWidget(const SizedBox());
    expect(MailService.instance.remembered([server.account()]), hasLength(3));
    server.refuse = null;
    await done(t);
  });

  testWidgets('no line stays open for a page nobody sees', (t) async {
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    await start(
      t,
      page: () => ValueListenableBuilder(
        valueListenable: shown,
        builder: (_, on, child) => TickerMode(enabled: on, child: child!),
        child: const MailPage(),
      ),
    );
    expect(server.open, 1);
    // Another tab.
    shown.value = false;
    await flows.settle(t);
    expect(server.open, 0);
    shown.value = true;
    await flows.settle(t);
    // An opened email is still Mail.
    await tap(t, find.text('Boat trip'));
    await flows.settle(t, 8);
    expect(server.open, 1);
    // Ember in the background.
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await flows.settle(t);
    expect(server.open, 0);
    final made = server.connections;
    await flows.settle(t, 8);
    expect(server.connections, made);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await flows.settle(t);
    await done(t);
  });

  testWidgets('an answer goes out once and marks what it answers', (t) async {
    await start(t);
    await tap(t, find.textContaining('Lecture notes'));
    await tap(t, find.byTooltip('Reply'));
    await tap(t, find.text('Send'));
    await flows.settle(t, 12);
    expect(server.mailed, hasLength(1));
    expect(server.at('INBOX').letters[1].flags, contains(r'\Answered'));
    await done(t);
  });

  testWidgets('a second tap before the first is done changes nothing, and Undo stays', (t) async {
    await start(t);
    server.at('Trash').add(Letter(letter('t', 'Thrown away')));
    await tap(t, find.byTooltip('Folders'));
    await tap(t, find.text('Bin'));
    server.slow = const Duration(milliseconds: 1500);
    await choose(t, 'Thrown away', 'Move to inbox');
    expect(find.text('Moved to the inbox'), findsNothing);
    await choose(t, 'Thrown away', 'Move to inbox');
    server.slow = Duration.zero;
    await flows.settle(t, 60);
    expect(find.textContaining('Not done'), findsNothing);
    expect(find.text('Moved to the inbox'), findsOneWidget);
    expect(server.said.where((s) => s.startsWith('UID MOVE')), hasLength(1));
    await tap(t, find.text('Undo'));
    expect(server.at('Trash').subjects, ['Thrown away']);
    await done(t);
  });

  testWidgets('mail of a removed account is not shown for the next one', (t) async {
    await start(t);
    expect(find.text('Boat trip'), findsOneWidget);
    final old = (await t.runAsync(() => db.select(db.mailboxAccounts).get()))!.single;
    await t.runAsync(() => db.deleteMailAccount(old.id));
    await flows.settle(t);
    expect(find.text('No mail accounts'), findsOneWidget);
    server.slow = const Duration(seconds: 3);
    final next = server.account(email: 'other@example.org').toCompanion(false);
    await t.runAsync(() => db.saveMailAccount(next.copyWith(id: Value(old.id + 1))));
    for (var i = 0; i < 6; i++) {
      await flows.settle(t, 1);
      expect(find.text('No mail accounts'), i < 2 ? anything : findsNothing);
      expect(find.text('Boat trip'), findsNothing);
    }
    await done(t);
  });

  testWidgets('nothing in Mail deletes for good', (t) async {
    await start(t);
    server.at('Trash').add(Letter(letter('t', 'Thrown away')));
    await tap(t, find.byTooltip('Folders'));
    await tap(t, find.text('Bin'));
    await t.longPress(find.text('Thrown away'));
    await flows.settle(t);
    expect(find.text('Delete'), findsNothing);
    await tap(t, find.text('Move to inbox'));
    expect(server.at('INBOX').subjects, contains('Thrown away'));
    expect(server.said.where((s) => s.contains('EXPUNGE') || s.contains(r'\Deleted')), isEmpty);
    await done(t);
  });

  for (final dark in [false, true]) {
    testWidgets('every page fits a small phone with double text, ${dark ? 'dark' : 'light'}', (t) async {
      await start(t, c: (const Size(320, 568), dark, 2.0), accounts: 2);
      await flows.scrollThrough(t);
      expect(Theme.of(t.element(find.byType(MailPage))).brightness, dark ? Brightness.dark : Brightness.light);
      // What can be done with one.
      await t.longPress(find.text('Boat trip').first);
      await flows.settle(t);
      expect(find.text('Archive'), findsOneWidget);
      await flows.scrollThrough(t);
      await t.tapAt(const Offset(160, 10));
      await flows.settle(t);
      // A conversation.
      await tap(t, find.text('Boat trip').first);
      await flows.scrollThrough(t);
      await tap(t, find.byTooltip('More'));
      await t.tapAt(const Offset(5, 560));
      await flows.settle(t);
      await t.pageBack();
      await flows.settle(t);
      // The folders.
      for (final f in ['Sent', 'Drafts', 'Bin', 'Spam', 'Inbox']) {
        await tap(t, find.byTooltip('Folders'));
        await t.ensureVisible(find.text(f).last);
        await tap(t, find.text(f).last);
        expect(find.widgetWithText(HubBar, f == 'Inbox' ? 'Mail' : f), findsOneWidget);
        await flows.scrollThrough(t);
      }
      // Search, with and without an answer.
      await tap(t, find.byTooltip('Search mail'));
      await t.enterText(find.byType(TextField), 'boat');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await flows.settle(t, 14);
      expect(find.text('Boat trip'), findsWidgets);
      await flows.scrollThrough(t);
      await t.enterText(find.byType(TextField), 'nowhere');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await flows.settle(t, 14);
      expect(find.text('Nothing found'), findsOneWidget);
      await flows.scrollThrough(t);
      await t.pageBack();
      await flows.settle(t);
      // Without a connection.
      server
        ..refuse = '[UNAVAILABLE] try again later'
        ..hangUp();
      await tap(t, find.byTooltip('Folders'));
      await tap(t, find.text('Archive').last);
      await flows.scrollThrough(t);
      server.refuse = null;
      await done(t);
    });
  }
}
