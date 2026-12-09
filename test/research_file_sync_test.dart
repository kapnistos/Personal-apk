import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/research/research_file_sync.dart';
import 'package:hub/apps/research/research_store.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/db/database.dart';

/// Made-up files only.
void main() {
  late Directory phoneDir, laptopDir, pcDir;
  late HttpServer server;
  late AppDatabase phone, pc;

  Uri Function(String, [Map<String, String>?]) endpointFor(HttpServer s) =>
      (path, [query]) => Uri(scheme: 'http', host: '127.0.0.1', port: s.port, path: path, queryParameters: query);

  Future<File> fileIn(Directory base, String rel) async {
    final f = File('${base.path}/research_files/$rel');
    await f.parent.create(recursive: true);
    return f;
  }

  Map<String, dynamic> testRow(String rel, int size) => {
    'title': 'Sample test',
    'attachments': [
      {'id': 'f1', 'name': 'curve.csv', 'relPath': rel, 'size': size},
    ],
  };

  setUp(() async {
    phoneDir = Directory.systemTemp.createTempSync('phone');
    laptopDir = Directory.systemTemp.createTempSync('laptop');
    pcDir = Directory.systemTemp.createTempSync('pc');
    phone = AppDatabase(NativeDatabase.memory());
    pc = AppDatabase(NativeDatabase.memory());
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.headers.value('authorization') != 'Bearer k') {
        req.response.statusCode = 401;
      } else if (!await handleResearchFiles(req, baseDir: laptopDir)) {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await phone.close();
    await pc.close();
    for (final d in [phoneDir, laptopDir, pcDir]) {
      d.deleteSync(recursive: true);
    }
  });

  test('a file made on the phone reaches the laptop, then the PC', () async {
    final bytes = utf8.encode('strain,stress\n0,0\n0.1,12\n');
    await (await fileIn(phoneDir, 'T-001/curve.csv')).writeAsBytes(bytes);
    await phone.saveResearch('tests', testRow('T-001/curve.csv', bytes.length));
    await pc.saveResearch('tests', testRow('T-001/curve.csv', bytes.length));

    final up = await syncResearchFiles(phone, endpointFor(server), 'k', baseDir: phoneDir);
    expect(up.uploaded, 1);
    expect(up.failed, 0);
    expect(await (await fileIn(laptopDir, 'T-001/curve.csv')).readAsBytes(), bytes);

    final down = await syncResearchFiles(pc, endpointFor(server), 'k', baseDir: pcDir);
    expect(down.downloaded, 1);
    expect(await (await fileIn(pcDir, 'T-001/curve.csv')).readAsBytes(), bytes);

    // Running again moves nothing.
    final again = await syncResearchFiles(pc, endpointFor(server), 'k', baseDir: pcDir);
    expect((again.uploaded, again.downloaded, again.failed), (0, 0, 0));
  });

  test('a different file under the same name is never overwritten', () async {
    await (await fileIn(laptopDir, 'T-002/photo.jpg')).writeAsBytes([1, 2, 3]);
    await (await fileIn(phoneDir, 'T-002/photo.jpg')).writeAsBytes([9, 9, 9, 9, 9]);
    await phone.saveResearch('tests', testRow('T-002/photo.jpg', 5));
    // The laptop already has the name, so it isn't asked for; the phone keeps its own copy.
    final r = await syncResearchFiles(phone, endpointFor(server), 'k', baseDir: phoneDir);
    expect(r.failed, 0);
    expect(await (await fileIn(laptopDir, 'T-002/photo.jpg')).readAsBytes(), [1, 2, 3]);
    expect(await (await fileIn(phoneDir, 'T-002/photo.jpg')).readAsBytes(), [9, 9, 9, 9, 9]);
    // A direct upload over it is refused.
    final put = await HttpClient().putUrl(endpointFor(server)('/files', {'path': 'T-002/photo.jpg'}));
    put.headers.set('authorization', 'Bearer k');
    put.contentLength = 5;
    put.add([9, 9, 9, 9, 9]);
    expect((await put.close()).statusCode, HttpStatus.conflict);
    expect(await (await fileIn(laptopDir, 'T-002/photo.jpg')).readAsBytes(), [1, 2, 3]);
  });

  test('a download of the wrong size is thrown away', () async {
    await (await fileIn(laptopDir, 'T-003/data.csv')).writeAsBytes([1, 2, 3]);
    await pc.saveResearch('tests', testRow('T-003/data.csv', 10));
    final r = await syncResearchFiles(pc, endpointFor(server), 'k', baseDir: pcDir);
    expect(r.failed, 1);
    expect(await File('${pcDir.path}/research_files/T-003/data.csv').exists(), isFalse);
    expect(await File('${pcDir.path}/research_files/T-003/data.csv.part').exists(), isFalse);
  });

  test('paths cannot leave the research folder', () async {
    expect(cleanResearchPath('../../etc/passwd'), 'etc/passwd');
    expect(cleanResearchPath(r'C:\Windows\x'), isNull);
    expect(cleanResearchPath('a/./b'), 'a/b');
    final get = await HttpClient().getUrl(endpointFor(server)('/files', {'path': '../../secret'}));
    get.headers.set('authorization', 'Bearer k');
    expect((await get.close()).statusCode, HttpStatus.notFound);
    final noKey = await (await HttpClient().getUrl(endpointFor(server)('/files', {'path': 'x'}))).close();
    expect(noKey.statusCode, HttpStatus.unauthorized);
  });

  test('a full export carries the files; restoring puts back only what is missing', () async {
    await phone.saveResearch('tests', testRow('T-004/a.csv', 3));
    await (await fileIn(phoneDir, 'T-004/a.csv')).writeAsBytes([4, 5, 6]);
    final files = await researchFilesForBackup(phone, baseDir: phoneDir);
    expect(files.keys, ['T-004/a.csv']);
    expect(await restoreResearchFiles(files, baseDir: pcDir), 1);
    expect(await (await fileIn(pcDir, 'T-004/a.csv')).readAsBytes(), [4, 5, 6]);
    // Already there: kept, not overwritten.
    expect(await restoreResearchFiles({'T-004/a.csv': base64Encode([0])}, baseDir: pcDir), 0);
    expect(await (await fileIn(pcDir, 'T-004/a.csv')).readAsBytes(), [4, 5, 6]);
    // The automatic copies leave the bytes out.
    expect(jsonDecode(await backupJson(phone)) as Map, isNot(contains('researchFiles')));
  });
}
