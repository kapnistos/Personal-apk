import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/mcp_database.dart';
import 'package:hub/core/finance/mcp_server.dart';

void main() {
  test('the MCP server needs no Flutter, so dart run can start it', () {
    final seen = <String>{};
    final bad = <String>[];
    void visit(String path, String from) {
      if (!seen.add(path)) return;
      final code = File(path).readAsStringSync();
      for (final m in RegExp(r'''^(?:import|export)\s+'([^']+)'(?:\s+if \([^)]*\) '[^']*')?''', multiLine: true)
          .allMatches(code)) {
        final uri = m[1]!;
        if (uri.startsWith('package:flutter') || uri == 'dart:ui') bad.add('$path imports $uri');
        if (uri.startsWith('package:hub/')) {
          visit('lib/${uri.substring('package:hub/'.length)}', path);
        } else if (!uri.contains(':')) {
          visit(File(path).parent.uri.resolve(uri).toFilePath(), path);
        }
      }
    }

    visit('bin/ember_mcp.dart', '');
    expect(seen.length, greaterThan(5));
    expect(bad, isEmpty);
  });

  group('the database file', () {
    late Directory dir;
    late File file;
    setUp(() async {
      dir = Directory.systemTemp.createTempSync('ember_mcp');
      file = File('${dir.path}/hub.sqlite');
      final app = AppDatabase(NativeDatabase(file));
      await app.select(app.accounts).get();
      await app.close();
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('is read and can not be written', () async {
      final db = ReadOnlyDatabase(file);
      expect(await db.problem(), isNull);
      expect(await db.select(db.accounts).get(), isNotEmpty);
      await expectLater(db.writeSetting('a', 'b'), throwsA(anything));
      await db.close();
    });

    test('of another version is left as it is', () async {
      for (final (version, word) in [(15, 'older'), (99, 'newer')]) {
        final raw = AppDatabase(NativeDatabase(file));
        await raw.customStatement('PRAGMA user_version = $version');
        await raw.close();
        final before = file.readAsBytesSync();
        final db = ReadOnlyDatabase(file);
        expect(await db.problem(), contains(word));
        await db.close();
        expect(file.readAsBytesSync(), before);
        final reset = ReadOnlyDatabase(file);
        await reset.customStatement('PRAGMA query_only = OFF');
        await reset.customStatement('PRAGMA user_version = ${reset.schemaVersion}');
        await reset.close();
      }
    });
  });

  group('requests', () {
    late AppDatabase db;
    late EmberFinanceMcpServer mcp;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      mcp = EmberFinanceMcpServer(db, now: () => DateTime(2026, 12, 8, 12));
    });
    tearDown(() => db.close());

    Future<(bool, dynamic)> call(String name, Object? args) async {
      final r = await mcp.handleRequest({
        'id': 7,
        'method': 'tools/call',
        'params': {'name': name, 'arguments': args},
      });
      expect(r!['id'], 7);
      final result = r['result'] as Map;
      final text = ((result['content'] as List).first as Map)['text'] as String;
      return (result['isError'] as bool, result['isError'] == true ? text : jsonDecode(text));
    }

    Future<void> add(int cents, DateTime date, {EntryKind kind = EntryKind.expense}) => db.addEntry(
      EntriesCompanion.insert(
        amountCents: cents,
        kind: kind,
        category: 'Home',
        date: date,
        note: const Value('x'),
      ),
    );

    test('wrong arguments are told, under the id of the request', () async {
      for (final (tool, args, word) in [
        ('get_overview', {'month': 202612}, 'month must be a string'),
        ('list_transactions', {'limit': 1e400}, 'limit must be a whole number'),
        ('list_transactions', {'from': '2026-02-31'}, 'not a day that exists'),
        ('list_transactions', {'kind': 'spending'}, 'kind must be one of'),
        ('list_transactions', {'form': '2026-01-01'}, 'unknown argument "form"'),
      ]) {
        final (error, text) = await call(tool, args);
        expect(error, isTrue, reason: '$args');
        expect(text, contains(word));
      }
      final list = await mcp.handleRequest({'id': 8, 'method': 'tools/list', 'params': <Object>[]});
      expect(list!['error']['code'], -32602);
      expect(await mcp.handleRequest({'method': 'tools/list'}), isNull);
    });

    test('money dated after today is planned, not spent', () async {
      await add(1000, DateTime(2026, 12, 3));
      await add(90000, DateTime(2026, 12, 28));
      final (_, overview) = await call('get_overview', {});
      expect(overview['monthlySpendingCents'], 1000);
      expect(overview['plannedSpendingCents'], 90000);
      final (_, cats) = await call('spending_by_category', {});
      expect(cats['totalSpendingCents'], 1000);
      final (_, budgets) = await call('list_budgets', {});
      expect(budgets['monthlySpentCents'], 1000);
    });

    test('the payday plan', () async {
      for (final m in [9, 10, 11]) {
        await add(250000, DateTime(2026, m, 25), kind: EntryKind.income);
      }
      final (error, plan) = await call('get_payday_plan', {});
      expect(error, isFalse);
      expect(plan['payday']['date'], '2026-12-25');
      expect(plan['daysLeft'], 17);
      expect(plan['safePerDayCents'], greaterThanOrEqualTo(0));
    });
  });
}
