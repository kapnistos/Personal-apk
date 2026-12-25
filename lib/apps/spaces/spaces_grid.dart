import 'dart:async';
import 'dart:convert';
import 'dart:ui' show lerpDouble;

import 'package:drift/drift.dart' show BooleanExpressionOperators, NullsOrder, OrderingTerm, TableInfo;
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../ai/ai_widgets.dart' show aiColor;
import '../calendar/calendar_model.dart';
import '../made/made_builder.dart';
import '../made/made_card.dart';
import '../made/made_model.dart';
import '../made/made_page.dart';
import '../made/made_runner.dart';
import 'my_spaces.dart';
import 'pins.dart';
import 'space_page.dart';

/// One card: an app Ember made, or a space.
class SpaceCard {
  const SpaceCard({
    required this.id,
    required this.title,
    required this.icon,
    required this.color,
    this.text = '',
    this.card,
    this.at,
    this.built = true,
  });

  /// "made:UID" or "space:ID", the same id the menu and Home use.
  final String id;
  final String title;
  final IconData icon;
  final Color color;

  /// A line under the title.
  final String text;
  final MadeCard? card;

  /// When something in it last changed.
  final DateTime? at;
  final bool built;

  bool get isMade => id.startsWith('made:');
  String get uid => id.substring(5);
  int get spaceId => int.parse(id.substring(6));
}

/// Every card, kept current. The order is fixed, newest app first and then the spaces, so a card is always found
/// where it was; only the owner moves it.
Stream<List<SpaceCard>> watchSpaceCards(AppDatabase db, {DateTime Function() clock = DateTime.now}) {
  final tables = <TableInfo>{db.madeApps, db.madeData, db.spaces, db.spaceItems, db.todos, db.events, db.calendars};
  return db
      // Streams with the same text are one stream to the database, whatever they read from, so each needs its own.
      .customSelect("SELECT 'spaces grid'", readsFrom: tables)
      .watch()
      .asyncMap((_) async => [...await _madeCards(db), ...await _spaceCards(db, clock())]);
}

/// Rows from before dates were kept have a stand-in of 0 or 1.
DateTime? _changed(int ms) => ms < 100000 ? null : DateTime.fromMillisecondsSinceEpoch(ms);

Object? _json(String? s) {
  try {
    return s == null ? null : jsonDecode(s);
  } catch (_) {
    return null;
  }
}

Future<List<SpaceCard>> _madeCards(AppDatabase db) async {
  // Without the pages themselves, which are long.
  final rows = await db.customSelect('''
SELECT a.uid, a.name, a.description, a.icon, a.color, a.html <> '' AS built,
  (SELECT value FROM made_data WHERE path = 'd:' || a.uid || '/$madeStatusKey') AS status,
  (SELECT value FROM made_data WHERE path = 'd:' || a.uid || '/$madeCardKey') AS card,
  MAX(a.modified, COALESCE((SELECT MAX(modified) FROM made_data WHERE app = a.uid), 0)) AS at
FROM made_apps a ORDER BY a.position DESC, a.created_at DESC''').get();
  return [
    for (final r in rows)
      SpaceCard(
        id: 'made:${r.read<String>('uid')}',
        title: r.read<String>('name'),
        icon: madeIcon(r.read<String>('icon')),
        color: Color(r.read<int>('color')),
        text: switch (_json(r.read<String?>('status'))) {
          final String s when s.isNotEmpty => s,
          _ => r.read<String>('description'),
        },
        card: MadeCard.read(_json(r.read<String?>('card'))),
        at: _changed(r.read<int>('at')),
        built: r.read<bool>('built'),
      ),
  ];
}

Future<List<SpaceCard>> _spaceCards(AppDatabase db, DateTime now) async {
  final spaces = (await db.allSpaces().get()).where(spaceShown).toList();
  if (spaces.isEmpty) return const [];
  final today = dateOnly(now), to = addDays(today, 60);
  final calendars = {for (final c in await db.allCalendars().get()) c.id: c};
  final own = {for (final s in spaces) ?s.calendarId};
  final coming = expand(
    [
      for (final e in await db.eventsBetween(today, to).get())
        if (own.contains(e.calendarId)) e,
    ],
    calendars,
    today,
    to,
  ).where((o) => o.end.isAfter(now)).toList()..sort((a, b) => a.start.compareTo(b.start));
  final ages = {
    for (final r in await db.customSelect('''
SELECT s.id, MAX(s.modified,
  COALESCE((SELECT MAX(modified) FROM space_items WHERE space_id = s.id), 0),
  COALESCE((SELECT MAX(modified) FROM todos WHERE space_id = s.id), 0)) AS at
FROM spaces s''').get())
      r.read<int>('id'): _changed(r.read<int>('at')),
  };
  String count(int n, String one, String more) => '$n ${n == 1 ? one : more}';
  final out = <SpaceCard>[];
  // One question for all spaces, and only the lines a card shows: a big space holds whole notes.
  final tasks = <int, List<Todo>>{};
  for (final t
      in await (db.select(db.todos)
            ..where((t) => t.spaceId.isIn([for (final s in spaces) s.id]) & t.done.equals(false))
            ..orderBy([
              (t) => OrderingTerm(expression: t.due, nulls: NullsOrder.last),
              (t) => OrderingTerm.desc(t.createdAt),
            ]))
          .get()) {
    (tasks[t.spaceId!] ??= []).add(t);
  }
  final saved = <int, (int, List<String>)>{};
  for (final r in await db.customSelect('''
SELECT space_id, total, CASE WHEN title = '' THEN substr(ltrim(body, char(32, 10, 13, 9)), 1, 200) ELSE title END AS line
FROM (SELECT space_id, title, body, COUNT(*) OVER (PARTITION BY space_id) AS total,
  ROW_NUMBER() OVER (PARTITION BY space_id ORDER BY pinned DESC, updated_at DESC) AS place FROM space_items)
WHERE place <= 3 ORDER BY space_id, place''').get()) {
    (saved[r.read<int>('space_id')] ??= (r.read<int>('total'), [])).$2.add(r.read<String>('line').trim());
  }
  for (final s in spaces) {
    final open = tasks[s.id] ?? const <Todo>[];
    final (itemCount, lines) = saved[s.id] ?? (0, const <String>[]);
    final dates = coming.where((o) => s.calendarId != null && o.event.calendarId == s.calendarId).toList();
    // What is coming first, then what is open, then what was saved last.
    final rows = [
      for (final o in dates.take(2)) (text: o.event.title, value: _when(o, today), done: null),
      for (final t in open.take(3)) (text: t.title, value: t.due == null ? '' : _day(t.due!, today), done: false),
      for (final text in lines)
        if (text.isNotEmpty) (text: text.split('\n').first, value: '', done: null),
    ];
    final totals = [
      if (dates.isNotEmpty) count(dates.length, 'date', 'dates'),
      if (open.isNotEmpty) count(open.length, 'task', 'tasks'),
      if (itemCount > 0) '$itemCount saved',
    ];
    out.add(
      SpaceCard(
        id: 'space:${s.id}',
        title: s.name,
        icon: mySpaceIcon(s.icon),
        color: Color(s.color),
        text: totals.isEmpty ? 'Dates, tasks, notes and links' : totals.join(' · '),
        card: rows.isEmpty ? null : MadeCard(rows: rows.take(3).toList()),
        at: ages[s.id],
      ),
    );
  }
  return out;
}

String _when(Occurrence o, DateTime today) {
  final day = dateOnly(o.start);
  return !o.allDay && day == today ? DateFormat.Hm().format(o.start) : _day(day, today);
}

String _day(DateTime d, DateTime today) => switch (daysBetween(today, dateOnly(d))) {
  < 0 => 'Late',
  0 => 'Today',
  1 => 'Tomorrow',
  < 7 => DateFormat.E().format(d),
  _ => DateFormat('d MMM').format(d),
};

/// Made apps and spaces as cards, two or three next to each other, the pinned ones first.
class SpacesGrid extends StatefulWidget {
  const SpacesGrid({super.key});

  @override
  State<SpacesGrid> createState() => _SpacesGridState();
}

class _SpacesGridState extends State<SpacesGrid> with SingleTickerProviderStateMixin {
  /// What was there at the last look. Cards grow in only when they are new, not each time the page opens.
  Set<String>? _known;

  final _keys = <String, GlobalKey>{};

  /// The order on screen, and while a card is held, the order it would leave.
  List<String> _ids = const [];
  _Held? _held;
  late final _landing = AnimationController(vsync: this);

  @override
  void initState() {
    super.initState();
    WebMadeRunner.warmUp();
  }

  @override
  void dispose() {
    _held?.leave();
    _landing.dispose();
    super.dispose();
  }

  Rect? _rectOf(String id) {
    final box = _keys[id]?.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
  }

  /// Holding a card lifts it. Moving it then changes the order; letting go where it was opens its menu.
  void _lift(SpaceCard card, Offset finger) {
    final rect = _rectOf(card.id);
    if (rect == null || _held != null) return;
    unawaited(HapticFeedback.mediumImpact());
    final overlay = Overlay.of(context, rootOverlay: true);
    final origin = (overlay.context.findRenderObject()! as RenderBox).localToGlobal(Offset.zero);
    final pinned = pinnedSpaces(context.settingsOnce).contains(card.id);
    final held = _Held(card.id, rect, finger);
    final scroll = Scrollable.maybeOf(context);
    held.scroller = scroll == null
        ? null
        : EdgeDraggingAutoScroller(scroll, velocityScalar: 30, onScrollViewScrolled: () => _drag(held.finger));
    held.entry = OverlayEntry(
      builder: (_) => ValueListenableBuilder(
        valueListenable: held.at,
        builder: (_, at, child) => Positioned(
          left: at.left - origin.dx,
          top: at.top - origin.dy,
          width: at.width,
          height: at.height,
          child: child!,
        ),
        child: IgnorePointer(
          child: _Lifted(
            landing: _landing,
            child: _Card(card, pinned: pinned),
          ),
        ),
      ),
    );
    _landing.value = 0;
    overlay.insert(held.entry!);
    setState(() => _held = held);
  }

  void _drag(Offset finger) {
    final h = _held;
    if (h == null || h.dropped) return;
    h.finger = finger;
    if (!h.moved && (finger - h.start).distance < 10) return;
    h.moved = true;
    h.at.value = (finger - h.grab) & h.at.value.size;
    h.scroller?.startAutoScrollIfNecessary(h.at.value);
    final now = DateTime.now();
    // The others are still sliding to their new places.
    if (now.isBefore(h.calm)) return;
    final pins = pinnedSpaces(context.settingsOnce);
    final over = _ids
        .where((id) => id != h.id && pins.contains(id) == pins.contains(h.id))
        .where((id) => _rectOf(id)?.contains(finger) ?? false)
        .firstOrNull;
    if (over == h.over) return;
    h.over = over;
    if (over == null) return;
    h.calm = now.add(const Duration(milliseconds: 180));
    final to = _ids.indexOf(over);
    unawaited(HapticFeedback.selectionClick());
    setState(
      () => _ids = [..._ids]
        ..remove(h.id)
        ..insert(to, h.id),
    );
  }

  /// Lands the card where it belongs, at the speed the finger had.
  Future<void> _drop({bool cancelled = false, Offset speed = Offset.zero}) async {
    final h = _held;
    if (h == null || h.dropped) return;
    h.dropped = true;
    h.scroller?.stopAutoScroll();
    if (h.moved) unawaited(saveSpaceOrder(context.settingsOnce, _ids));
    final from = h.at.value, home = _rectOf(h.id) ?? from;
    final x = SpringSimulation(Motion.spring, from.left - home.left, 0, speed.dx);
    final y = SpringSimulation(Motion.spring, from.top - home.top, 0, speed.dy);
    void follow() {
      // Its place can still be moving too.
      final to = _rectOf(h.id) ?? home;
      final seconds = (_landing.lastElapsedDuration ?? Duration.zero).inMicroseconds / Duration.microsecondsPerSecond;
      h.at.value = _landing.isCompleted ? to : to.shift(Offset(x.x(seconds), y.x(seconds)));
    }

    if (!Motion.reduced(context)) {
      // Long enough for the spring to come to rest; a card that never left its place only has to settle.
      _landing.duration = h.moved ? const Duration(milliseconds: 420) : Motion.press;
      _landing.addListener(follow);
      await _landing.forward(from: 0).orCancel.catchError((_) {});
      _landing.removeListener(follow);
    }
    h.leave();
    if (!mounted) return;
    setState(() => _held = null);
    final card = _keys[h.id]?.currentContext;
    final now = _cards[h.id];
    if (!h.moved && !cancelled && now != null && card != null && card.mounted) await _Card.menu(card, now, h.finger);
  }

  Map<String, SpaceCard> _cards = const {};

  /// The same for someone who cannot drag.
  void _step(String id, int by) {
    final pins = pinnedSpaces(context.settingsOnce);
    final at = _ids.indexOf(id), to = at + by;
    if (to < 0 || to >= _ids.length || pins.contains(_ids[to]) != pins.contains(id)) return;
    final next = [..._ids]
      ..removeAt(at)
      ..insert(to, id);
    unawaited(saveSpaceOrder(context.settingsOnce, next));
  }

  @override
  Widget build(BuildContext context) => WatchBuilder<List<SpaceCard>>(
    watch: () => watchSpaceCards(context.db),
    builder: (context, snap) {
      final all = snap.data;
      if (all == null) return const SizedBox(height: 240);
      final settings = context.settings;
      final pins = pinnedSpaces(settings);
      final byId = _cards = {for (final c in all) c.id: c};
      // While a card is held, the order is the one under the finger.
      if (_held == null) {
        _ids = arrangeSpaces(settings, [...byId.keys]);
      } else if (!setEquals(_ids.toSet(), byId.keys.toSet())) {
        _ids = [...byId.keys.where((id) => !_ids.contains(id)), ..._ids.where(byId.containsKey)];
      }
      _keys.removeWhere((id, _) => !byId.containsKey(id));
      final before = _known;
      _known = byId.keys.toSet();
      if (byId.isEmpty) {
        return EmptyState(
          icon: Icons.dashboard_customize_rounded,
          title: 'Nothing here yet',
          message: 'A space keeps the dates, tasks and notes of one thing together, like a course or a trip.',
          action: OutlinedButton(onPressed: () => addToSpaces(context), child: const Text('Make a space')),
        );
      }
      return LayoutBuilder(
        builder: (context, box) => Masonry(
          columns: box.maxWidth < 560 ? 2 : 3,
          children: [
            for (final c in _ids.map((id) => byId[id]!))
              Appear(
                key: ValueKey(c.id),
                play: before != null && !before.contains(c.id),
                child: Opacity(
                  key: _keys[c.id] ??= GlobalKey(),
                  opacity: _held?.id == c.id ? 0 : 1,
                  child: _Card(
                    c,
                    pinned: pins.contains(c.id),
                    onLift: (at) => _lift(c, at),
                    onDrag: _drag,
                    onDrop: _drop,
                    onStep: (by) => _step(c.id, by),
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}

/// A card the owner is holding.
class _Held {
  _Held(this.id, Rect rect, this.start) : finger = start, grab = start - rect.topLeft, at = ValueNotifier(rect);
  final String id;
  final Offset start;
  Offset finger;

  /// Where on the card the finger is.
  final Offset grab;
  final ValueNotifier<Rect> at;
  OverlayEntry? entry;
  EdgeDraggingAutoScroller? scroller;
  bool moved = false;
  bool dropped = false;

  /// The card it last changed places with. It has to leave that one first, or two cards of different heights would
  /// keep swapping.
  String? over;
  DateTime calm = DateTime(0);

  void leave() {
    scroller?.stopAutoScroll();
    entry?.remove();
    entry?.dispose();
    entry = null;
  }
}

/// A little larger and above the rest while it is held, and back to normal as it lands.
class _Lifted extends StatelessWidget {
  const _Lifted({required this.landing, required this.child});
  final Animation<double> landing;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: Motion.press,
    curve: Motion.out,
    child: child,
    builder: (context, up, child) => AnimatedBuilder(
      animation: landing,
      child: child,
      builder: (context, child) {
        final t = up * (1 - Motion.out.transform(landing.value));
        final p = Palette.of(context);
        return Transform.scale(
          scale: Motion.reduced(context) ? 1 : lerpDouble(1, 1.04, t),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: p.line.withValues(alpha: t)),
            ),
            child: Material(type: MaterialType.transparency, child: child),
          ),
        );
      },
    ),
  );
}

class _Card extends StatelessWidget {
  const _Card(this.card, {required this.pinned, this.onLift, this.onDrag, this.onDrop, this.onStep});
  final SpaceCard card;
  final bool pinned;
  final ValueChanged<Offset>? onLift;
  final ValueChanged<Offset>? onDrag;
  final void Function({bool cancelled, Offset speed})? onDrop;
  final ValueChanged<int>? onStep;

  void _open(BuildContext context) => openFromCard<void>(
    context,
    (_) => card.isMade
        ? MadeAppPage(
            uid: card.uid,
            title: card.title,
            icon: card.built ? card.icon : null,
            color: card.built ? card.color : null,
          )
        : SpacePage(spaceId: card.spaceId),
  );

  static Future<void> menu(BuildContext context, SpaceCard card, Offset at) async {
    final pinned = pinnedSpaces(context.settingsOnce).contains(card.id);
    final overlay = Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    PopupMenuItem<String> item(String value, IconData icon, String text) => PopupMenuItem(
      value: value,
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 12),
          Flexible(child: Text(text)),
        ],
      ),
    );
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(at & Size.zero, Offset.zero & overlay.size),
      items: [
        pinned ? item('pin', Icons.push_pin_rounded, 'Unpin') : item('pin', Icons.push_pin_outlined, 'Pin to the top'),
        if (card.isMade && card.built) item('change', Icons.auto_awesome_rounded, 'Change this app'),
        item('edit', Icons.edit_rounded, card.isMade ? 'Name and icon' : 'Edit'),
        if (card.isMade) item('delete', Icons.delete_outline_rounded, 'Delete'),
      ],
    );
    if (choice == null || !context.mounted) return;
    final db = context.db;
    if (choice == 'pin') return togglePin(context.settingsOnce, card.id);
    if (!card.isMade) {
      final space = (await db.allSpaces().get()).where((s) => s.id == card.spaceId).firstOrNull;
      if (space != null && context.mounted) await editSpace(context, space: space);
      return;
    }
    if (choice == 'change') {
      await askMadeChange(context, card.uid);
      return;
    }
    final app = await db.madeApp(card.uid);
    if (app == null || !context.mounted) return;
    await (choice == 'edit' ? editMadeApp(context, app) : deleteMade(context, app));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Offset? finger;
    return ListenableBuilder(
      listenable: MadeBuilds.instance,
      builder: (context, _) {
        final job = card.isMade ? MadeBuilds.instance.job(card.uid) : null;
        final building = !card.built && (job?.running ?? false);
        final line = building
            ? ''
            : !card.built
            ? (job == null ? 'Not finished' : 'It could not be built')
            : (job?.running ?? false)
            ? 'Changing it…'
            : card.text;
        final Widget preview = building
            ? _Cover(
                key: const ValueKey('building'),
                color: aiColor,
                icon: Icons.auto_awesome_rounded,
                text: job!.stage.label,
              )
            : card.card == null
            ? _Cover(key: const ValueKey('cover'), color: card.color, icon: card.icon)
            : CardPreview(key: const ValueKey('card'), card: card.card!, color: card.color);
        return Semantics(
          button: true,
          label: [card.title, if (pinned) 'pinned', if (building) job!.stage.label else line].join(', '),
          onTap: () => _open(context),
          onLongPress: () => menu(context, card, _middle(context)),
          customSemanticsActions: onStep == null
              ? null
              : {
                  const CustomSemanticsAction(label: 'Move earlier'): () => onStep!(-1),
                  const CustomSemanticsAction(label: 'Move later'): () => onStep!(1),
                },
          excludeSemantics: true,
          child: Press(
            scale: 0.97,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _open(context),
              onLongPressStart: (d) => onLift?.call(d.globalPosition),
              onLongPressMoveUpdate: (d) => onDrag?.call(d.globalPosition),
              onLongPressEnd: (d) => onDrop?.call(speed: d.velocity.pixelsPerSecond),
              onLongPressCancel: () => onDrop?.call(cancelled: true),
              onSecondaryTapDown: (d) => finger = d.globalPosition,
              onSecondaryTap: () => menu(context, card, finger ?? _middle(context)),
              child: DecoratedBox(
                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(22)),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: 20,
                        child: Row(
                          children: [
                            Icon(card.icon, size: 15, color: building ? p.muted : card.color),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                card.at == null ? '' : shortAge(card.at!),
                                maxLines: 1,
                                style: TextStyle(fontSize: 12.5, color: p.muted),
                              ),
                            ),
                            SwapFade(
                              child: pinned
                                  ? Icon(Icons.push_pin_rounded, key: const ValueKey(true), size: 15, color: p.muted)
                                  : const SizedBox.square(key: ValueKey(false), dimension: 15),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      MakeRoom(
                        child: SwapFade(alignment: Alignment.topCenter, child: preview),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        card.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 16, height: 1.25, fontWeight: FontWeight.w600, color: p.ink),
                      ),
                      if (line.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          line,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13.5, height: 1.3, color: p.muted),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  static Offset _middle(BuildContext context) {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(box.size.center(Offset.zero));
  }
}

/// Stands in for a preview: the icon on a tint of its colour. With [text] it says what is going on and breathes.
class _Cover extends StatelessWidget {
  const _Cover({super.key, required this.color, required this.icon, this.text});
  final Color color;
  final IconData icon;
  final String? text;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final glyph = Icon(icon, size: 30, color: dark ? Color.lerp(color, p.ink, 0.2)! : color);
    return Container(
      constraints: const BoxConstraints(minHeight: 92),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: dark ? 0.2 : 0.13), p.raised),
        borderRadius: BorderRadius.circular(14),
      ),
      alignment: Alignment.center,
      child: text == null
          ? glyph
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Breathe(child: glyph),
                const SizedBox(height: 8),
                SwapFade(
                  child: Text(
                    text!,
                    key: ValueKey(text),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, height: 1.25, color: p.ink),
                  ),
                ),
              ],
            ),
    );
  }
}

/// Asks what to add: an app Ember builds, or a space.
Future<void> addToSpaces(BuildContext context) async {
  if (!context.settingsOnce.aiEnabled) return editSpace(context);
  final choice = await showSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (id, icon, title, text) in const [
              ('app', Icons.auto_awesome_rounded, 'New app', 'Describe it and Ember builds it'),
              ('space', Icons.dashboard_customize_rounded, 'New space', 'Group notes, plans, dates and links'),
            ])
              Press(
                child: ListTile(
                  leading: AppGlyph(icon: icon, color: id == 'app' ? aiColor : Palette.of(ctx).muted, size: 40),
                  title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(text),
                  onTap: () => Navigator.pop(ctx, id),
                ),
              ),
          ],
        ),
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  await (choice == 'app' ? newMadeApp(context) : editSpace(context));
}
