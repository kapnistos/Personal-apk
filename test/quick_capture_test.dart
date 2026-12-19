// Quick capture: the long-press shortcuts on the Ember icon (New task, New note, Add expense) and the "Add task"
// Quick Settings tile. The router takes them on a cold start and while running, waits behind the app lock, and
// each one opens the right editor.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/notes/notes_page.dart' show NoteEditor;
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/launch_actions.dart';
import 'package:hub/core/lock/app_lock.dart';
import 'package:hub/shell/quick_capture.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

class _FakeSource implements LaunchActionSource {
  _FakeSource([this.first]);
  final LaunchAction? first;
  final ctl = StreamController<LaunchAction>.broadcast();
  @override
  Future<LaunchAction?> initial() async => first;
  @override
  Stream<LaunchAction> get incoming => ctl.stream;
}

class _NoDevice implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> confirm(String reason, {bool biometricOnly = true}) async => false;
}

AppLock _lock() => AppLock(store: MemoryLockStore(), device: _NoDevice());

Future<void> _tick() => Future<void>.delayed(const Duration(milliseconds: 10));

void main() {
  group('the launch action router', () {
    test('reads the names the Android side sends', () {
      expect(LaunchAction.fromId('task'), LaunchAction.newTask);
      expect(LaunchAction.fromId('note'), LaunchAction.newNote);
      expect(LaunchAction.fromId('expense'), LaunchAction.addExpense);
      expect(LaunchAction.fromId('other'), isNull);
      expect(LaunchAction.fromId(null), isNull);
    });

    test('an action that started the app opens; later ones while running too', () async {
      final opened = <LaunchAction>[];
      final source = _FakeSource(LaunchAction.newTask);
      final router = LaunchActions(source: source, lock: _lock(), open: (a) async => opened.add(a));
      await router.start();
      expect(opened, [LaunchAction.newTask]);
      source.ctl
        ..add(LaunchAction.newNote)
        ..add(LaunchAction.addExpense);
      await _tick();
      expect(opened, [LaunchAction.newTask, LaunchAction.newNote, LaunchAction.addExpense]);
      await router.dispose();
    });

    test('opened normally, nothing opens', () async {
      final opened = <LaunchAction>[];
      final router = LaunchActions(source: _FakeSource(), lock: _lock(), open: (a) async => opened.add(a));
      await router.start();
      expect(opened, isEmpty);
      await router.dispose();
    });

    test('with the app locked, a cold-start action waits until it is unlocked', () async {
      final lock = _lock();
      await lock.setPin('1234');
      lock.lockNow();
      final opened = <LaunchAction>[];
      final router = LaunchActions(
        source: _FakeSource(LaunchAction.addExpense),
        lock: lock,
        open: (a) async => opened.add(a),
      );
      unawaited(router.start());
      await _tick();
      expect(opened, isEmpty);
      expect(lock.tryPin('1234'), isTrue);
      await _tick();
      expect(opened, [LaunchAction.addExpense]);
      await router.dispose();
    });

    test('with the app locked, one that comes while running waits too', () async {
      final lock = _lock();
      await lock.setPin('1234');
      final source = _FakeSource();
      final opened = <LaunchAction>[];
      final router = LaunchActions(source: source, lock: lock, open: (a) async => opened.add(a));
      await router.start();
      lock.lockNow();
      source.ctl.add(LaunchAction.newNote);
      await _tick();
      expect(opened, isEmpty);
      expect(lock.tryPin('1234'), isTrue);
      await _tick();
      expect(opened, [LaunchAction.newNote]);
      await router.dispose();
    });

    test('Windows and iPhone have no shortcuts yet', () async {
      const none = NoLaunchActionSource();
      expect(await none.initial(), isNull);
      expect(await none.incoming.isEmpty, isTrue);
    });
  });

  group('each action opens the right editor', () {
    /// The app as it starts, with [router] fed by [source] opening actions over the first page.
    Future<(AppDatabase, _FakeSource)> start(WidgetTester t, {LaunchAction? first, AppLock? lock}) async {
      final source = _FakeSource(first);
      late BuildContext page;
      final db = await pumpPage(
        t,
        _phone,
        () => Builder(
          builder: (context) {
            page = context;
            return const Scaffold(body: Center(child: Text('Home')));
          },
        ),
        demo: false,
      );
      final router = LaunchActions(source: source, lock: lock ?? _lock(), open: (a) => openLaunchAction(page, a));
      addTearDown(router.dispose);
      unawaited(router.start());
      await settle(t);
      return (db, source);
    }

    testWidgets('New task (cold start, as from the tile): "Dentist friday 10:00" is read like quick add', (t) async {
      final (db, _) = await start(t, first: LaunchAction.newTask);
      expect(find.text('New task'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'Dentist friday 10:00');
      await t.pump();
      expect(find.text('10:00'), findsOneWidget, reason: 'the time it understood is shown while typing');
      await t.tap(find.byTooltip('Add'));
      await settle(t);
      final todo = (await t.runAsync(() => db.select(db.todos).getSingle()))!;
      expect(todo.title, 'Dentist');
      expect(todo.due!.weekday, DateTime.friday);
      expect((todo.remindAt!.hour, todo.remindAt!.minute), (10, 0));
      expect(find.text('New task'), findsNothing);
      expect(find.textContaining('Added "Dentist", ${friendlyDay(todo.due!).toLowerCase()}'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('New task swiped away adds nothing', (t) async {
      final (db, _) = await start(t, first: LaunchAction.newTask);
      await t.tapAt(const Offset(200, 40));
      await settle(t);
      expect(find.text('New task'), findsNothing);
      expect(await t.runAsync(() => db.select(db.todos).get()), isEmpty);
      await done(t, db);
    });

    testWidgets('New note (while running) opens an empty note', (t) async {
      final (db, source) = await start(t);
      expect(find.byType(NoteEditor), findsNothing);
      source.ctl.add(LaunchAction.newNote);
      await settle(t);
      expect(find.byType(NoteEditor), findsOneWidget);
      await done(t, db);
    });

    testWidgets('Add expense (while running) opens the add-entry sheet', (t) async {
      final (db, source) = await start(t);
      source.ctl.add(LaunchAction.addExpense);
      await settle(t);
      expect(find.text('Note (shop, who, what)'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Add'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('behind the app lock nothing opens until it is unlocked', (t) async {
      final lock = _lock();
      await t.runAsync(() => lock.setPin('1234'));
      lock.lockNow();
      final (db, _) = await start(t, first: LaunchAction.newTask, lock: lock);
      expect(find.text('New task'), findsNothing);
      expect(lock.tryPin('1234'), isTrue);
      await settle(t);
      expect(find.text('New task'), findsOneWidget);
      await done(t, db);
    });
  });
}
