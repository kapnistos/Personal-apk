// Sharing text or a link into Ember from another app (the Android share sheet): reading what was shared, the
// "Save to Ember as…" sheet saving each kind of item, and shares waiting behind the app lock.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/lock/app_lock.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/share/share_intake.dart';
import 'package:hub/core/share/shared_text.dart';
import 'package:hub/shell/share_sheet.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

class _FakeSource implements ShareSource {
  _FakeSource([this.first]);
  final SharePayload? first;
  final ctl = StreamController<SharePayload>.broadcast();
  @override
  Future<SharePayload?> initial() async => first;
  @override
  Stream<SharePayload> get incoming => ctl.stream;
}

class _NoDevice implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> confirm(String reason, {bool biometricOnly = true}) async => false;
}

AppLock _lock() => AppLock(store: MemoryLockStore(), device: _NoDevice());

void main() {
  group('reading what was shared', () {
    test('plain text: the first line is the title, the rest the body', () {
      expect(
        parseShared('Buy a birthday present\nSomething for the garden'),
        const SharedText(title: 'Buy a birthday present', body: 'Something for the garden'),
      );
      expect(parseShared('  Call the dentist  '), const SharedText(title: 'Call the dentist'));
      expect(parseShared('one\r\n\r\ntwo\r\nthree').body, 'two\nthree');
    });

    test('a browser link with the page title as subject keeps the title and the link', () {
      final s = parseShared('https://example.com/recipes/rice', subject: 'Perfect rice every time');
      expect(s.title, 'Perfect rice every time');
      expect(s.url, 'https://example.com/recipes/rice');
      expect(s.body, '');
      expect(s.isLink, isTrue);
      expect(s.details, 'https://example.com/recipes/rice');
    });

    test('a link after a title takes the title from the text', () {
      expect(
        parseShared('Ten easy dinners - https://example.com/dinners?x=1'),
        const SharedText(title: 'Ten easy dinners', url: 'https://example.com/dinners?x=1'),
      );
      expect(
        parseShared('Look at this: https://example.com/a.'),
        const SharedText(title: 'Look at this', url: 'https://example.com/a'),
      );
      final two = parseShared('A talk worth watching\nhttps://video.example/watch?v=abc\nFrom Alex');
      expect(two.title, 'A talk worth watching');
      expect(two.body, 'From Alex');
      expect(two.details, 'From Alex\n\nhttps://video.example/watch?v=abc');
    });

    test('a bracket around a link is not part of it; one inside it is', () {
      expect(parseShared('(see https://example.com/x)'), const SharedText(title: 'see', url: 'https://example.com/x'));
      expect(parseShared('https://en.example.org/wiki/Rice_(food)').url, 'https://en.example.org/wiki/Rice_(food)');
    });

    test('a bare link gets a name from its path, or its site', () {
      expect(parseShared('https://www.example.com/blog/how-to-cook-rice.html').title, 'How to cook rice');
      expect(parseShared('https://www.example.com/p/12345').title, 'example.com');
      expect(parseShared('http://example.com').title, 'example.com');
    });

    test('a long first line is shortened for the title and kept whole in the body', () {
      final long = List.filled(30, 'word').join(' ');
      final s = parseShared(long);
      expect(s.title.length, lessThanOrEqualTo(maxSharedTitle + 1));
      expect(s.title, endsWith('…'));
      expect(s.body, long);
    });
  });

  group('the share intake', () {
    test('a share that started the app opens the sheet; later ones too', () async {
      final opened = <SharedText>[];
      final source = _FakeSource(const SharePayload('Pick up parcel'));
      final intake = ShareIntake(source: source, lock: _lock(), open: (s) async => opened.add(s));
      await intake.start();
      expect(opened.map((s) => s.title), ['Pick up parcel']);
      source.ctl.add(const SharePayload('https://example.com/x', subject: 'A page'));
      await Future<void>.delayed(Duration.zero);
      expect(opened.map((s) => s.title), ['Pick up parcel', 'A page']);
      source.ctl.add(const SharePayload('   '));
      await Future<void>.delayed(Duration.zero);
      expect(opened, hasLength(2), reason: 'empty text is ignored');
      await intake.dispose();
    });

    test('with the app locked, a share waits until it is unlocked', () async {
      final lock = _lock();
      await lock.setPin('1234');
      lock.lockNow();
      expect(lock.locked, isTrue);
      final opened = <SharedText>[];
      final intake = ShareIntake(
        source: _FakeSource(const SharePayload('Secret plan')),
        lock: lock,
        open: (s) async => opened.add(s),
      );
      unawaited(intake.start());
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(opened, isEmpty);
      expect(lock.tryPin('1234'), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(opened.single.title, 'Secret plan');
      await intake.dispose();
    });

    test('Windows and iPhone take nothing in', () async {
      const none = NoShareSource();
      expect(await none.initial(), isNull);
      expect(await none.incoming.isEmpty, isTrue);
    });
  });

  group('Save to Ember as…', () {
    const link = SharedText(title: 'Ten easy dinners', url: 'https://example.com/dinners');

    Future<AppDatabase> open(WidgetTester t, SharedText shared, {bool withSpace = false, bool noSpaces = false}) async {
      late AppDatabase db;
      db = await pumpPage(
        t,
        _phone,
        () => Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showSaveShared(context, db, context.settings, shared),
                child: const Text('open'),
              ),
            ),
          ),
        ),
        demo: false,
      );
      if (noSpaces) await t.runAsync(() => db.customStatement('DELETE FROM spaces'));
      if (withSpace) {
        await t.runAsync(() => db.saveSpace(SpacesCompanion.insert(name: 'Gym', color: 0xFF1F9D6B)));
      }
      await t.tap(find.text('open'));
      await settle(t);
      expect(find.text('Save to Ember as…'), findsOneWidget);
      return db;
    }

    testWidgets('as a note: title and link kept', (t) async {
      final db = await open(t, link);
      expect(find.text('https://example.com/dinners'), findsOneWidget);
      await t.tap(find.text('Note'));
      await settle(t);
      final note = (await t.runAsync(() => db.select(db.notes).getSingle()))!;
      expect(note.title, 'Ten easy dinners');
      expect(note.body, 'https://example.com/dinners');
      expect(find.text('Saved to Notes'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('as a task, with an edited title', (t) async {
      final db = await open(t, link);
      await t.enterText(find.widgetWithText(TextField, 'Ten easy dinners'), 'Pick a dinner');
      await t.pump();
      await t.tap(find.text('Task'));
      await settle(t);
      final todo = (await t.runAsync(() => db.select(db.todos).getSingle()))!;
      expect(todo.title, 'Pick a dinner');
      expect(todo.details, 'https://example.com/dinners');
      await done(t, db);
    });

    testWidgets('as a shopping item, sorted like one typed in', (t) async {
      final db = await open(t, const SharedText(title: 'Toothpaste'));
      await t.tap(find.text('Shopping item'));
      await settle(t);
      final item = (await t.runAsync(() => db.select(db.shoppingItems).getSingle()))!;
      expect(item.name, 'Toothpaste');
      expect(item.category, isNotEmpty);
      expect(find.text('Added to Shopping'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('as a space item: pick the space; a link stays a link', (t) async {
      final db = await open(t, link, withSpace: true);
      await t.tap(find.text('Space item'));
      await settle(t);
      expect(find.text('Save to which space?'), findsOneWidget);
      await t.tap(find.text('Gym'));
      await settle(t);
      final item = (await t.runAsync(() => db.select(db.spaceItems).getSingle()))!;
      expect(item.kind, 'link');
      expect(item.title, 'Ten easy dinners');
      expect(item.url, 'https://example.com/dinners');
      expect(find.text('Saved to Gym'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('plain text into a space is a note; no spaces means no space option', (t) async {
      var db = await open(t, const SharedText(title: 'Squats', body: '3 sets'), noSpaces: true);
      expect(find.text('Space item'), findsNothing);
      await done(t, db);

      db = await open(t, const SharedText(title: 'Squats', body: '3 sets'), withSpace: true);
      await t.tap(find.text('Space item'));
      await settle(t);
      await t.tap(find.text('Gym'));
      await settle(t);
      final item = (await t.runAsync(() => db.select(db.spaceItems).getSingle()))!;
      expect((item.kind, item.title, item.body, item.url), ('note', 'Squats', '3 sets', ''));
      await done(t, db);
    });

    testWidgets('swiped away, nothing is saved', (t) async {
      final db = await open(t, link);
      await t.tapAt(const Offset(200, 40));
      await settle(t);
      expect(find.text('Save to Ember as…'), findsNothing);
      expect(await t.runAsync(() => db.select(db.notes).get()), isEmpty);
      expect(await t.runAsync(() => db.select(db.todos).get()), isEmpty);
      await done(t, db);
    });
  });
}
