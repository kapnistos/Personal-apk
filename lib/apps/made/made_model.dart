import 'dart:convert';

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../../core/db/database.dart';
import '../../core/theme.dart';
import '../spaces/my_spaces.dart' show mySpaceColors, mySpaceIcons;

/// Icons a made app can have, by key. The builder picks one.
const madeIcons = <String, IconData>{
  'apps': Icons.widgets_rounded,
  ...mySpaceIcons,
  'chart': Icons.insights_rounded,
  'list': Icons.checklist_rounded,
  'timer': Icons.timer_rounded,
  'game': Icons.sports_esports_rounded,
  'quiz': Icons.quiz_rounded,
  'food': Icons.restaurant_rounded,
  'water': Icons.water_drop_rounded,
  'sleep': Icons.bedtime_rounded,
  'plant': Icons.local_florist_rounded,
  'gift': Icons.card_giftcard_rounded,
  'movie': Icons.movie_rounded,
  'photo': Icons.photo_rounded,
  'calculator': Icons.calculate_rounded,
  'map': Icons.map_rounded,
  'weather': Icons.wb_sunny_rounded,
  'party': Icons.celebration_rounded,
  'tools': Icons.handyman_rounded,
  'idea': Icons.lightbulb_rounded,
  'shopping': Icons.shopping_bag_rounded,
  'run': Icons.directions_run_rounded,
};

IconData madeIcon(String key) => madeIcons[key] ?? Icons.widgets_rounded;

/// The colour the builder named ("#1f9d6b"), or one of Ember's own when it named none.
int madeColor(Object? wanted, {int seed = 0}) {
  final hex = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch('${wanted ?? ''}'.trim())?.group(1);
  return hex != null ? 0xFF000000 | int.parse(hex, radix: 16) : mySpaceColors[seed % mySpaceColors.length];
}

/// One thing an app may use: a part of Ember, one website, or the AI.
class MadeNeed {
  const MadeNeed._(this.id, this.title, this.why);
  final String id;
  final String title;
  final String why;

  bool get isWeb => id.startsWith('web:');
  String get host => isWeb ? id.substring(4) : '';

  static const _parts = {
    'calendar': ('Calendar', 'Read your events'),
    'tasks': ('Tasks', 'Read your to-dos'),
    'money': ('Wallet', 'Read your spending, income, accounts, savings and investments'),
    'notes': ('Notes', 'Read your notes'),
    'habits': ('Habits', 'Read your habits and streaks'),
    'shopping': ('Shopping list', 'Read your shopping list'),
    'spaces': ('Spaces and work', 'Read your spaces, work log and applications'),
    'weather': ('Weather', 'Read the forecast for your cities'),
    'ai': ('AI', 'Ask your AI model. This uses your plan or credit'),
  };

  /// The need named [raw], or null for anything Ember does not offer, so a page can't make one up.
  static MadeNeed? parse(String raw) {
    final id = raw.trim().toLowerCase();
    final part = _parts[id];
    if (part != null) return MadeNeed._(id, part.$1, part.$2);
    if (!id.startsWith('web:')) return null;
    final host = id.substring(4).replaceFirst(RegExp(r'^https?://'), '').split(RegExp('[/?#]')).first;
    if (!publicHost(host)) return null;
    return MadeNeed._('web:$host', host, 'Get information from this site. What the app asks for is sent there');
  }

  static List<MadeNeed> list(String csv) {
    final out = <String, MadeNeed>{};
    for (final raw in csv.split(',')) {
      final n = parse(raw);
      if (n != null) out[n.id] = n;
    }
    return out.values.toList();
  }

  /// A named site on the open internet: no bare names, addresses in numbers, or home-network names.
  static bool publicHost(String host) =>
      host.length <= 253 &&
      RegExp(r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}$').hasMatch(host) &&
      !RegExp(r'\.(local|localhost|internal|lan|home|corp|test|invalid|example|arpa|onion|ts\.net)$').hasMatch(host);
}

String joinNeeds(Iterable<String> ids) => (ids.toSet().toList()..sort()).join(',');

extension MadeAppInfo on MadeApp {
  bool get built => html.trim().isNotEmpty;
  List<MadeNeed> get needList => MadeNeed.list(needs);
  Set<String> get grantedIds => {for (final n in MadeNeed.list(granted)) n.id};
  Set<String> get deniedIds => {for (final n in MadeNeed.list(denied)) n.id};

  /// What it wants that the owner has not answered yet.
  List<MadeNeed> get unasked => [
    for (final n in needList)
      if (!grantedIds.contains(n.id) && !deniedIds.contains(n.id)) n,
  ];

  /// Allowed now: the owner said yes and the current page still asks for it.
  bool allows(String need) => grantedIds.contains(need) && needList.any((n) => n.id == need);

  MadeSchedule get schedule => MadeSchedule.parse(showWhen);
}

/// When Home shows an app: some weekdays (Monday first), and some hours.
class MadeSchedule {
  const MadeSchedule({this.days = '1111111', this.from = 0, this.to = 24 * 60});
  final String days;

  /// Minutes after midnight. [to] before [from] runs past midnight.
  final int from;
  final int to;

  bool get always => days == '1111111' && allDay;
  bool get allDay => from == 0 && to == 24 * 60;

  static MadeSchedule parse(String raw) {
    final m = RegExp(r'^([01]{7}) (\d\d):(\d\d)-(\d\d):(\d\d)$').firstMatch(raw.trim());
    if (m == null || !m[1]!.contains('1')) return const MadeSchedule();
    int at(int h, int n) => int.parse(m[h]!) * 60 + int.parse(m[n]!);
    final from = at(2, 3), to = at(4, 5);
    if (from >= 24 * 60 || to > 24 * 60 || from == to) return MadeSchedule(days: m[1]!);
    return MadeSchedule(days: m[1]!, from: from, to: to);
  }

  static String clock(int minutes) =>
      '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

  @override
  String toString() => always ? '' : '$days ${clock(from)}-${clock(to)}';

  bool shownAt(DateTime now) {
    final at = now.hour * 60 + now.minute;
    bool on(int weekday) => days[(weekday + 6) % 7] == '1';
    if (from < to) return on(now.weekday) && at >= from && at < to;
    // Past midnight, it still belongs to the day before.
    return (on(now.weekday) && at >= from) || (on(now.weekday + 6) && at < to);
  }

  String get label {
    if (always) return 'Always';
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final d = switch (days) {
      '1111111' => 'Every day',
      '1111100' => 'Weekdays',
      '0000011' => 'Weekends',
      _ => [
        for (var i = 0; i < 7; i++)
          if (days[i] == '1') names[i],
      ].join(', '),
    };
    return allDay ? d : '$d, ${clock(from)} to ${clock(to)}';
  }
}

/// How much one app may keep, so a runaway page cannot fill the phone or the sync.
const madeMaxValue = 256 * 1024;
const madeMaxTotal = 5 * 1024 * 1024;
const madeMaxKeys = 5000;
const madeKeptVersions = 15;

/// The app's line on its tile lives with its data, so writing it never competes with a new page.
const madeStatusKey = '~status';

/// What the app shows on its card in the grid, next to it.
const madeCardKey = '~card';

extension MadeDb on AppDatabase {
  Stream<List<MadeApp>> watchMadeApps() => (select(
    madeApps,
  )..orderBy([(a) => OrderingTerm(expression: a.position), (a) => OrderingTerm(expression: a.createdAt)])).watch();

  Stream<MadeApp?> watchMadeApp(String uid) => (select(madeApps)..where((a) => a.uid.equals(uid))).watchSingleOrNull();

  Future<MadeApp?> madeApp(String uid) => (select(madeApps)..where((a) => a.uid.equals(uid))).getSingleOrNull();

  Future<void> addMadeApp(MadeAppsCompanion app) => into(madeApps).insert(app);

  Future<void> changeMadeApp(String uid, MadeAppsCompanion change) =>
      (update(madeApps)..where((a) => a.uid.equals(uid))).write(change);

  /// Saves a new page as the current one and keeps the earlier ones. Returns its number.
  Future<int> saveMadePage(
    String uid, {
    required String html,
    required String needs,
    required String note,
    MadeAppsCompanion more = const MadeAppsCompanion(),
  }) => transaction(() async {
    final last =
        await (select(madeVersions)
              ..where((v) => v.app.equals(uid))
              ..orderBy([(v) => OrderingTerm.desc(v.number)])
              ..limit(1))
            .getSingleOrNull();
    final number = (last?.number ?? 0) + 1;
    await into(madeVersions).insertOnConflictUpdate(
      MadeVersionsCompanion.insert(
        path: 'v:$uid/$number',
        app: uid,
        number: number,
        html: html,
        needs: Value(needs),
        note: Value(note),
      ),
    );
    await changeMadeApp(uid, more.copyWith(html: Value(html), needs: Value(needs), version: Value(number)));
    await (delete(
      madeVersions,
    )..where((v) => v.app.equals(uid) & v.number.isSmallerOrEqualValue(number - madeKeptVersions))).go();
    return number;
  });

  Stream<List<MadeVersion>> watchMadeVersions(String uid) =>
      (select(madeVersions)
            ..where((v) => v.app.equals(uid))
            ..orderBy([(v) => OrderingTerm.desc(v.number)]))
          .watch();

  /// Goes back to an earlier page. The newer ones stay in the list. The app's data is not touched.
  Future<void> useMadeVersion(MadeVersion v) =>
      changeMadeApp(v.app, MadeAppsCompanion(html: Value(v.html), needs: Value(v.needs), version: Value(v.number)));

  static Expression<bool> _of($MadeDataTable d, String uid) =>
      d.path.isBiggerThanValue('d:$uid/') & d.path.isSmallerThanValue('d:${uid}0');

  Future<List<MadeDataData>> madeRows(String uid) => (select(madeData)..where((d) => _of(d, uid))).get();

  Stream<List<MadeDataData>> watchMadeRows(String uid) => (select(madeData)..where((d) => _of(d, uid))).watch();

  /// Everything an app saved, by key, without Ember's own rows.
  Future<Map<String, Object?>> madeValues(String uid) async => decodeMadeRows(await madeRows(uid));

  /// The line each app asked to show on its tile, by app.
  Stream<Map<String, String>> watchMadeStatus() =>
      (select(madeData)..where((d) => d.key.equals(madeStatusKey))).watch().map(
        (rows) => {
          for (final r in rows)
            if (_decode(r.value) case final String s when s.isNotEmpty) r.app: s,
        },
      );

  /// One saved value as it is in the database, or null when there is none.
  Future<String?> madeValueJson(String uid, String key) async =>
      (await (select(madeData)..where((d) => d.path.equals('d:$uid/$key'))).getSingleOrNull())?.value;

  /// How many things an app saved and how long they are together. By path, which has an index: "0" comes after "/".
  Future<(int, int)> madeRoom(String uid) async {
    final r = await customSelect(
      'SELECT COUNT(*) AS n, COALESCE(SUM(LENGTH(value)), 0) AS size FROM made_data WHERE path > ? AND path < ? '
      "AND substr(\"key\", 1, 1) <> '~'",
      variables: [Variable.withString('d:$uid/'), Variable.withString('d:${uid}0')],
    ).getSingle();
    return (r.read<int>('n'), r.read<int>('size'));
  }

  Future<void> setMadeValue(String uid, String key, Object? value) => into(
    madeData,
  ).insertOnConflictUpdate(MadeDataCompanion.insert(path: 'd:$uid/$key', app: uid, key: key, value: jsonEncode(value)));

  Future<void> removeMadeValue(String uid, String key) =>
      (delete(madeData)..where((d) => d.path.equals('d:$uid/$key'))).go();

  /// Removes an app with its pages and data, and returns how to put it all back.
  Future<Future<void> Function()> deleteMadeApp(String uid) async {
    final app = await madeApp(uid);
    final versions = await (select(madeVersions)..where((v) => v.app.equals(uid))).get();
    final rows = await madeRows(uid);
    await transaction(() async {
      await (delete(madeData)..where((d) => d.app.equals(uid))).go();
      await (delete(madeVersions)..where((v) => v.app.equals(uid))).go();
      await (delete(madeApps)..where((a) => a.uid.equals(uid))).go();
    });
    return () async {
      if (app == null) return;
      await transaction(() async {
        await into(madeApps).insertOnConflictUpdate(app);
        await batch((b) {
          b.insertAllOnConflictUpdate(madeVersions, versions);
          b.insertAllOnConflictUpdate(madeData, rows);
        });
      });
    };
  }
}

Map<String, Object?> decodeMadeRows(List<MadeDataData> rows) => {
  for (final r in rows)
    if (!r.key.startsWith('~')) r.key: _decode(r.value),
};

Map<String, Object?> decodeMadeJson(Map<String, String> rows) => {
  for (final MapEntry(:key, :value) in rows.entries) key: _decode(value),
};

/// The lists an app keeps (its collections), with their records, oldest first.
Map<String, List<Map<String, Object?>>> madeLists(Map<String, Object?> data) {
  final out = <String, List<Map<String, Object?>>>{};
  for (final MapEntry(:key, :value) in data.entries) {
    final cut = key.indexOf('/');
    // "local/…" is what a page kept in localStorage, not a list.
    if (cut <= 0 || value is! Map || key.startsWith('local/')) continue;
    (out[key.substring(0, cut)] ??= []).add(value.cast<String, Object?>());
  }
  num at(Map<String, Object?> r) => r['createdAt'] is num ? r['createdAt']! as num : 0;
  for (final l in out.values) {
    l.sort((a, b) => at(a).compareTo(at(b)));
  }
  return out;
}

/// Why [values] would not fit next to [rows], or null. The page was written for the fields its own form saves, so
/// a record from the assistant must have the same ones, of the same kinds.
String? madeRecordProblem(List<Map<String, Object?>> rows, Map<String, Object?> values) {
  const own = {'id', 'createdAt'};
  String kind(Object? v) => switch (v) {
    num _ => 'a number',
    bool _ => 'true or false',
    String _ => 'text',
    List _ => 'a list',
    Map _ => 'an object',
    _ => '',
  };
  final known = <String, String>{};
  for (final r in rows) {
    for (final MapEntry(:key, :value) in r.entries) {
      if (!own.contains(key) && (value != null || !known.containsKey(key))) known[key] = kind(value);
    }
  }
  final fields = known.entries.map((e) => '${e.key}${e.value.isEmpty ? '' : ' (${e.value})'}').join(', ');
  for (final MapEntry(:key, :value) in values.entries) {
    if (!known.containsKey(key)) return 'There is no field $key. The fields are: $fields.';
    if (value != null && known[key]!.isNotEmpty && kind(value) != known[key]) return '$key must be ${known[key]}.';
  }
  final missing = known.keys.where((k) => !values.containsKey(k) && rows.every((r) => r.containsKey(k)));
  return missing.isEmpty ? null : 'Also give ${missing.join(', ')}. The fields are: $fields.';
}

Object? _decode(String s) {
  try {
    return jsonDecode(s);
  } catch (_) {
    return null;
  }
}

/// The colours a page draws with, from Ember's own palette, so a made app looks like the rest of Ember.
Map<String, Object?> madeTheme(Palette p, {required bool dark}) {
  String hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  return {
    'dark': dark,
    'colors': {
      'bg': hex(p.background),
      'raised': hex(p.raised),
      'fill': dark ? '#23272d' : '#e8eaee',
      'ink': hex(p.ink),
      'muted': hex(p.muted),
      'line': hex(p.line),
      'accent': hex(p.accent),
      'on-accent': hex(p.onAccent),
      'danger': hex(p.danger),
      'positive': hex(p.positive),
    },
  };
}

/// The fixed parts around every page: the host that holds the sandbox, the runtime and the styles.
class MadeShell {
  const MadeShell({required this.host, required this.runtime, required this.css});
  final String host;
  final String runtime;
  final String css;

  static MadeShell? _loaded;

  static Future<MadeShell> load() async => _loaded ??= MadeShell(
    host: await rootBundle.loadString('assets/made/host.html'),
    runtime: await rootBundle.loadString('assets/made/runtime.js'),
    css: await rootBundle.loadString('assets/made/kit.css'),
  );

  /// The whole document for the sandboxed frame: styles, then the runtime with what it starts from, then the
  /// page as it was built. "<" is escaped in the data, so nothing saved can end the script early.
  String wrap(String html, Map<String, Object?> boot) {
    final head =
        '<!doctype html><html><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">'
        '<style>$css</style>';
    // Where the page starts, so an error names a line of the page and not of the whole document.
    final lines = '\n'.allMatches(head).length + '\n'.allMatches(runtime).length;
    final json = jsonEncode(
      {...boot, 'lines': lines},
    ).replaceAllMapped(RegExp('[<\u2028\u2029]'), (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}');
    return '$head<script>${runtime.replaceFirst('/*BOOT*/', json)}</script>$html';
  }
}
