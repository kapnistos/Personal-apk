// Builds real apps with the owner's Claude plan and tries them in a headless browser. Uses the plan, so it only
// runs when asked for:
//   flutter test tool/made/build_live.dart --dart-define=OUT=C:/some/folder [--dart-define=ONLY=gym] [--dart-define=EDIT=...]
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/made/made_bridge.dart';
import 'package:hub/apps/made/made_builder.dart';
import 'package:hub/apps/made/made_model.dart';
import 'package:hub/apps/made/made_runner.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';

const _out = String.fromEnvironment('OUT');
const _only = String.fromEnvironment('ONLY');

/// A change to ask for after each build.
const _edit = String.fromEnvironment('EDIT');

const _asks = {
  'gym': 'A gym log with sets, weights and a progress chart',
  'word': 'A daily word game with a streak',
  'money': 'Show me how fast I am spending this month and what I can still spend per day, with a monthly limit I set',
  'weather':
      'Tell me every morning if I should cycle to university in Eindhoven or take the bus, from the rain and wind',
};

class _NodeRunner implements MadeRunner {
  final tries = <List<String>>[];

  @override
  Future<List<String>> tryOut({
    required AppDatabase db,
    required AppSettings settings,
    required String uid,
    required String html,
    Map<String, Object?> data = const {},
  }) async {
    final f = File('$_out/try-${tries.length}-$uid.html')..writeAsStringSync(html);
    // What the app saved goes along, as in Ember itself.
    final saved = File('${f.path}.json')..writeAsStringSync(jsonEncode(data));
    final r = await Process.run(
      'node',
      ['tool/made/try_page.mjs', 'try', f.path],
      environment: {'MADE_DATA': saved.path},
      stdoutEncoding: utf8,
    );
    if (r.exitCode != 0) throw StateError('${r.stderr}');
    final problems = ((jsonDecode('${r.stdout}') as Map)['problems'] as List).cast<String>();
    tries.add(problems);
    return problems;
  }

  @override
  Widget view({Key? key, required MadeApp app, required MadeBridge bridge}) => const SizedBox();
  @override
  Future<bool> refresh({required AppDatabase db, required AppSettings settings, required MadeApp app}) async => true;
}

void main() {
  for (final MapEntry(key: name, value: what) in _asks.entries) {
    if (_only.isNotEmpty && !_only.split(',').contains(name)) continue;
    test(name, () async {
      final db = AppDatabase(NativeDatabase.memory());
      final settings = AppSettings(db);
      await settings.load();
      await settings.setRaw(AiSettings.billing, AiSettings.claudeCode);
      final runner = MadeRunner.instance = _NodeRunner();
      final watch = Stopwatch()..start();
      final uid = await MadeBuilds.instance.create(db, settings, what: what);
      Future<void> wait() async {
        while (MadeBuilds.instance.job(uid)?.running ?? false) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        final failed = MadeBuilds.instance.job(uid);
        if (failed != null) fail(failed.error);
      }

      await wait();
      final app = (await db.madeApp(uid))!;
      File('$_out/$name.html').writeAsStringSync(app.html);
      if (_edit.isNotEmpty) {
        MadeBuilds.instance.change(db, settings, uid, _edit);
        await wait();
        final changed = (await db.madeApp(uid))!;
        File('$_out/$name-edited.html').writeAsStringSync(changed.html);
        // ignore: avoid_print
        print('$name changed: version ${changed.version}, ${app.html.length} to ${changed.html.length} characters');
      }
      // ignore: avoid_print
      print(
        '$name: ${watch.elapsed.inSeconds} s, "${app.name}" (${app.description}), icon ${app.icon}, needs "${app.needs}", '
        'every ${app.refreshMinutes} min, ${app.html.length} characters, problems per try: ${runner.tries}',
      );
      await db.close();
    }, timeout: const Timeout(Duration(minutes: 20)));
  }
}
