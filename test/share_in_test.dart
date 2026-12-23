import 'package:drift/drift.dart' show OrderingTerm;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/shell/share_in.dart';

void main() {
  group('what shared text becomes', () {
    test('a browser share uses the page title, and keeps the address under it', () {
      const s = SharedText('https://example.com/recipes/pasta', subject: 'Quick tomato pasta');
      expect(s.title, 'Quick tomato pasta');
      expect(s.details, 'https://example.com/recipes/pasta');
      expect(s.link, 'https://example.com/recipes/pasta');
      expect(s.onlyLink, isTrue);
    });

    test('words with a link: the words are the title, the whole message the details', () {
      const s = SharedText('Look at this flat https://flats.example/123 near campus');
      expect(s.title, 'Look at this flat near campus');
      expect(s.details, 'Look at this flat https://flats.example/123 near campus');
      expect(s.link, 'https://flats.example/123');
      expect(s.onlyLink, isFalse);
    });

    test('a long message is cut to a short first line', () {
      final s = SharedText('${'word ' * 40}\nsecond line');
      expect(s.title.length, lessThanOrEqualTo(80));
      expect(s.title, endsWith('…'));
      expect(s.details, contains('second line'));
    });

    test('a short plain message is only a title', () {
      const s = SharedText('Buy stamps');
      expect(s.title, 'Buy stamps');
      expect(s.details, '');
      expect(s.link, isNull);
    });
  });

  test('note and task are saved with the title and the full text', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    const s = SharedText('Look at this flat https://flats.example/123 near campus');
    final noteId = await saveSharedAsNote(db, s);
    final note = (await db.select(db.notes).get()).singleWhere((n) => n.id == noteId);
    expect(note.title, 'Look at this flat near campus');
    expect(note.body, contains('https://flats.example/123'));
    final taskId = await saveSharedAsTask(db, s);
    final task = (await db.todoById(taskId))!;
    expect(task.title, 'Look at this flat near campus');
    expect(task.details, contains('https://flats.example/123'));
    expect(task.done, isFalse);
  });

  test('in a space: a link keeps its address apart, plain words become a note', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final space = (await db.allSpaces().get()).first;
    await saveSharedInSpace(db, const SharedText('https://example.com/paper', subject: 'A paper'), space.id);
    await saveSharedInSpace(db, const SharedText('Read this https://example.com/b soon'), space.id);
    await saveSharedInSpace(db, const SharedText('Ask about the deadline'), space.id);
    final items = await (db.select(db.spaceItems)..orderBy([(i) => OrderingTerm.asc(i.id)])).get();
    expect(
      [for (final i in items) (i.kind, i.title, i.body, i.url)],
      [
        ('link', 'A paper', '', 'https://example.com/paper'),
        ('link', 'Read this soon', 'Read this https://example.com/b soon', 'https://example.com/b'),
        ('note', 'Ask about the deadline', '', ''),
      ],
    );
  });

  testWidgets('the sheet asks which space and saves it there', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showSharedSheet(context, const SharedText('https://example.com/form', subject: 'Housing form')),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> wait() async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('A space'));
    await wait();
    expect(find.text('Which space?'), findsOneWidget);
    await tester.tap(find.text('University'));
    await wait();
    expect(find.text('Saved in University'), findsOneWidget);
    final item = (await tester.runAsync(() => db.select(db.spaceItems).getSingle()))!;
    expect(item.title, 'Housing form');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });

  test('a shared file is offered with its name, also without any text', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    ShareIn.debugOverrideAndroid = true;
    addTearDown(() => ShareIn.debugOverrideAndroid = null);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      ShareIn.channel,
      (call) async => {
        'text': '',
        'subject': '',
        'files': ['/cache/shared/1/Lecture 3.pdf'],
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(ShareIn.channel, null));
    final got = <SharedText>[];
    ShareIn.start(got.add);
    await Future<void>.delayed(Duration.zero);
    expect(
      (got.single.isFile, got.single.title, got.single.files.single),
      (true, 'Lecture 3.pdf', '/cache/shared/1/Lecture 3.pdf'),
    );
  });

  testWidgets('what Android hands over is offered once, at start and when it arrives later', (tester) async {
    ShareIn.debugOverrideAndroid = true;
    addTearDown(() => ShareIn.debugOverrideAndroid = null);
    final queue = <Map<String, String>?>[
      {'text': 'https://example.com/a', 'subject': 'Page A'},
    ];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(ShareIn.channel, (call) async {
      if (call.method == 'takeShared') return queue.isEmpty ? null : queue.removeAt(0);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(ShareIn.channel, null));

    final got = <SharedText>[];
    ShareIn.start(got.add);
    await tester.pump();
    expect(got.map((s) => s.title), ['Page A']);

    // Shared again while Ember runs: Android pings, Ember takes it.
    queue.add({'text': 'Buy stamps', 'subject': ''});
    final ping = const StandardMethodCodec().encodeMethodCall(const MethodCall('onShare'));
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(ShareIn.channel.name, ping, (_) {});
    await tester.pump();
    expect(got.map((s) => s.title), ['Page A', 'Buy stamps']);

    // A ping with nothing waiting offers nothing.
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(ShareIn.channel.name, ping, (_) {});
    await tester.pump();
    expect(got, hasLength(2));
  });

  testWidgets('the sheet saves a shared link as a task and says so', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showSharedSheet(
                  context,
                  const SharedText('https://example.com/form', subject: 'Fill in the housing form'),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Save to Ember'), findsOneWidget);
    expect(find.text('Fill in the housing form'), findsOneWidget);
    expect(find.text('example.com'), findsOneWidget);

    await tester.tap(find.text('Task'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Saved as a task'), findsOneWidget);
    final tasks = await tester.runAsync(() => db.select(db.todos).get());
    expect(tasks!.single.title, 'Fill in the housing form');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(db.close);
  });
}
