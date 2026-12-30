import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../apps/calendar/calendar_model.dart';
import '../apps/todo/todo_page.dart' show isTodayTask;
import '../apps/wallet/insights.dart' show monthSpendPlan, spentSoFar, spendTargetKey;
import '../core/db/database.dart';
import '../core/format.dart';
import '../core/reminder_queue.dart';
import '../core/settings.dart';
import 'glance_widgets.dart';
import 'list_widgets.dart';

/// One line on the widget: a bold title and a quieter line under it.
typedef WidgetLine = ({String title, String sub});

/// What the "Today" home screen widget shows, worked out in the app and drawn by Android.
@immutable
class TodayWidgetData {
  const TodayWidgetData({
    required this.locked,
    required this.events,
    required this.money,
    required this.tasks,
    this.due = const [],
    this.lists = const {},
    required this.builtAt,
  });

  /// With the app lock on, the home screen shows no personal details, only a way into Ember.
  final bool locked;

  /// Today's timed events still to come, soonest first. Android drops the ones that have started by the time
  /// it draws, so the widget stays right between updates.
  final List<({String title, String sub, DateTime at})> events;
  final WidgetLine money;
  final WidgetLine tasks;

  /// The tasks due today, by sync id, so they can be ticked off there. The id here is what a reminder knows it by.
  final List<({String gid, int id, String title})> due;
  final DateTime builtAt;

  /// What the other widgets show (see [buildListWidgets] and [buildGlanceWidgets]).
  final Map<String, Object?> lists;

  Map<String, Object?> toJson() => {
    'locked': locked,
    'built': builtAt.millisecondsSinceEpoch,
    'day': dateOnly(builtAt).millisecondsSinceEpoch,
    'events': [
      for (final e in events) {'t': e.title, 's': e.sub, 'at': e.at.millisecondsSinceEpoch},
    ],
    'free': 'Rest of day free',
    'money': {'t': money.title, 's': money.sub},
    'tasks': {'t': tasks.title, 's': tasks.sub},
    // Absent when locked, so nothing can be ticked off either.
    if (!locked)
      'todo': [
        for (final t in due) {'id': t.gid, 'n': t.id, 't': t.title},
      ],
    if (!locked) ...lists,
  };
}

String _whole(int cents, String currency, {required bool hidden}) =>
    hidden ? '••••' : NumberFormat.simpleCurrency(name: currency, decimalDigits: 0).format(cents / 100);

/// The same three lines as the card on Home: what is next today, money for the month and tasks due today.
Future<TodayWidgetData> buildTodayWidget(
  AppDatabase db, {
  required Map<String, String> settings,
  required bool locked,
  DateTime? now,
}) async {
  final n = now ?? DateTime.now();
  if (locked) {
    return TodayWidgetData(
      locked: true,
      events: const [],
      money: (title: 'Monthly spending', sub: 'Open Ember to see'),
      tasks: (title: 'Tasks', sub: 'Open Ember to see'),
      builtAt: n,
    );
  }
  final today = dateOnly(n);
  final tomorrow = addDays(today, 1);
  final hidden = settings[hideAmountsKey] == 'on';
  final currency = settings['currency'] ?? 'EUR';

  final cals = {for (final c in await db.allCalendars().get()) c.id: c};
  final occ = expand(
    await db.eventsBetween(today, tomorrow).get(),
    cals,
    today,
    tomorrow,
  ).where((o) => !o.allDay && o.start.isAfter(n)).toList()..sort((a, b) => a.start.compareTo(b.start));
  final events = [
    // All of today's, so a redraw late in a busy day still finds the next one.
    for (final o in occ.take(40))
      (
        title: o.event.title.trim().isEmpty ? 'Event' : o.event.title.trim(),
        sub: '${DateFormat.Hm().format(o.start)}${o.event.location.isEmpty ? '' : ' · ${o.event.location}'}',
        at: o.start,
      ),
  ];

  final month = DateTime(n.year, n.month);
  final monthEnd = DateTime(n.year, n.month + 1);
  final entries = await (db.select(
    db.entries,
  )..where((e) => e.date.isBiggerOrEqualValue(month) & e.date.isSmallerThanValue(monthEnd))).get();
  final spent = spentSoFar(entries, n);
  final target = int.tryParse(settings[spendTargetKey] ?? '');
  final String moneySub;
  if (target == null || target <= 0) {
    moneySub = '${_whole(spent, currency, hidden: hidden)} · Spent';
  } else {
    final plan = monthSpendPlan(
      target: target,
      monthEntries: entries,
      subs: await db.select(db.subscriptions).get(),
      now: n,
    );
    moneySub = '${_whole(plan.left.abs(), currency, hidden: hidden)} · ${plan.over ? 'Over target' : 'To spend'}';
  }

  // In the order Home's card uses (the To-do list's order), so both name the same task.
  final due =
      (await (db.select(db.todos)..orderBy([
                (t) => OrderingTerm.asc(t.done),
                (t) => OrderingTerm(expression: t.due, nulls: NullsOrder.last),
                (t) => OrderingTerm.desc(t.important),
                (t) => OrderingTerm.desc(t.createdAt),
              ]))
              .get())
          .where((t) => isTodayTask(t, now: n))
          .toList();
  final gids = {
    for (final r in await db.customSelect('SELECT id, gid FROM todos WHERE done = 0 AND gid IS NOT NULL').get())
      r.read<int>('id'): r.read<String>('gid'),
  };
  return TodayWidgetData(
    locked: false,
    events: events,
    money: (title: 'Monthly spending', sub: moneySub),
    tasks: (
      title: due.isEmpty ? 'Tasks' : due.first.title,
      sub: due.isEmpty ? 'Nothing due today' : '${due.length} due today',
    ),
    // Enough to keep ticking while Ember stays closed.
    due: [
      for (final t in due.take(30))
        if (gids[t.id] case final gid?) (gid: gid, id: t.id, title: t.title),
    ],
    lists: {...await buildListWidgets(db, n), ...await buildGlanceWidgets(db, settings, n)},
    builtAt: n,
  );
}

/// Keeps the Android widgets up to date: "Today", and with it all others. It only sends something when what they show has
/// changed.
class TodayWidget {
  TodayWidget._();

  static const channel = reminderChannel;
  static bool? debugOverrideAndroid;
  static String? _last;
  static Timer? _later;

  static bool get _here => debugOverrideAndroid ?? (!kIsWeb && Platform.isAndroid);

  /// Works the widget out again a moment from now, so a burst of changes sends one update.
  static void refreshSoon(AppDatabase db, AppSettings settings, {bool Function()? locked}) {
    if (!_here) return;
    _later?.cancel();
    _later = Timer(const Duration(seconds: 2), () => refresh(db, settings, locked: locked));
  }

  static Future<void> refresh(AppDatabase db, AppSettings settings, {bool Function()? locked}) async {
    if (!_here) return;
    try {
      final data = await buildTodayWidget(db, settings: await db.readSettings(), locked: locked?.call() ?? false);
      final map = data.toJson()..remove('built');
      final key = jsonEncode(map);
      if (key == _last) return;
      await channel.invokeMethod<void>('update', jsonEncode(data.toJson()));
      _last = key;
    } catch (e) {
      debugPrint('Today widget: $e');
    }
  }

  static Future<void>? _ticking;

  /// Does what was ticked off (or undone) on the widget or answered on a reminder. At start, on coming back, and when
  /// the phone says so. Returns whether there was anything.
  static Future<bool> takeTicks(AppDatabase db, AppSettings settings, {bool Function()? locked}) async {
    if (!_here) return false;
    // One at a time, so a repeating task is never finished twice.
    final before = _ticking;
    final mine = Completer<void>();
    _ticking = mine.future;
    await before;
    try {
      final raw = await channel.invokeMethod<String>('ticks');
      final ticks = [for (final t in jsonDecode(raw ?? '[]') as List) (t as Map).cast<String, Object?>()];
      if (ticks.isEmpty) return false;
      var upTo = 0;
      for (final t in ticks) {
        await doTick(db, t);
        upTo = max(upTo, (t['at'] as num).toInt());
      }
      // The new lines first: a tick is only forgotten once the task is out of them.
      await refresh(db, settings, locked: locked);
      await channel.invokeMethod<void>('ticksDone', upTo);
      return true;
    } catch (e) {
      debugPrint('Widget ticks: $e');
      return false;
    } finally {
      mine.complete();
    }
  }

  /// Opens the page a tapped widget row asked for: at start, and whenever one is tapped while Ember runs.
  static void listenOpen(void Function(String page) open, {void Function()? onTick, void Function()? onClock}) {
    if (!_here) return;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onOpen') await _takeOpen(open);
      if (call.method == 'onTick') onTick?.call();
      if (call.method == 'onClock') onClock?.call();
      return null;
    });
    unawaited(_takeOpen(open));
  }

  static Future<void> _takeOpen(void Function(String page) open) async {
    try {
      final page = await channel.invokeMethod<String>('takeOpen');
      if (page != null && page.isNotEmpty) open(page);
    } catch (_) {}
  }

  @visibleForTesting
  static void debugReset() {
    _last = null;
    _later?.cancel();
    _later = null;
  }
}
