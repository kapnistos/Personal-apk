/// What the AI may read and change, per part of the app. No Flutter in here: the MCP server (bin/ember_mcp.dart) and
/// the database use it as well.
library;

import 'dart:convert';

import 'build_switches.dart';

/// This device's own memory: "device." keeps these out of sync, exports and imports, and a full restore leaves them
/// (see backup.dart). Another device, or an old backup, can never switch anything on here.
const aiAccessKey = 'device.ai.access';

/// Written with the very first table of a new database, so a new install can never be taken for an old one.
const aiNewInstallKey = 'device.ai.new';

/// When reading was last switched off, in ms. What was said in a chat before that is not sent again.
const aiAccessSinceKey = 'device.ai.access.since';

/// The first question offered the choice, and it was closed without choosing.
const aiAccessAskedKey = 'device.ai.access.asked';

/// What Ember had before there were levels: the areas the AI may not change. Only read for who updates from there.
const aiLegacyBlockedKey = 'ai.blocked';

enum AiLevel { off, read, change }

/// One part of the app, with what it covers in the words of the settings page.
class AiArea {
  const AiArea(this.id, this.title, this.covers, {this.canRead = true, this.changing = 'Read and change'});
  final String id;
  final String title;
  final String covers;

  /// Alarms can only be set: the AI has no way to read them.
  final bool canRead;

  /// What the highest level is called, or null when there is nothing to change.
  final String? changing;

  bool get canChange => changing != null;

  /// The levels that mean something here, lowest first.
  List<AiLevel> get levels => [AiLevel.off, if (canRead) AiLevel.read, if (canChange) AiLevel.change];
}

const aiAreas = [
  AiArea(
    'mail',
    'Mail',
    'Your inbox, and an email when it is needed for the answer. It can prepare a draft; only you can send. It never '
        'deletes, moves or marks mail.',
    changing: 'Read and draft',
  ),
  AiArea('money', 'Wallet', 'Expenses, income, accounts, recurring payments, budgets, savings and investments'),
  AiArea('calendar', 'Calendar', 'All events in every calendar, also exams, shifts and other dates of a space'),
  AiArea('tasks', 'Tasks and habits', 'All to-dos, also those in a space, and your habits'),
  AiArea('notes', 'Notes', 'Your notes'),
  AiArea('shopping', 'Shopping', 'The shopping list'),
  AiArea('spaces', 'Spaces', 'What you saved in a space, the work log and applications. Adding dates to a space'),
  AiArea('weather', 'Weather and place', 'The forecast, and the places you saved in Weather', changing: null),
  AiArea('clock', 'Alarms and timers', 'Set alarms and start timers', canRead: false, changing: 'Set'),
  if (hasAirPods) AiArea('airpods', 'AirPods', 'Battery and listening mode'),
  AiArea('apps', 'Your apps', 'The apps Ember made and what you keep in them. Making and changing apps'),
  AiArea('connected', 'Connected apps', 'Look things up in apps you connected, and send or change things there'),
];

AiArea? aiAreaById(String id) {
  for (final a in aiAreas) {
    if (a.id == id) return a;
  }
  return null;
}

enum AiPreset { private, readOnly, everything }

/// The level of every area. One that is not named is off: a part of Ember added later starts closed for who chose.
class AiAccess {
  const AiAccess(this._levels);

  /// Nothing at all.
  static const none = AiAccess({});

  /// Everything, mail included. For tests and for code that has no owner to ask.
  static final all = AiAccess({for (final a in aiAreas) a.id: a.levels.last});

  /// As it was before there were levels: everything can be read except mail, which the AI could not reach, and
  /// changed unless its switch was off.
  factory AiAccess.legacy(Set<String> blocked) => AiAccess({
    for (final a in aiAreas)
      if (a.id != 'mail')
        a.id: a.canChange && !blocked.contains(_oldArea[a.id] ?? a.id)
            ? AiLevel.change
            : (a.canRead ? AiLevel.read : AiLevel.off),
  });

  /// Shopping was one switch with notes, and spaces with tasks.
  static const _oldArea = {'shopping': 'notes', 'spaces': 'tasks'};

  factory AiAccess.preset(AiPreset p, {bool mail = false}) => switch (p) {
    AiPreset.private => none,
    AiPreset.readOnly => AiAccess({
      for (final a in aiAreas)
        if (a.canRead && (a.id != 'mail' || mail)) a.id: AiLevel.read,
    }),
    AiPreset.everything => AiAccess({
      for (final a in aiAreas)
        if (a.id != 'mail' || mail) a.id: a.levels.last,
    }),
  };

  /// What the settings on this device say; [raw] reads one of them.
  factory AiAccess.from(String? Function(String key) raw) {
    final saved = raw(aiAccessKey) ?? '';
    if (saved.isNotEmpty) return AiAccess.decode(saved);
    if ((raw(aiNewInstallKey) ?? '').isNotEmpty) return none;
    return AiAccess.legacy({...(raw(aiLegacyBlockedKey) ?? '').split(',').where((x) => x.isNotEmpty)});
  }

  final Map<String, AiLevel> _levels;

  AiLevel of(String area) {
    final a = aiAreaById(area), l = _levels[area] ?? AiLevel.off;
    if (a == null) return AiLevel.off;
    // Kept from another version, or from "read only" for something that can only be set.
    if (l == AiLevel.change && !a.canChange) return AiLevel.read;
    return l == AiLevel.read && !a.canRead ? AiLevel.off : l;
  }

  bool reads(String area) => of(area) != AiLevel.off && aiAreaById(area)!.canRead;
  bool changes(String area) => of(area) == AiLevel.change;

  AiAccess copyWith(String area, AiLevel level) => AiAccess({..._levels, area: level});

  /// The areas that are fully closed.
  List<AiArea> get off => [
    for (final a in aiAreas)
      if (of(a.id) == AiLevel.off) a,
  ];

  /// The areas that can be read and not changed, though they could be.
  List<AiArea> get readOnly => [
    for (final a in aiAreas)
      if (of(a.id) == AiLevel.read && a.canChange) a,
  ];

  /// The areas this one can read and [next] can not.
  List<AiArea> closedBy(AiAccess next) => [
    for (final a in aiAreas)
      if (reads(a.id) && !next.reads(a.id)) a,
  ];

  /// Whether an agent that knows nothing of these levels would read something that is closed. It never could read mail.
  bool get needsObeying => aiAreas.any((a) => a.canRead && a.id != 'mail' && !reads(a.id));

  Map<String, String> toJson() => {for (final a in aiAreas) a.id: of(a.id).name};

  String encode() => jsonEncode(toJson());

  /// Anything that can't be read is off.
  factory AiAccess.decode(String s) {
    try {
      final j = jsonDecode(s);
      if (j is! Map) return none;
      return AiAccess({for (final e in j.entries) '${e.key}': ?AiLevel.values.asNameMap()[e.value]});
    } catch (_) {
      return none;
    }
  }

  @override
  bool operator ==(Object other) => other is AiAccess && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;

  /// What a model is told about the switches; empty when nothing is closed.
  String get note {
    final closed = off, looking = readOnly;
    if (closed.isEmpty && looking.isEmpty) return '';
    String names(List<AiArea> l) => l.map((a) => '${a.title} (${a.id})').join(', ');
    return 'The user chooses which parts of Ember you may use.'
        '${closed.isEmpty ? '' : ' Switched off for you: ${names(closed)}. You get nothing from those.'}'
        '${looking.isEmpty ? '' : ' Only to read: ${names(looking)}. You cannot propose changes there.'}'
        ' When a request needs something you may not use, say plainly in one sentence that it is switched off for you, '
        'never guess and never say there is nothing, and end your answer with [switch: id], with the id from the '
        'brackets. The app turns that into a button. Do not write it for anything else.';
  }
}

final _switchMark = RegExp(r'\[switch:\s*([a-z, ]*)\]', caseSensitive: false);

/// Takes the [switch: id] marks out of an answer, and says which switches it asks for: only those that are not fully
/// on in [access].
(String, Set<String>) takeSwitchMarks(String text, AiAccess access) {
  final asks = <String>{};
  final out = text.replaceAllMapped(_switchMark, (m) {
    for (final id in m[1]!.toLowerCase().split(',')) {
      final a = aiAreaById(id.trim());
      if (a != null && access.of(a.id) != a.levels.last) asks.add(a.id);
    }
    return '';
  });
  return (asks.isEmpty && out == text ? text : out.trim(), asks);
}
