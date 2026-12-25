// What Ember leaves for later as it starts: looking through every transaction, and its own pages when only the talk panel
// opens over another app. Later may never mean a wrong figure, or a tap that does nothing.
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart'; // ignore: depend_on_referenced_packages
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/talk_over.dart';
import 'package:hub/apps/wallet/wallet_model.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/own_transfers.dart';
import 'package:hub/core/finance/your_share.dart';
import 'package:hub/core/launch_actions.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/startup.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/shell.dart';

import 'ai_tools_test.dart' show pumpSeeded, settle;
import 'perf_data.dart';

void main() {
  group('looking through every transaction', () {
    late AppDatabase db;
    late OwnTransferWatcher watcher;
    late List<Entry> february;
    var changes = 0;

    setUp(() async {
      changes = 0;
      db = AppDatabase(NativeDatabase.memory());
      await refreshOwnTransfers(db); // What an earlier test found is forgotten.
      watcher = OwnTransferWatcher(db, () => changes++);
      // €500 to another own account over the end of a month: February alone cannot tell that it is no income.
      Future<void> add(String kind, String account, DateTime date) => db.customStatement(
        "INSERT INTO entries (kind, category, amount_cents, date, account) VALUES (?, 'Other', 50000, ?, ?)",
        [kind, date.millisecondsSinceEpoch ~/ 1000, account],
      );
      await add('expense', 'ABN AMRO', DateTime(2026, 1, 31, 12));
      await add('income', 'Revolut', DateTime(2026, 2, 1, 12));
      february = await db.entriesFrom(DateTime(2026, 2));
    });
    tearDown(() async {
      await watcher.stop();
      await db.close();
    });

    test('waits until a total is worked out, then starts at once and corrects it', () async {
      final before = ownTransfersRevision;
      watcher.whenAsked();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(ownTransfersRevision, before);
      MonthSummary(february);
      await ownTransfersReady();
      expect(ownTransfersRevision, before + 1);
      expect(changes, 1);
      expect(MonthSummary(february).income, 0);
      expect(totalsAsked, isNull);
    });

    test('what is kept or sent waits for it, so its first figure is right', () async {
      watcher.whenAsked();
      await ownTransfersReady();
      expect(MonthSummary(february).income, 0);
    });

    test('asked for twice it looks once, and a new transaction is still noticed', () async {
      final before = ownTransfersRevision;
      watcher.whenAsked();
      countedCents(february.single);
      watcher.start();
      await ownTransfersReady();
      expect(ownTransfersRevision, before + 1);
      await (db.update(
        db.entries,
      )..where((e) => e.id.equals(february.single.id))).write(const EntriesCompanion(note: Value('changed')));
      await Future<void>.delayed(OwnTransferWatcher.settle + const Duration(milliseconds: 200));
      expect(ownTransfersRevision, before + 2);
    });

    test('without a watcher there is nothing to wait for', () => ownTransfersReady());

    test('reading in parts finds the same transfers as reading everything at once', () async {
      await seedLots(db, entries: 3500, todos: 0, events: 0, notes: 0);
      await refreshOwnTransfers(db);
      final all = await db.select(db.entries).get();
      final hints = await loadTransferHints(db);
      final expected = findOwnTransfers(all, hints: hints);
      expect(expected, isNotEmpty);
      expect({
        for (final e in all)
          if (isOwnTransfer(e)) e.id,
      }, expected);
    });
  });

  group('started for the talk panel over another app', () {
    final inPanel = find.byWidgetPredicate((w) => w is AiChatPage && w.talk);
    setUp(() => talkOver.value = true);
    tearDown(() => talkOver.value = false);

    void quiet(WidgetTester t) => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('app.hub.personal/quick'),
      (_) async => null,
    );

    testWidgets('only the chat is made; Ember opened after that is all there, and stays', (t) async {
      quiet(t);
      await pumpSeeded(t, (_) {}, (db, settings) async {
        await settle(t);
        expect(inPanel, findsOneWidget);
        expect(find.byType(Shell, skipOffstage: false), findsNothing);
        talkOver.value = false;
        // A notification tapped at that moment waits for the page it opens on.
        var ready = false;
        pagesReady().then((_) => ready = navigatorKey.currentState != null);
        await settle(t);
        expect(ready, isTrue);
        expect(find.byType(Shell), findsOneWidget);
        expect(inPanel, findsNothing);
        final shell = t.state(find.byType(Shell));
        talkOver.value = true;
        await settle(t);
        expect(inPanel, findsOneWidget);
        expect(t.state(find.byType(Shell, skipOffstage: false)), same(shell));
      });
    });

    test('the rest of the start waits for Ember to be opened, but not for long', () {
      fakeAsync((async) {
        final over = ValueNotifier(true);
        var opened = false, waited = false;
        untilOpened(over).then((_) => opened = true);
        async.elapse(const Duration(milliseconds: 100));
        expect(opened, isFalse);
        over.value = false;
        async.flushMicrotasks();
        expect(opened, isTrue);
        over.value = true;
        untilOpened(over).then((_) => waited = true);
        async.elapse(startupGrace);
        expect(waited, isTrue);
        over.value = false;
        async.elapse(startupGrace);
      });
    });
  });
}
