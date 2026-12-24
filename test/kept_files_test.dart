// Files in spaces: kept for good instead of in temporary storage, and opened through Android's own file access.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:hub/apps/research/research_file_sync.dart';
import 'package:hub/apps/spaces/space_page.dart' show askKeepCopy;
import 'package:hub/core/db/database.dart';
import 'package:hub/core/kept_files.dart';
import 'package:hub/core/recently_deleted.dart';
import 'package:hub/shell/share_in.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late AppDatabase db;
  String at(String rel) => '${root.path}${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}';

  setUp(() {
    root = Directory.systemTemp.createTempSync('kept');
    Directory(at('cache')).createSync();
    messenger.setMockMethodCallHandler(
      paths,
      (call) async => call.method == 'getTemporaryDirectory' ? at('cache') : at('support'),
    );
    KeptFiles.debugOverrideAndroid = true;
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    KeptFiles.debugOverrideAndroid = null;
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(KeptFiles.channel, null);
    await db.close();
    root.deleteSync(recursive: true);
  });

  File temporary(String name, [String text = 'content']) => File(at('cache/$name'))..writeAsStringSync(text);

  test('a picked file outlives its temporary copy, under its own name', () async {
    final f = temporary('Lecture 3.pdf');
    final kept = await KeptFiles.keep(f.path, 'Lecture 3.pdf');
    f.deleteSync();
    expect((await KeptFiles.fileOf(kept)).readAsStringSync(), 'content');
    expect((await KeptFiles.fileOf(kept)).path, startsWith(at('support')));
    expect(kept, endsWith('/Lecture 3.pdf'));
    // The same name twice stays two files.
    final again = await KeptFiles.keep(temporary('b', 'other').path, 'Lecture 3.pdf');
    expect((await KeptFiles.fileOf(kept)).readAsStringSync(), 'content');
    expect((await KeptFiles.fileOf(again)).readAsStringSync(), 'other');
  });

  test('a name can not lead out of the folder', () async {
    final kept = await KeptFiles.keep(temporary('x').path, '../../hub.sqlite');
    expect((await KeptFiles.fileOf(kept)).parent.parent.path, at('support/space_files'));
    // Nor can an address another device sends.
    final bad = await KeptFiles.fileOf('ember:~spaces/../../../hub.sqlite');
    expect(bad.path, at('support/space_files/hub.sqlite'));
  });

  test('long names in any alphabet and names Windows keeps for devices still make a file that opens', () async {
    for (final (name, end) in [
      ('${'Διάλεξη ' * 30}.pdf', '.pdf'),
      ('${'講義' * 80}.docx', '.docx'),
      ('${'a' * 300}.txt', '.txt'),
      ('🎓' * 120, ''),
      ('${'b' * 119} ${'c' * 40}', ''),
    ]) {
      final kept = await KeptFiles.keep(temporary('x').path, name);
      final last = kept.split('/').last;
      expect(utf8.encode(last).length, lessThanOrEqualTo(240), reason: name);
      expect(last, endsWith(end));
      expect(last, isNot(endsWith(' ')));
      expect((await KeptFiles.fileOf(kept)).readAsStringSync(), 'content');
    }
    for (final (name, safe) in [
      ('con.pdf', '_con.pdf'),
      ('NUL', '_NUL'),
      ('Lpt1.txt', '_Lpt1.txt'),
      ('contract.pdf', 'contract.pdf'),
    ]) {
      expect(await KeptFiles.keep(temporary('x').path, name), endsWith('/$safe'));
    }
  });

  test('only phones hand out temporary copies', () {
    expect(KeptFiles.picksAreTemporary, isTrue);
    KeptFiles.debugOverrideAndroid = false;
    expect(KeptFiles.picksAreTemporary, isFalse);
  });

  testWidgets('a computer asks whether the file goes along', (t) async {
    bool? answer;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => answer = await askKeepCopy(context, 'Plan.pdf'),
            child: const Text('add'),
          ),
        ),
      ),
    );
    for (final (button, expected) in [('Sync a copy', true), ('Only here', false)]) {
      await t.tap(find.text('add'));
      await t.pumpAndSettle();
      await t.tap(find.text(button));
      await t.pumpAndSettle();
      expect(answer, expected);
    }
  });

  test('files that spaces still have in temporary storage are moved to safety once', () async {
    final space = (await db.allSpaces().get()).first.id;
    Future<void> item(String kind, String url) =>
        db.saveSpaceItem(SpaceItemsCompanion.insert(spaceId: space, kind: kind, title: Value(kind), url: Value(url)));
    final f = temporary('Old scan.pdf');
    await item('file', f.path);
    await item('file', at('cache/already gone.pdf'));
    await item('link', 'https://example.com');
    expect(await KeptFiles.rescue(db), 1);
    f.deleteSync();
    final urls = [for (final i in await db.select(db.spaceItems).get()) i.url];
    expect((await KeptFiles.fileOf(urls[0])).readAsStringSync(), 'content');
    expect(urls.sublist(1), [at('cache/already gone.pdf'), 'https://example.com']);
    expect(await KeptFiles.rescue(db), 0);
  });

  test('opening asks Android with the right type, and says no when the file is not here', () async {
    final calls = <Object?>[];
    messenger.setMockMethodCallHandler(KeptFiles.channel, (call) async {
      calls.add(call.arguments);
      return true;
    });
    final f = temporary('Paper.PDF');
    expect(await KeptFiles.open(f.path), isTrue);
    expect(calls, [
      {'path': f.path, 'mime': 'application/pdf'},
    ]);
    expect(await KeptFiles.open(at('cache/missing.pdf')), isFalse);
    expect(calls, hasLength(1));
  });

  test('a shared file is saved in a space, with the words that came along', () async {
    final space = (await db.allSpaces().get()).first.id;
    final f = temporary('Poster.png');
    await saveSharedInSpace(db, SharedText('For the hallway', files: [f.path]), space);
    f.deleteSync();
    final i = await db.select(db.spaceItems).getSingle();
    expect((i.kind, i.title, i.body), ('file', 'Poster.png', 'For the hallway'));
    expect((await KeptFiles.fileOf(i.url)).readAsStringSync(), 'content');
  });

  test('several files become one item each, and nothing is saved when one can not be copied', () async {
    final space = (await db.allSpaces().get()).first.id;
    final files = [
      for (final n in ['Front.jpg', 'Back.jpg', 'Side.jpg']) temporary(n, n).path,
    ];
    final shared = SharedText('', files: files);
    expect(shared.title, '3 files');
    await saveSharedInSpace(db, shared, space);
    final items = await db.select(db.spaceItems).get();
    expect(items.map((i) => i.title), ['Front.jpg', 'Back.jpg', 'Side.jpg']);
    for (final i in items) {
      expect((await KeptFiles.fileOf(i.url)).readAsStringSync(), i.title);
    }

    File(files.last).deleteSync();
    await expectLater(saveSharedInSpace(db, shared, space), throwsA(isA<FileSystemException>()));
    expect(await db.select(db.spaceItems).get(), hasLength(3));
  });

  test('deleting for good removes the file too, but never one that is still used', () async {
    final space = (await db.allSpaces().get()).first.id;
    Future<(int, File)> add(String name) async {
      final id = await saveSharedInSpace(db, SharedText('', files: [temporary(name).path]), space);
      final item = await (db.select(db.spaceItems)..where((i) => i.id.equals(id))).getSingle();
      return (id, await KeptFiles.fileOf(item.url));
    }

    final (gone, goneFile) = await add('Gone.pdf');
    final (later, laterFile) = await add('Deleted but kept.pdf');
    final (_, usedFile) = await add('Used.pdf');
    final (shared, sharedFile) = await add('Two items.pdf');
    // The person's own document, which Ember only points at.
    final own = temporary('My own.pdf');
    final pointer = await db.saveSpaceItem(
      SpaceItemsCompanion.insert(spaceId: space, kind: 'file', title: const Value('Own'), url: Value(own.path)),
    );
    final twin = (await db.select(db.spaceItems).get()).firstWhere((i) => i.id == shared);
    await db.saveSpaceItem(
      SpaceItemsCompanion.insert(spaceId: space, kind: 'file', title: const Value('Copy'), url: Value(twin.url)),
    );

    for (final id in [gone, shared, pointer]) {
      await db.deleteSpaceItem(id);
    }
    // In Recently deleted they can still come back, so nothing is removed yet.
    expect(goneFile.existsSync(), isTrue);
    await KeptFiles.forgetting(db, db.forgetAllDeleted);
    expect(goneFile.existsSync(), isFalse);
    expect(goneFile.parent.existsSync(), isFalse);
    expect([usedFile, sharedFile, own].map((f) => f.existsSync()), everyElement(isTrue));

    // Only what is past 30 days goes at start-up.
    await db.deleteSpaceItem(later);
    await KeptFiles.forgetting(db, db.forgetOldDeleted);
    expect(laterFile.existsSync(), isTrue);
    await db.customStatement('UPDATE deleted_items SET at = 0');
    await KeptFiles.forgetting(db, db.forgetOldDeleted);
    expect(laterFile.existsSync(), isFalse);
    expect(usedFile.existsSync(), isTrue);
  });

  test('a file shared on the phone reaches the laptop with the row, and is in a full export', () async {
    final space = (await db.allSpaces().get()).first.id;
    await saveSharedInSpace(db, SharedText('', files: [temporary('Plan.pdf').path]), space);
    final url = (await db.select(db.spaceItems).getSingle()).url;

    final laptop = Directory(at('laptop'))..createSync();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      await handleResearchFiles(req, baseDir: laptop);
      await req.response.close();
    });
    Uri endpoint(String path, [Map<String, String>? query]) =>
        Uri(scheme: 'http', host: '127.0.0.1', port: server.port, path: path, queryParameters: query);
    // Widget tests swap in a fake HTTP client that answers 400; this one talks to a real local server.
    final fakeHttp = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = fakeHttp);
    final client = IOClient(HttpClient());
    addTearDown(client.close);
    final sent = await syncResearchFiles(db, endpoint, 'k', client: client);
    expect((sent.uploaded, sent.failed), (1, 0));
    expect((await KeptFiles.fileAt(KeptFiles.relOf(url)!, laptop)).readAsStringSync(), 'content');
    // Not among the research data.
    expect(Directory(at('laptop/research_files')).existsSync(), isFalse);

    // Another phone with the same row gets it from the laptop.
    final other = Directory(at('other'))..createSync();
    final got = await syncResearchFiles(db, endpoint, 'k', client: client, baseDir: other);
    expect((got.downloaded, got.failed), (1, 0));
    expect((await KeptFiles.fileAt(KeptFiles.relOf(url)!, other)).readAsStringSync(), 'content');

    expect((await researchFilesForBackup(db)).keys.single, KeptFiles.relOf(url));
  });
}
