import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/finance/forecast.dart' show DetectedRecurring, RecurringCadenceX;
import '../../core/finance/subscription_insights.dart';
import '../../core/format.dart';
import '../../core/live_column.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../../shell/shell.dart' show aboveBar;
import 'accounts_page.dart';
import 'savings_page.dart' show confirmDelete;
import 'wallet_logic.dart';
import 'wallet_model.dart';

import 'package:hub/core/snack.dart';

class SubscriptionsPage extends StatefulWidget {
  const SubscriptionsPage({super.key});

  @override
  State<SubscriptionsPage> createState() => _SubscriptionsPageState();
}

class _SubscriptionsPageState extends State<SubscriptionsPage> {
  final _streams = <StreamSubscription<Object?>>[];
  List<Subscription>? _subs;
  List<Entry> _entries = const [];
  Map<int, String> _gids = const {};
  String? _trialsRaw;
  String? _hiddenRaw;

  // Worked out when the data changes, never in build.
  SubscriptionInsights _insights = SubscriptionInsights.empty;
  Map<int, PriceChange> _changes = const {};
  List<BillDay> _bills = const [];
  DateTime _today = dateOnly(DateTime.now());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final settings = context.settings;
    if (_streams.isEmpty) {
      final db = context.db;
      final now = DateTime.now();
      _streams.addAll([
        db.watchSubscriptions().listen((v) {
          _subs = v;
          _recompute();
        }),
        // A year and a bit, for price history and for spotting repeats.
        whileShown(context, db.watchEntries(addMonths(dateOnly(now), -13), addDays(dateOnly(now), 1))).listen((v) {
          _entries = v;
          _recompute();
        }),
        watchSubscriptionGids(db).listen((v) {
          _gids = v;
          _recompute();
        }),
      ]);
    }
    final trials = settings.raw(trialsKey), hidden = settings.raw(hiddenRecurringKey);
    if (trials != _trialsRaw || hidden != _hiddenRaw) {
      _trialsRaw = trials;
      _hiddenRaw = hidden;
      _recompute();
    }
  }

  @override
  void dispose() {
    for (final s in _streams) {
      s.cancel();
    }
    super.dispose();
  }

  void _recompute() {
    final subs = _subs;
    if (subs == null || !mounted) return;
    final now = DateTime.now();
    final history = <int, List<Entry>>{};
    for (final e in _entries) {
      if (e.subscriptionId != null) (history[e.subscriptionId!] ??= []).add(e);
    }
    setState(() {
      _today = dateOnly(now);
      _bills = billCalendar(subs, now);
      _changes = {for (final s in subs) s.id: ?priceChangeOf(s.amountCents, history[s.id] ?? const [])};
      _insights = buildSubscriptionInsights(
        subs: subs,
        entries: _entries,
        now: now,
        trials: parseTrials(_trialsRaw),
        gids: _gids,
        hidden: parseHiddenRecurring(_hiddenRaw),
      );
    });
  }

  Future<void> _setActive(Subscription s, bool active) async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    await db.saveSubscription(s.toCompanion(false).copyWith(active: Value(active)));
    if (active) return;
    messenger.showOnly(
      SnackBar(
        persist: false,
        content: Text('${s.name} marked as stopped'),
        action: SnackBarAction(label: 'Undo', onPressed: () => db.saveSubscription(s.toCompanion(false))),
      ),
    );
  }

  Future<void> _hide(DetectedRecurring d) async {
    final settings = context.settings;
    final hidden = parseHiddenRecurring(settings.raw(hiddenRecurringKey))..add(hiddenKeyOf(d));
    await settings.setRaw(hiddenRecurringKey, encodeHiddenRecurring(hidden));
  }

  @override
  Widget build(BuildContext context) {
    final currency = context.settings.currency;
    return Scaffold(
      appBar: HubBar(
        title: const Text('Recurring'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (_) async {
              final messenger = ScaffoldMessenger.of(context);
              final n = await context.db.restoreRecurring();
              messenger.showOnly(
                SnackBar(
                  persist: false,
                  content: Text(n == 0 ? 'All your usual payments are already here' : 'Added $n missing payments'),
                ),
              );
            },
            itemBuilder: (_) => const [PopupMenuItem(value: 'restore', child: Text('Add back my usual list'))],
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: aboveBar(
        FloatingActionButton.extended(
          onPressed: () => editRecurring(context, null),
          icon: const Icon(Icons.add_rounded),
          label: const Text('Add'),
        ),
      ),
      body: _body(context, currency),
    );
  }

  Widget _body(BuildContext context, String currency) {
    final subs = _subs;
    if (subs == null) return const SizedBox.shrink();
    final ins = _insights;
    if (subs.isEmpty && ins.found.isEmpty) {
      return const EmptyState(
        icon: Icons.autorenew_rounded,
        title: 'No recurring items',
        message: 'Add rent, Netflix, insurance or your salary. Ember books each payment on its date.',
      );
    }
    final p = Palette.of(context);
    // The renewals worth a closer look: trials ending, longer plans and anything due within days.
    final soon = [
      for (final r in ins.renewals)
        if (r.trialEnds || r.sub.periodMonths >= 3 || daysBetween(_today, r.date) <= 3) r,
    ].take(6).toList();
    final found = ins.found.take(6).toList();
    const gap = SizedBox(height: 16);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      children: [
        ContentWidth(
          child: _Summary(costs: ins.costs, trials: ins.renewals.where((r) => r.trialEnds).length, currency: currency),
        ),
        if (ins.costs.byCategory.length > 1) ...[
          gap,
          ContentWidth(
            child: GroupSection(
              title: 'By category',
              child: _CategoryBars(costs: ins.costs.byCategory, currency: currency),
            ),
          ),
        ],
        if (_bills.isNotEmpty) ...[
          const SizedBox(height: 12),
          ContentWidth(
            child: _BillStrip(bills: _bills, currency: currency),
          ),
        ],
        if (soon.isNotEmpty) ...[
          gap,
          ContentWidth(
            child: GroupSection(
              title: 'Renewing soon',
              children: [
                for (final r in soon)
                  _InfoRow(
                    leading: _SubIcon(r.sub.category),
                    title: r.sub.name,
                    subtitle: r.trialEnds
                        ? 'Free trial ends ${_on(r.date)}'
                        : '${periodLabel(r.sub.periodMonths)}, renews ${_on(r.date)}',
                    subtitleColor: r.trialEnds ? p.danger : null,
                    trailing: Text(
                      money(r.sub.amountCents, currency),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    onTap: () => editRecurring(context, r.sub),
                  ),
              ],
            ),
          ),
        ],
        if (ins.raised.isNotEmpty) ...[
          gap,
          ContentWidth(
            child: GroupSection(
              title: 'Price went up',
              children: [
                for (final r in ins.raised)
                  _InfoRow(
                    leading: _SubIcon(r.sub.category),
                    title: r.sub.name,
                    subtitle:
                        '${money(r.rise.oldCents, currency)} to ${money(r.rise.newCents, currency)}, '
                        '${DateFormat('d MMM y').format(r.rise.date)}',
                    trailing: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '+${r.rise.percent.toStringAsFixed(r.rise.percent < 10 ? 1 : 0)}%',
                          style: TextStyle(color: p.danger, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 4),
                        _PriceSpark(points: ins.history[r.sub.id] ?? const [], color: p.danger),
                      ],
                    ),
                    onTap: () => editRecurring(context, r.sub),
                  ),
              ],
            ),
          ),
        ],
        if (ins.quiet.isNotEmpty) ...[
          gap,
          ContentWidth(
            child: GroupSection(
              title: 'Not seen lately',
              children: [
                for (final q in ins.quiet)
                  _InfoRow(
                    leading: _SubIcon(q.sub.category),
                    title: q.sub.name,
                    subtitle: 'No payment since ${_day(q.lastSeen)}. Maybe it was cancelled.',
                    actions: [
                      TextButton(onPressed: () => _setActive(q.sub, false), child: const Text('Mark as stopped')),
                    ],
                    onTap: () => editRecurring(context, q.sub),
                  ),
              ],
            ),
          ),
        ],
        if (found.isNotEmpty) ...[
          gap,
          ContentWidth(
            child: GroupSection(
              title: 'Found in your payments',
              children: [
                for (final d in found)
                  _InfoRow(
                    leading: _SubIcon(d.category),
                    title: d.merchant,
                    subtitle:
                        '${d.cadence.label}, about ${money(d.averageCents, currency)}, '
                        '${d.occurrences} payments',
                    actions: [
                      TextButton(onPressed: () => _addFound(context, d), child: const Text('Add')),
                      TextButton(
                        style: TextButton.styleFrom(foregroundColor: p.muted),
                        onPressed: () => _hide(d),
                        child: const Text('Not recurring'),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
        if (subs.isNotEmpty) ...[
          gap,
          ContentWidth(
            child: GroupSection(
              title: 'All items',
              child: LiveColumn(
                children: [
                  for (final (i, s) in subs.indexed)
                    Column(
                      key: ValueKey(s.id),
                      children: [
                        if (i > 0) Divider(height: 1, thickness: 0.6, indent: 68, color: p.line),
                        _ItemTile(
                          key: const ValueKey('item'),
                          sub: s,
                          change: _changes[s.id],
                          trialEnd: ins.trialEnds[s.id],
                          today: _today,
                          currency: currency,
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// "today", "tomorrow", "yesterday" or a date, to sit inside a sentence.
String _day(DateTime d) {
  final f = friendlyDay(d);
  return const {'Today', 'Tomorrow', 'Yesterday'}.contains(f) ? f.toLowerCase() : f;
}

/// "today", "tomorrow", "on Friday" or "on 12 Mar".
String _on(DateTime d) {
  final f = _day(d);
  return f == f.toLowerCase() ? f : 'on $f';
}

/// Opens the editor filled in from a repeating payment found in the bank history.
Future<void> _addFound(BuildContext context, DetectedRecurring d) => showSheet(
  context: context,
  isScrollControlled: true,
  builder: (_) => _SubscriptionEditor(found: d),
);

/// Per month, per year and how many, like the top of a bank's fixed costs screen.
class _Summary extends StatelessWidget {
  const _Summary({required this.costs, required this.trials, required this.currency});
  final RecurringCosts costs;
  final int trials;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget stat(String label, String value, {Color? color}) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: p.muted, fontSize: 13)),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: color),
            ),
          ),
        ],
      ),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Fixed costs per month', style: TextStyle(color: p.muted, fontSize: 13.5)),
            BigAmount(money(costs.monthlyCents, currency), size: 30),
            const SizedBox(height: 14),
            Row(
              children: [
                stat('Per year', money(costs.yearlyCents, currency)),
                stat('Items', '${costs.count}${trials > 0 ? ' + $trials on trial' : ''}'),
                if (costs.incomeMonthlyCents > 0)
                  stat('Income', money(costs.incomeMonthlyCents, currency), color: p.positive),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Monthly cost per category as plain horizontal bars, largest first. Five rows at most; the rest
/// is put together as "Everything else".
class _CategoryBars extends StatelessWidget {
  const _CategoryBars({required this.costs, required this.currency});
  final List<CategoryCost> costs;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final rows = <(String, int, Color)>[
      for (final c in costs.take(costs.length > 5 ? 4 : 5))
        (c.category, c.monthlyCents, categoryInfo(c.category).color),
      if (costs.length > 5) ('Everything else', costs.skip(4).fold<int>(0, (t, c) => t + c.monthlyCents), p.muted),
    ];
    final max = rows.fold<int>(1, (m, r) => r.$2 > m ? r.$2 : m);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        children: [
          for (final (i, (name, cents, color)) in rows.indexed) ...[
            if (i > 0) const SizedBox(height: 10),
            Row(
              children: [
                SizedBox(
                  width: 96,
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13.5),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 10,
                    child: Semantics(
                      label: 'Bar showing this subscription compared with the largest one.',
                      image: true,
                      child: CustomPaint(
                        painter: _BarPainter(fraction: cents / max, color: color, track: p.raised),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 56, maxWidth: 92),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      money(cents, currency),
                      textAlign: TextAlign.right,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  _BarPainter({required this.fraction, required this.color, required this.track});
  final double fraction;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, r), Paint()..color = track);
    final w = (size.width * fraction.clamp(0.0, 1.0)).clamp(size.height, size.width);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, w, size.height), r), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_BarPainter old) => old.fraction != fraction || old.color != color || old.track != track;
}

/// A small step line of what an item was charged over time.
class _PriceSpark extends StatelessWidget {
  const _PriceSpark({required this.points, required this.color});
  final List<PricePoint> points;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (points.length < 2) return const SizedBox.shrink();
    return SizedBox(
      width: 52,
      height: 16,
      child: ExcludeSemantics(child: CustomPaint(painter: _SparkPainter(points, color))),
    );
  }
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.points, this.color);
  final List<PricePoint> points;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final lo = points.map((x) => x.cents).reduce((a, b) => a < b ? a : b);
    final hi = points.map((x) => x.cents).reduce((a, b) => a > b ? a : b);
    final span = hi - lo == 0 ? 1 : hi - lo;
    final t0 = points.first.date.millisecondsSinceEpoch;
    final t1 = points.last.date.millisecondsSinceEpoch;
    final dt = t1 - t0 == 0 ? 1 : t1 - t0;
    double x(PricePoint q) => (q.date.millisecondsSinceEpoch - t0) / dt * size.width;
    double y(PricePoint q) => size.height - 1 - (q.cents - lo) / span * (size.height - 2);
    final path = Path()..moveTo(0, y(points.first));
    for (var i = 1; i < points.length; i++) {
      path
        ..lineTo(x(points[i]), y(points[i - 1]))
        ..lineTo(x(points[i]), y(points[i]));
    }
    path.lineTo(size.width, y(points.last));
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) => old.points != points || old.color != color;
}

class _SubIcon extends StatelessWidget {
  const _SubIcon(this.category);
  final String category;

  @override
  Widget build(BuildContext context) {
    final info = categoryInfo(category);
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(color: info.color, shape: BoxShape.circle),
      child: Icon(info.icon, size: 20, color: textOn(info.color)),
    );
  }
}

/// A row in one of the insight sections: icon, name, a line of detail and, when given, buttons below.
class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.leading,
    required this.title,
    required this.subtitle,
    this.subtitleColor,
    this.trailing,
    this.actions,
    this.onTap,
  });
  final Widget leading;
  final String title;
  final String subtitle;
  final Color? subtitleColor;
  final Widget? trailing;
  final List<Widget>? actions;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Press(
      enabled: onTap != null,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, actions == null ? 12 : 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              leading,
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 2),
                    Text(subtitle, style: TextStyle(color: subtitleColor ?? p.muted, fontSize: 13.5)),
                    if (actions != null)
                      Transform.translate(
                        offset: const Offset(-8, 0),
                        child: Wrap(children: actions!),
                      ),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 10), trailing!],
            ],
          ),
        ),
      ),
    );
  }
}

/// One row of the full list.
class _ItemTile extends StatelessWidget {
  const _ItemTile({
    super.key,
    required this.sub,
    required this.change,
    required this.trialEnd,
    required this.today,
    required this.currency,
  });
  final Subscription sub;
  final PriceChange? change;
  final DateTime? trialEnd;
  final DateTime today;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = sub;
    final change = this.change;
    final onTrial = s.active && trialEnd != null && !trialEnd!.isBefore(today);
    final cancelBy = DateTime.tryParse(context.settings.raw('$cancelReminderKey${s.id}') ?? '');
    return Opacity(
      opacity: s.active ? 1 : 0.5,
      child: Press(
        child: ListTile(
          onTap: () => editRecurring(context, s),
          leading: _SubIcon(s.category),
          title: Row(
            children: [
              Flexible(child: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
              if (onTrial) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(6)),
                  child: Text(
                    'Trial',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.ink),
                  ),
                ),
              ],
            ],
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                !s.active
                    ? 'Paused'
                    : onTrial
                    ? 'Free trial until ${_day(trialEnd!)}'
                    : '${periodLabel(s.periodMonths)} · next ${friendlyDay(s.nextDate)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.muted, fontSize: 13.5),
              ),
              if (change != null && s.active)
                Text(
                  change.up
                      ? 'Went up by ${money(change.diff, currency)} (was ${money(change.before, currency)})'
                      : 'Went down by ${money(-change.diff, currency)} (was ${money(change.before, currency)})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: change.up == (s.kind.sign < 0) ? p.danger : p.positive,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              if (cancelBy != null && s.active)
                Text(
                  'Cancel by ${friendlyDay(cancelBy)}',
                  style: TextStyle(color: p.danger, fontSize: 13, fontWeight: FontWeight.w500),
                ),
            ],
          ),
          trailing: Text(
            money(s.kind.sign * s.amountCents, currency, signed: true),
            style: TextStyle(fontWeight: FontWeight.w600, color: s.kind.sign > 0 ? p.positive : p.ink),
          ),
        ),
      ),
    );
  }
}

/// Opens the editor for a recurring item, or for a new one when [sub] is null.
Future<void> editRecurring(BuildContext context, Subscription? sub) => showSheet(
  context: context,
  isScrollControlled: true,
  builder: (_) => _SubscriptionEditor(sub: sub),
);

class _SubscriptionEditor extends StatefulWidget {
  const _SubscriptionEditor({this.sub, this.found});
  final Subscription? sub;

  /// A repeating payment from the bank history to fill a new item from.
  final DetectedRecurring? found;

  @override
  State<_SubscriptionEditor> createState() => _SubscriptionEditorState();
}

class _SubscriptionEditorState extends State<_SubscriptionEditor> {
  late final _name = TextEditingController(text: widget.sub?.name ?? widget.found?.merchant ?? '');
  late final _amount = TextEditingController(
    text: widget.sub != null
        ? (widget.sub!.amountCents / 100).toStringAsFixed(2)
        : widget.found != null
        ? (widget.found!.averageCents / 100).toStringAsFixed(2)
        : '',
  );
  late final _account = TextEditingController(text: widget.sub?.account ?? widget.found?.account ?? '');
  late EntryKind _kind =
      widget.sub?.kind ?? (widget.found?.kind == EntryKind.tax ? EntryKind.tax : EntryKind.subscription);
  late String _category = widget.sub?.category ?? _foundCategory();
  late int _period = widget.sub?.periodMonths ?? (widget.found == null ? 1 : widget.found!.periodMonths.clamp(1, 12));
  late DateTime _next = widget.sub?.nextDate ?? _foundNext() ?? addDays(dateOnly(DateTime.now()), 1);
  late bool _active = widget.sub?.active ?? true;
  bool _saving = false;

  /// The free trial end, as loaded and as picked now.
  DateTime? _trialWas;
  DateTime? _trial;

  String _foundCategory() {
    final list = categoriesByKind[_kind]!;
    final c = widget.found?.category;
    return list.any((x) => x.name == c) ? c! : list.first.name;
  }

  /// The found payment's next date, moved on past today so nothing already paid is booked again.
  DateTime? _foundNext() {
    final f = widget.found;
    if (f == null) return null;
    final today = dateOnly(DateTime.now());
    var d = dateOnly(f.nextExpectedDate);
    for (var i = 0; i < 400 && !d.isAfter(today); i++) {
      d = addMonths(d, f.periodMonths < 1 ? 1 : f.periodMonths);
    }
    return d;
  }

  @override
  void initState() {
    super.initState();
    final s = widget.sub;
    if (s != null) _loadTrial(s);
  }

  Future<void> _loadTrial(Subscription s) async {
    // Read without listening: this runs from initState.
    final trials = parseTrials(context.getInheritedWidgetOfExactType<Hub>()!.settings.raw(trialsKey));
    if (trials.isEmpty) return;
    final gids = await subscriptionGids(context.db);
    final end = trialEndFor(s.id, gids[s.id], trials);
    if (mounted && end != null) setState(() => _trialWas = _trial = end);
  }

  /// Stores the trial end for item [id] when it changed.
  Future<void> _storeTrial(AppDatabase db, AppSettings settings, int id, DateTime? end) async {
    if (end == _trialWas) return;
    final gids = await subscriptionGids(db);
    final next = withTrial(parseTrials(settings.raw(trialsKey)), id, gids[id], end);
    await settings.setRaw(trialsKey, encodeTrials(next));
  }

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    _account.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final cents = parseMoney(_amount.text);
    if (_name.text.trim().isEmpty || cents == null || cents == 0 || _saving) return;
    _saving = true;
    final db = context.db;
    final settings = context.settings;
    final id = await db.saveSubscription(
      SubscriptionsCompanion(
        id: widget.sub == null ? const Value.absent() : Value(widget.sub!.id),
        name: Value(_name.text.trim()),
        amountCents: Value(cents.abs()),
        kind: Value(_kind),
        category: Value(_category),
        account: Value(_account.text.trim()),
        periodMonths: Value(_period),
        nextDate: Value(_next),
        active: Value(_active),
      ),
    );
    await _storeTrial(db, settings, widget.sub?.id ?? id, _kind == EntryKind.income ? null : _trial);
    if (!mounted) return;
    await db.bookDueSubscriptions();
    if (mounted) Navigator.pop(context);
  }

  /// "Free trial until": the first payment then moves to the day the trial ends.
  Widget _trialField(BuildContext context) {
    final p = Palette.of(context);
    final t = _trial;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () async {
                  final now = dateOnly(DateTime.now());
                  final d = await showDatePicker(
                    context: context,
                    initialDate: t ?? addDays(now, 7),
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                    helpText: 'Free trial until',
                  );
                  if (d != null) {
                    setState(() {
                      _trial = dateOnly(d);
                      _next = dateOnly(d);
                    });
                  }
                },
                icon: const Icon(Icons.hourglass_empty_rounded, size: 18),
                label: Text(t == null ? 'Free trial until' : 'Free trial until ${DateFormat('d MMM').format(t)}'),
              ),
            ),
          ),
          if (t != null)
            IconButton(
              tooltip: 'No free trial',
              color: p.muted,
              onPressed: () => setState(() => _trial = null),
              icon: const Icon(Icons.close_rounded),
            ),
        ],
      ),
    );
  }

  /// Thinking of cancelling? Adds a to-do with a reminder a few days before the next payment.
  Widget _cancelReminder(BuildContext context) {
    final p = Palette.of(context);
    final settings = context.settings;
    final key = '$cancelReminderKey${widget.sub!.id}';
    final set = DateTime.tryParse(settings.raw(key) ?? '');
    if (set != null) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(Icons.alarm_on_rounded, color: p.danger),
        title: Text('Cancel by ${friendlyDay(set)}'),
        subtitle: const Text('It is on your to-do list'),
        trailing: TextButton(
          onPressed: () async {
            await settings.setRaw(key, '');
            if (mounted) setState(() {});
          },
          child: const Text('Clear'),
        ),
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () async {
          final s = widget.sub!;
          final messenger = ScaffoldMessenger.of(context);
          final now = DateTime.now();
          // The day before it renews, but never in the past: a payment due today gets a task for today.
          final dayBefore = addDays(dateOnly(s.nextDate), -1);
          final due = dayBefore.isBefore(dateOnly(now)) ? dateOnly(now) : dayBefore;
          var remind = DateTime(due.year, due.month, due.day - 2, 9);
          if (remind.isBefore(now)) remind = now.add(const Duration(hours: 1));
          await context.db.addTodo('Cancel ${s.name}', due: due, remindAt: remind, important: true);
          await settings.setRaw(key, due.toIso8601String());
          messenger.showOnly(
            SnackBar(
              persist: false,
              content: Text('Added to your to-dos. Ember will remind you on ${friendlyDay(remind)}.'),
            ),
          );
          if (mounted) setState(() {});
        },
        icon: const Icon(Icons.alarm_add_rounded, size: 18),
        label: const Text('Remind me to cancel'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PillToggle<EntryKind>(
              dense: true,
              options: const [
                (EntryKind.subscription, 'Payment'),
                (EntryKind.tax, 'Tax'),
                (EntryKind.income, 'Income'),
              ],
              value: _kind,
              onChanged: (k) => setState(() {
                _kind = k;
                _category = categoriesByKind[_kind]!.first.name;
              }),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _name,
              autofocus: widget.sub == null,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(hintText: 'Name (e.g. Netflix, Rent)'),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _amount,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      hintText: 'Amount',
                      prefixText: '${NumberFormat.simpleCurrency(name: context.settings.currency).currencySymbol} ',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                DropdownButton<int>(
                  value: _period,
                  underline: const SizedBox.shrink(),
                  items: [
                    // Imported or synced payments can repeat every 2 or 4 months; the list must hold them.
                    for (final m in {1, 3, 6, 12, _period}.toList()..sort())
                      DropdownMenuItem(value: m, child: Text(periodLabel(m))),
                  ],
                  onChanged: (v) => setState(() => _period = v ?? 1),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in categoriesByKind[_kind]!)
                  ChoiceChip(
                    showCheckmark: false,
                    avatar: Icon(c.icon, size: 17, color: _category == c.name ? p.onAccent : c.color),
                    label: Text(c.name),
                    selected: _category == c.name,
                    onSelected: (_) => setState(() => _category = c.name),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            AccountChips(controller: _account),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _account,
                    decoration: const InputDecoration(hintText: 'Account'),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: () async {
                    final d = await showDatePicker(
                      context: context,
                      initialDate: _next.isBefore(DateTime(2000)) || _next.isAfter(DateTime(2100))
                          ? DateTime.now()
                          : _next,
                      firstDate: DateTime(2000),
                      lastDate: DateTime(2100),
                    );
                    if (d != null) setState(() => _next = d);
                  },
                  icon: const Icon(Icons.event_outlined, size: 18),
                  label: Text('Next ${DateFormat('d MMM').format(_next)}'),
                ),
              ],
            ),
            if (_kind != EntryKind.income) _trialField(context),
            if (widget.sub != null && _kind != EntryKind.income) _cancelReminder(context),
            if (widget.sub != null)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Active'),
                value: _active,
                onChanged: (v) => setState(() {
                  _active = v;
                  final s = widget.sub!;
                  // Back on after a pause: carry on from now, and show the new date here first.
                  if (v && !s.active) _next = resumeDate(_next, _period, DateTime.now());
                  if (!v && !s.active) _next = s.nextDate;
                }),
              ),
            const SizedBox(height: 14),
            Row(
              children: [
                if (widget.sub != null)
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: p.danger),
                    onPressed: () async {
                      final db = context.db;
                      final settings = context.settings;
                      if (!await confirmDelete(context, 'Delete ${widget.sub!.name}? Booked payments stay.')) return;
                      await db.deleteSubscription(widget.sub!.id);
                      await _storeTrial(db, settings, widget.sub!.id, null);
                      if (context.mounted) Navigator.pop(context);
                    },
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: const Text('Delete'),
                  ),
                const Spacer(),
                FilledButton(onPressed: _save, child: Text(widget.sub == null ? 'Add' : 'Save')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The next 30 days of bills as a row of day cards, Revolut style.
class _BillStrip extends StatelessWidget {
  const _BillStrip({required this.bills, required this.currency});
  final List<BillDay> bills;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final byDay = <DateTime, List<BillDay>>{};
    for (final b in bills) {
      (byDay[b.date] ??= []).add(b);
    }
    final out = bills.where((b) => b.sub.kind.sign < 0).fold<int>(0, (t, b) => t + b.sub.amountCents);
    return GroupSection(
      title: 'Coming up',
      trailing: Padding(
        padding: const EdgeInsets.only(right: 12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 150),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text('${money(out, currency)} in 30 days', style: TextStyle(color: p.muted, fontSize: 13)),
          ),
        ),
      ),
      child: SizedBox(
        // Grows with the text size so the day tiles never overflow.
        height: 32 + MediaQuery.textScalerOf(context).scale(86),
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 14),
          children: [
            for (final d in byDay.keys)
              Tooltip(
                message: byDay[d]!.map((b) => b.sub.name).join(', '),
                child: Container(
                  width: 84,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                  decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(12)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        DateFormat.E().format(d),
                        style: TextStyle(color: p.muted, fontSize: 12, fontWeight: FontWeight.w500),
                      ),
                      Text(
                        '${d.day}',
                        style: const TextStyle(
                          fontFamily: display,
                          fontSize: 20,
                          fontWeight: FontWeight.w500,
                          height: 1.15,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        byDay[d]!.length == 1 ? byDay[d]!.first.sub.name : '${byDay[d]!.length} payments',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.muted, fontSize: 11.5),
                      ),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          money(
                            byDay[d]!.fold<int>(0, (t, b) => t + b.sub.kind.sign * b.sub.amountCents),
                            currency,
                            signed: true,
                          ),
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
