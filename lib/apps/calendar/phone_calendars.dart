import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show TableUpdateQuery, Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/diagnostics.dart';
import '../../core/format.dart';
import '../../core/repeat.dart';

/// A calendar on this phone: of a Google, Outlook or other account, kept in step by that account's own app.
class PhoneCalendar {
  const PhoneCalendar({
    required this.id,
    required this.name,
    required this.account,
    required this.color,
    required this.write,
  });
  final int id;
  final String name;
  final String account;
  final int color;

  /// False for ones such as holidays and birthdays.
  final bool write;

  String get link => jsonEncode({'id': id, 'account': account, 'name': name, 'write': write});

  static PhoneCalendar? read(String? link) {
    if (link == null) return null;
    final j = jsonDecode(link) as Map;
    return PhoneCalendar(
      id: j['id'] as int,
      name: j['name'] as String,
      account: j['account'] as String,
      color: 0,
      write: j['write'] == true,
    );
  }
}

/// Android's calendar storage. Swapped in tests.
class PhoneCalendarStore {
  const PhoneCalendarStore();
  static const _channel = MethodChannel('ember/calendar');

  bool get here => Platform.isAndroid;

  void onChanged(void Function() changed) => _channel.setMethodCallHandler((call) async {
    if (call.method == 'changed') changed();
  });

  Future<bool> access() async => await _channel.invokeMethod<bool>('access') ?? false;
  Future<bool> ask() async => await _channel.invokeMethod<bool>('ask') ?? false;

  Future<List<PhoneCalendar>> calendars() async => [
    for (final m in await _rows('calendars'))
      PhoneCalendar(
        id: m['id'] as int,
        name: '${m['name'] ?? 'Calendar'}',
        account: '${m['account'] ?? ''}',
        color: 0xFF000000 | ((m['color'] as int?) ?? 0x3A78C9),
        // Contributor and up may add and change events.
        write: ((m['access'] as int?) ?? 0) >= 500,
      ),
  ];

  /// Rows of events, as the native side names them.
  Future<List<Map<String, Object?>>> events(int calendar, DateTime since) =>
      _rows('events', {'calendar': calendar, 'since': since.millisecondsSinceEpoch});

  Future<List<Map<String, Object?>>> instances(int event, DateTime from, DateTime to) =>
      _rows('instances', {'id': event, 'from': from.millisecondsSinceEpoch, 'to': to.millisecondsSinceEpoch});

  Future<int> insert(Map<String, Object?> values, List<int> alerts) async =>
      (await _channel.invokeMethod<int>('insert', {'values': values, 'alerts': alerts}))!;

  Future<void> update(int id, Map<String, Object?> values, List<int>? alerts) =>
      _channel.invokeMethod('update', {'id': id, 'values': values, 'alerts': alerts});

  Future<void> skip(int id, int at) => _channel.invokeMethod('skip', {'id': id, 'at': at});
  Future<void> remove(int id) => _channel.invokeMethod('remove', {'id': id});

  Future<List<Map<String, Object?>>> _rows(String method, [Map<String, Object?>? args]) async => [
    for (final m in await _channel.invokeListMethod<Object?>(method, args) ?? const []) (m! as Map).cast(),
  ];
}

/// Keeps the phone's calendars the owner picked the same in Ember and on the phone, both ways.
///
/// Every event remembers what it looked like on each side when they last agreed ([Events.phoneBase]). What changed
/// since then, on either side, is carried to the other; so it does not matter whether the editor, a drag, an Undo or
/// the assistant changed it here, or another app there. When both changed, Ember's change stays: it was made by hand
/// moments ago, as changes go over within a second or two.
class PhoneCalendars {
  PhoneCalendars(this.db, {this.store = const PhoneCalendarStore(), DateTime Function()? clock})
    : clock = clock ?? DateTime.now;

  /// The one that follows the app's database. Null where a phone's calendars cannot be reached.
  static PhoneCalendars? instance;

  final AppDatabase db;
  final PhoneCalendarStore store;
  final DateTime Function() clock;

  Timer? _soon;
  Future<void>? _running;
  bool _again = false;
  StreamSubscription<void>? _edits;

  void start() {
    store.onChanged(_later);
    _edits = db.tableUpdates(TableUpdateQuery.onAllTables([db.events, db.calendars])).listen((_) => _later());
    unawaited(sync());
  }

  void stop() {
    _soon?.cancel();
    unawaited(_edits?.cancel());
  }

  void _later() {
    _soon?.cancel();
    _soon = Timer(const Duration(milliseconds: 900), () => unawaited(sync()));
  }

  /// Adds one of the phone's calendars to Ember.
  Future<void> add(PhoneCalendar c) async {
    await db.saveCalendar(CalendarsCompanion.insert(name: c.name, color: c.color, phone: Value(c.link)));
    await sync();
  }

  /// Carries over what changed. One at a time; a call while one runs asks for another round.
  Future<void> sync() async {
    if (_running != null) {
      _again = true;
      return _running;
    }
    final done = Completer<void>();
    _running = done.future;
    try {
      do {
        _again = false;
        await _sync();
      } while (_again);
    } catch (e, st) {
      Diagnostics.instance.record(e, st, where: 'phone calendars');
    } finally {
      _running = null;
      done.complete();
    }
  }

  Future<void> _sync() async {
    final mine = [
      for (final c in await db.allCalendars().get())
        if (c.phone != null) c,
    ];
    if (mine.isEmpty || !await store.access()) return;
    await _letGo(mine);
    final there = await store.calendars();
    for (final c in mine) {
      final link = PhoneCalendar.read(c.phone)!;
      final now = there.where((x) => x.id == link.id && x.account == link.account).firstOrNull;
      // The account left this phone. Its events stay as they were.
      if (now == null) continue;
      if (now.write != link.write) {
        await db.updateCalendar(c.copyWith(phone: Value(now.link)));
      }
      // What one side makes of a change can differ a little from what was asked, so look again until it is quiet.
      for (var i = 0; i < 3; i++) {
        if (!await _pass(c.id, now)) break;
      }
    }
  }

  /// An event moved to another calendar is a new one there, and goes from the phone's calendar it was in.
  Future<void> _letGo(List<Calendar> mine) async {
    for (final e in await db.phoneEvents()) {
      if (_Id.read(e.uid!)?.calendar != e.calendarId) {
        await db.replaceEvent(e.copyWith(uid: const Value(null), phoneBase: const Value(null)));
      }
    }
  }

  /// One comparison of both sides. True when something was carried over.
  Future<bool> _pass(int calendarId, PhoneCalendar cal) async {
    final now = clock();
    final there = await _read(cal, now);
    final row = (await db.allCalendars().get()).where((c) => c.id == calendarId).firstOrNull;
    if (row == null) return false;
    final known = {
      for (final s in (row.phoneKnown ?? '').split(','))
        if (s.isNotEmpty) s,
    };
    final here = await db.eventsOf(calendarId);
    final next = {...there.keys};
    var changed = false;
    final met = <String>{};

    for (final e in here) {
      final id = e.uid == null ? null : _Id.read(e.uid!);
      final seen = id == null ? null : there[id.key];
      if (seen != null) {
        met.add(id!.key);
        final base = _Base.read(e.phoneBase);
        final facts = _Facts.of(e);
        if (!seen.fixed && '$facts' != base.here) {
          await _push(seen, facts, _Facts.read(base.here) ?? seen.facts);
          // What the phone made of it is read in the next round: a date that is put back becomes an event of its own.
          await _keep(e, (e) => e.copyWith(phoneBase: Value(_Base('$facts', '').toString())));
          changed = true;
        } else if ('${seen.facts}' != base.there || e.uid != seen.uid(calendarId)) {
          await _keep(e, (e) => _pulled(e, seen, calendarId));
          changed = true;
        } else if (e.allDay && facts.start != atHome(e).start) {
          // Too far from where it was read for [atHome] to find its day. Put right here, with nothing to send.
          await db.replaceEvent(e.copyWith(start: facts.start, end: facts.end));
        }
      } else if (id != null && (known.contains(id.key) || id.fixed)) {
        // Deleted on the phone, or too long ago to follow.
        await _keep(e, (_) => null);
        changed = true;
      } else if (cal.write) {
        // New here, or back after an Undo.
        final facts = _Facts.of(e);
        final made = await store.insert({
          'calendar': cal.id,
          ..._time(facts, null),
          'title': facts.title,
          'place': facts.place,
          'notes': facts.notes,
        }, facts.alerts);
        for (final s in facts.skips) {
          await store.skip(made, _at(s, facts));
        }
        next.add('$made');
        met.add('$made');
        await _keep(
          e,
          (e) =>
              e.copyWith(uid: Value('${_Id(calendarId, '$made')}'), phoneBase: Value(_Base('$facts', '').toString())),
        );
        changed = true;
      }
    }

    final missing = [
      for (final s in there.values)
        if (!met.contains(s.key)) s,
    ];
    final gone = [
      for (final s in missing)
        if (known.contains(s.key) && !s.fixed) s,
    ];
    // Many at once is more likely a database that was put back or emptied than someone deleting by hand: the phone's
    // events are somebody's real calendar, so then they come back here instead.
    final sure = gone.length <= 5 || gone.length * 2 < there.length;
    for (final s in missing) {
      if (sure && gone.contains(s)) {
        // A date of a series that has its own time is cancelled; deleting it would bring the old one back.
        s.original
            ? await store.update(int.parse(s.key), const {'status': 2}, null)
            : await store.remove(int.parse(s.key));
        next.remove(s.key);
      } else {
        await db.saveEvent(
          _pulled(_blank(calendarId), s, calendarId).toCompanion(false).copyWith(id: const Value.absent()),
        );
      }
      changed = true;
    }

    final list = (next.toList()..sort()).join(',');
    if (list != (row.phoneKnown ?? '')) {
      await db.updateCalendar(row.copyWith(phoneKnown: Value(list)));
    }
    return changed;
  }

  /// Writes [e] as [to] says (null deletes it), unless it was changed in the meantime: then the next round sees that.
  Future<void> _keep(Event e, Event? Function(Event) to) => db.transaction(() async {
    final now = await db.eventById(e.id);
    if (now == null) return;
    if ('${_Facts.of(now)}' != '${_Facts.of(e)}') {
      _again = true;
      // What was sent is known, so only what changed after it goes over next.
      final sent = to(e);
      if (sent != null) await db.replaceEvent(now.copyWith(uid: Value(sent.uid), phoneBase: Value(sent.phoneBase)));
      return;
    }
    final next = to(now);
    next == null ? await db.deleteEvent(now.id) : await db.replaceEvent(next);
  });

  static Event _blank(int calendarId) => Event(
    id: 0,
    calendarId: calendarId,
    title: '',
    location: '',
    notes: '',
    start: DateTime(2000),
    end: DateTime(2000),
    allDay: false,
    repeat: 'none',
  );

  static Event _pulled(Event e, _Seen s, int calendarId) {
    final f = s.facts;
    // "The day itself at 9:00" is something only Ember can do, so it stays when there is room.
    final own = [
      for (final m in [e.remindMinutes, e.remindAgain])
        if (m != null && m < 0) m,
    ];
    final alerts = [...f.alerts, ...own].take(2).toList();
    final to = e.copyWith(
      calendarId: calendarId,
      title: f.title,
      location: f.place,
      notes: f.notes,
      start: f.start,
      end: f.end,
      allDay: f.allDay,
      repeat: f.repeat,
      rule: Value(f.rule),
      skips: Value(f.skips.isEmpty ? null : (f.skips.toList()..sort()).join(',')),
      remindMinutes: Value(alerts.firstOrNull),
      remindAgain: Value(alerts.length > 1 ? alerts[1] : null),
      color: Value(s.color ?? e.color),
      uid: Value(s.uid(calendarId)),
    );
    return to.copyWith(phoneBase: Value(_Base('${_Facts.of(to)}', '${s.facts}').toString()));
  }

  // To the phone

  /// Sends only what changed since both sides agreed, so nothing Ember does not know about is touched.
  Future<void> _push(_Seen s, _Facts now, _Facts before) async {
    final id = int.parse(s.key);
    // Times the phone has already are not sent. What an older version remembered was the clock's time without a zone, and
    // reads as a move when the first start after the update is in another one.
    final there = s.facts.start == now.start && s.facts.end == now.end && s.facts.allDay == now.allDay;
    final moved = !there && (now.start != before.start || now.allDay != before.allDay);
    final values = {
      if (now.title != before.title) 'title': now.title,
      if (now.place != before.place) 'place': now.place,
      if (now.notes != before.notes) 'notes': now.notes,
      if (moved || !there && now.end != before.end || now.rrule != before.rrule)
        ..._time(now, now.allDay == before.allDay && now.rrule == before.rrule ? s.zone : null),
    };
    final alerts = listEquals(now.alerts, before.alerts) ? null : now.alerts;
    if (values.isNotEmpty || alerts != null) await store.update(id, values, alerts);
    for (final k in now.skips.difference(before.skips)) {
      if (!s.skipped.containsKey(k)) await store.skip(id, _at(k, now));
    }
    // A moved series has new dates; the ones taken out before no longer mean anything.
    if (moved) return;
    for (final k in before.skips.difference(now.skips)) {
      final cancelled = s.skipped[k];
      if (cancelled != null) await store.update(cancelled, const {'status': 1}, null);
    }
  }

  static int _ms(DateTime d, {required bool allDay}) =>
      (allDay ? DateTime.utc(d.year, d.month, d.day) : d).millisecondsSinceEpoch;

  static int _at(String skip, _Facts f) {
    final d = DateTime.parse('${skip}00');
    return _ms(f.allDay ? d : d.add(Duration(seconds: f.start.second)), allDay: f.allDay);
  }

  /// Android wants a length for a series and an end for anything else. [zone] is kept when it is known, so a series
  /// made elsewhere keeps its hour there.
  static Map<String, Object?> _time(_Facts f, String? zone) {
    final rule = f.rrule;
    final days = daysBetween(f.start, f.end);
    return {
      'start': _ms(f.start, allDay: f.allDay),
      'allDay': f.allDay ? 1 : 0,
      // Null is the zone this phone is in.
      'zone': f.allDay ? 'UTC' : zone,
      'end': rule == null ? _ms(f.allDay && days < 1 ? addDays(f.start, 1) : f.end, allDay: f.allDay) : null,
      'duration': rule == null
          ? null
          : f.allDay
          ? 'P${days < 1 ? 1 : days}D'
          : 'PT${f.end.difference(f.start).inSeconds}S',
      'rule': rule,
    };
  }

  // From the phone

  Future<Map<String, _Seen>> _read(PhoneCalendar cal, DateTime now) async {
    final rows = await store.events(cal.id, addDays(now, -731));
    final changed = <int, List<Map<String, Object?>>>{};
    for (final r in rows) {
      if (r['original'] case final int of) (changed[of] ??= []).add(r);
    }
    final out = <String, _Seen>{};
    for (final r in rows) {
      // 2 is cancelled.
      if (r['status'] == 2 || r['start'] == null) continue;
      final id = r['id']! as int;
      // Someone else's event that guests may not change.
      final theirs = r['organizer'] == 0 && r['guestsModify'] != 1;
      final s = _Seen.read('$id', r, changed[id] ?? const [], fixed: !cal.write || theirs);
      if (s.plain) {
        out[s.key] = s;
        continue;
      }
      // A rule Ember cannot follow: its dates one by one, to look at.
      for (final i in await store.instances(id, addDays(now, -92), addDays(now, 400))) {
        final one = s.onDate(i['start']! as int, i['end']! as int);
        out[one.key] = one;
      }
    }
    return out;
  }
}

/// What both sides can say about an event.
class _Facts {
  _Facts({
    required this.title,
    required this.place,
    required this.notes,
    required this.start,
    required this.end,
    required this.allDay,
    required this.repeat,
    required this.rule,
    required this.skips,
    required this.alerts,
  });

  final String title, place, notes;
  final DateTime start, end;
  final bool allDay;
  final String repeat;
  final String? rule;
  final Set<String> skips;
  final List<int> alerts;

  static _Facts of(Event event) {
    // In another time zone a whole day starts at another hour, which is no change to send.
    final e = _onItsDay(event);
    return _Facts(
      title: e.title,
      place: e.location,
      notes: e.notes,
      start: e.start,
      end: e.end,
      allDay: e.allDay,
      repeat: e.repeat,
      rule: e.rule,
      skips: skipsOf(e),
      alerts: {
        for (final m in [e.remindMinutes, e.remindAgain])
          if (m != null && m >= 0) m,
      }.toList()..sort(),
    );
  }

  /// [atHome], but sure of the day also half the world away, where the nearest midnight can be the next one: a wrong day
  /// would go to the phone's own calendar. An event that still starts at the midnight of its last known day somewhere on
  /// earth was not moved.
  static Event _onItsDay(Event e) {
    if (!e.allDay || e.start == dateOnly(e.start)) return e;
    final near = atHome(e), base = read(_Base.read(e.phoneBase).here);
    if (base == null || !base.allDay) return near;
    DateTime settle(DateTime at, DateTime day, DateTime nearest) {
      final hours = DateTime.utc(day.year, day.month, day.day).difference(at).inHours;
      return hours >= -12 && hours <= 14 ? day : nearest;
    }

    return e.copyWith(start: settle(e.start, base.start, near.start), end: settle(e.end, base.end, near.end));
  }

  static _Facts? read(String text) {
    if (text.isEmpty) return null;
    final j = jsonDecode(text) as List;
    return _Facts(
      title: j[0] as String,
      place: j[1] as String,
      notes: j[2] as String,
      start: DateTime.parse(j[3] as String).toLocal(),
      end: DateTime.parse(j[4] as String).toLocal(),
      allDay: j[5] as bool,
      repeat: j[6] as String,
      rule: j[7] as String?,
      skips: {...(j[8] as List).cast<String>()},
      alerts: (j[9] as List).cast<int>(),
    );
  }

  /// The rule as a calendar storage wants it: until in UTC, or a date alone for whole days.
  late final String? rrule = () {
    final end = RepeatRule.parse(rule);
    final base = switch (repeat) {
      'none' => null,
      'daily' => const RepeatRule(),
      'weekly' => const RepeatRule(freq: 'WEEKLY'),
      'biweekly' => const RepeatRule(freq: 'WEEKLY', interval: 2),
      'monthly' => const RepeatRule(freq: 'MONTHLY'),
      'yearly' => const RepeatRule(freq: 'YEARLY'),
      _ => end,
    };
    if (base == null) return null;
    final open = '${base.ending()}';
    final until = end?.until;
    return [
      open,
      if (end?.count != null) 'COUNT=${end!.count}',
      if (until != null)
        'UNTIL=${allDay ? DateFormat('yyyyMMdd').format(until) : '${DateFormat("yyyyMMdd'T'HHmmss").format(until.toUtc())}Z'}',
    ].join(';');
  }();

  /// A moment reads the same in every time zone, a whole day is a date. Before December 2026 both were kept as the clock
  /// said here, which [read] still understands.
  String _mark(DateTime d) => (allDay ? d : d.toUtc()).toIso8601String();

  @override
  String toString() =>
      jsonEncode([title, place, notes, _mark(start), _mark(end), allDay, repeat, rule, skips.toList()..sort(), alerts]);
}

/// What an event looked like in Ember and on the phone when they last agreed.
class _Base {
  _Base(this.here, this.there);
  final String here, there;

  static _Base read(String? text) {
    if (text == null) return _Base('', '');
    final j = jsonDecode(text) as List;
    return _Base(j[0] as String, j[1] as String);
  }

  @override
  String toString() => jsonEncode([here, there]);
}

/// [Event.uid] of an event that is on the phone: "phone:3:81" is event 81 in Ember's calendar 3, with "@" and a start
/// for one date of a series, and "!" when it can only be looked at.
class _Id {
  _Id(this.calendar, this.key, {this.fixed = false});
  final int calendar;
  final String key;
  final bool fixed;

  static _Id? read(String uid) {
    final m = RegExp(r'^phone:(\d+):(\d+(?:@-?\d+)?)(!?)$').firstMatch(uid);
    return m == null ? null : _Id(int.parse(m[1]!), m[2]!, fixed: m[3] == '!');
  }

  @override
  String toString() => 'phone:$calendar:$key${fixed ? '!' : ''}';
}

/// An event as the phone has it.
class _Seen {
  _Seen({
    required this.key,
    required this.facts,
    required this.zone,
    required this.fixed,
    this.color,
    this.original = false,
    this.plain = true,
    this.skipped = const {},
  });

  final String key;
  final _Facts facts;
  final String? zone;

  /// Can only be looked at.
  final bool fixed;
  final int? color;

  /// One date of a series with a time or name of its own.
  final bool original;

  /// Whether Ember can follow its rule.
  final bool plain;

  /// Dates taken out of the series, with the row that says so.
  final Map<String, int> skipped;

  String uid(int calendarId) => '${_Id(calendarId, key, fixed: fixed)}';

  static DateTime _time(int ms, {required bool allDay}) {
    // Whole seconds, as the database keeps them: the rest would look like a change made here.
    if (!allDay) return DateTime.fromMillisecondsSinceEpoch((ms / 1000).floor() * 1000);
    final d = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    return DateTime(d.year, d.month, d.day);
  }

  _Seen onDate(int start, int end) => _Seen(
    key: '$key@$start',
    zone: zone,
    fixed: true,
    color: color,
    facts: _Facts(
      title: facts.title,
      place: facts.place,
      notes: facts.notes,
      start: _time(start, allDay: facts.allDay),
      end: _time(end, allDay: facts.allDay),
      allDay: facts.allDay,
      repeat: 'none',
      rule: null,
      skips: const {},
      alerts: facts.alerts,
    ),
  );

  static _Seen read(String key, Map<String, Object?> r, List<Map<String, Object?>> changed, {required bool fixed}) {
    final allDay = r['allDay'] == 1;
    final from = r['start']! as int;
    final start = _time(from, allDay: allDay);
    final length = _length(r['duration'] as String?);
    final end = switch (r['end']) {
      final int ms => _time(ms, allDay: allDay),
      _ when allDay => addDays(start, length.inDays < 1 ? 1 : length.inDays),
      _ => start.add(length),
    };
    String? text(String k) {
      final s = (r[k] as String?)?.trim();
      return s == null || s.isEmpty ? null : s;
    }

    final raw = text('rule');
    final plain = text('rdate') == null && text('exrule') == null && (raw == null || _follows(raw));
    final (repeat, rule) = raw == null || !plain ? ('none', null) : _repeat(RepeatRule.parse(raw)!, start);
    final skipped = {
      for (final c in changed)
        if (c['originalStart'] case final int ms) skipKey(_time(ms, allDay: allDay)): c['id']! as int,
    };
    final alerts = {
      for (final m in r['alerts'] is List ? r['alerts']! as List : const [])
        // -1 is "the usual", which only the other app knows.
        if (m is int && m >= 0) m,
    }.toList()..sort();
    return _Seen(
      key: key,
      zone: r['zone'] as String?,
      fixed: fixed,
      color: r['color'] is int ? 0xFF000000 | (r['color']! as int) : null,
      original: r['original'] != null,
      plain: plain,
      skipped: skipped,
      facts: _Facts(
        title: text('title') ?? 'No title',
        place: text('place') ?? '',
        notes: _words(text('notes') ?? ''),
        start: start,
        end: end,
        allDay: allDay,
        repeat: repeat,
        rule: rule,
        skips: {
          ...skipped.keys,
          ..._dates(text('exdate'), allDay: allDay),
        },
        alerts: alerts.take(2).toList(),
      ),
    );
  }

  /// "PT1H30M", "P3600S", "P1D", "P1W".
  static Duration _length(String? s) {
    if (s == null) return const Duration(hours: 1);
    int n(String unit) => int.parse(RegExp('(\\d+)$unit').firstMatch(s)?.group(1) ?? '0');
    return Duration(days: n('D') + 7 * n('W'), hours: n('H'), minutes: n('M'), seconds: n('S'));
  }

  /// Whether [RepeatRule] knows everything in this rule.
  static bool _follows(String raw) {
    final rule = RepeatRule.parse(raw);
    if (rule == null || raw.contains('\n')) return false;
    final upper = raw.toUpperCase();
    if (RegExp('BYHOUR|BYMINUTE|BYSECOND|BYYEARDAY|BYWEEKNO').hasMatch(upper)) return false;
    // Every other week depends on which day a week starts.
    final week = RegExp('WKST=([A-Z]{2})').firstMatch(upper)?.group(1) ?? 'MO';
    return week == 'MO' || rule.freq != 'WEEKLY' || rule.interval == 1 || rule.days.length < 2;
  }

  /// The plain repeats by their name, so they read the same as ones made in Ember.
  static (String, String?) _repeat(RepeatRule r, DateTime start) {
    final end = r.endPart.isEmpty ? null : r.endPart;
    final ownDay = r.days.length == 1 && r.days.single == (0, start.weekday);
    if (r.positions.isNotEmpty) return ('custom', '$r');
    final bare = r.days.isEmpty && r.monthDays.isEmpty && r.months.isEmpty;
    return switch ((r.freq, r.interval)) {
      ('DAILY', 1) when bare => ('daily', end),
      ('WEEKLY', 1) when bare || ownDay && r.months.isEmpty => ('weekly', end),
      ('WEEKLY', 2) when bare || ownDay && r.months.isEmpty => ('biweekly', end),
      ('MONTHLY', 1) when start.day <= 28 && (bare || _only(r, start)) => ('monthly', end),
      ('YEARLY', 1) when start.day <= 28 && (bare || _only(r, start)) => ('yearly', end),
      _ => ('custom', '$r'),
    };
  }

  /// Names nothing but the day it starts on.
  static bool _only(RepeatRule r, DateTime start) =>
      r.days.isEmpty &&
      (r.monthDays.isEmpty || listEquals(r.monthDays, [start.day])) &&
      (r.months.isEmpty || r.freq == 'YEARLY' && listEquals(r.months, [start.month]));

  /// Dates in an EXDATE: "20261212T170000Z,20261219T170000Z", perhaps with a zone in front.
  static Iterable<String> _dates(String? s, {required bool allDay}) sync* {
    for (final one in (s ?? '').split(RegExp(r'[,\n]'))) {
      final d = DateTime.tryParse(one.split(RegExp('[;:]')).last.trim());
      if (d != null) yield skipKey(allDay ? DateTime(d.year, d.month, d.day) : d.toLocal());
    }
  }

  /// Google keeps notes as a web page when they have a link or a list in them.
  static String _words(String s) {
    if (!RegExp(r'<(br|p|a|b|i|u|div|span|ul|ol|li|html)[\s/>]', caseSensitive: false).hasMatch(s)) return s;
    return s
        .replaceAll(RegExp(r'<br\s*/?>|</p>|</div>|</li>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<li[^>]*>', caseSensitive: false), '• ')
        .replaceAll(RegExp('<[^>]*>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }
}
