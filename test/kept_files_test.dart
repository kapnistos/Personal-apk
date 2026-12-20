// Files in spaces: kept for good instead of in temporary storage, and opened through Android's own file access.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/kept_files.dart';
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
    final kept = await KeptFiles.keepPicked(f.path, 'Lecture 3.pdf');
    f.deleteSync();
    expect(File(kept).readAsStringSync(), 'content');
    expect(File(kept).uri.pathSegments.last, 'Lecture 3.pdf');
    expect(kept, startsWith(at('support')));
    // The same name twice stays two files.
    final again = await KeptFiles.keepPicked(temporary('b', 'other').path, 'Lecture 3.pdf');
    expect(File(kept).readAsStringSync(), 'content');
    expect(File(again).readAsStringSync(), 'other');
  });

  test('a name can not lead out of the folder', () async {
    final kept = await KeptFiles.keep(temporary('x').path, '../../hub.sqlite');
    expect(File(kept).parent.parent.path, at('support/space_files'));
  });

  test('on a computer the file stays where it is', () async {
    KeptFiles.debugOverrideAndroid = false;
    final f = temporary('Report.docx');
    expect(await KeptFiles.keepPicked(f.path, 'Report.docx'), f.path);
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
    expect(File(urls[0]).readAsStringSync(), 'content');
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
    await saveSharedInSpace(db, SharedText('For the hallway', file: f.path, fileName: 'Poster.png'), space);
    f.deleteSync();
    final i = await db.select(db.spaceItems).getSingle();
    expect((i.kind, i.title, i.body), ('file', 'Poster.png', 'For the hallway'));
    expect(File(i.url).readAsStringSync(), 'content');
  });
}
