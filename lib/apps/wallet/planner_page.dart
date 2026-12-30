import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart' show ComparableExpr;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/build_switches.dart';
import '../../core/db/database.dart';
import '../../core/finance/money_alerts.dart';
import '../../core/finance/planner.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../ai/ai_blocks.dart' show shownText;
import 'insights.dart' show WalletSection;
import 'subscriptions_page.dart' show editRecurring;

import 'package:hub/core/snack.dart';

/// Plan ahead: what is left to spend until payday, what is coming in the next 30 days, and the alerts.
class PlannerPage extends StatefulWidget {
  const PlannerPage({super.key});

  @override
  State<PlannerPage> createState() => _PlannerPageState();
}

class _PlannerPageState extends State<PlannerPage> {
  final _subs = <StreamSubscription<Object?>>[];
  List<Account>? _accounts;
  List<Entry>? _entries;
  List<Subscription>? _recurring;
  List<MoneyAlert> _log = const [];
  int _keep = 0;
  PaydayPlan? _plan;
  DateTime? _selectedDay;
  bool _checking = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_subs.isNotEmpty) return;
    final db = context.db;
    final now = DateTime.now();
    final from = DateTime(now.year - 1, now.month, now.day);
    _subs
      ..add(whileShown(context, db.watchAccounts()).listen((v) => _set(() => _accounts = v)))
      ..add(
        whileShown(
          context,
          (db.select(db.entries)..where((e) => e.date.isBiggerOrEqualValue(from))).watch(),
        ).listen((v) => _set(() => _entries = v)),
      )
      ..add(whileShown(context, db.watchSubscriptions()).listen((v) => _set(() => _recurring = v)))
      ..add(
        (db.select(db.settings)..where((s) => s.key.isIn([moneyAlertsLogKey, planKeepAsideKey]))).watch().listen((
          rows,
        ) {
          final m = {for (final r in rows) r.key: r.value};
          final keep = int.tryParse(m[planKeepAsideKey] ?? '') ?? 0;
          final log = parseAlertLog(m[moneyAlertsLogKey]);
          if (!mounted) return;
          final keepChanged = keep != _keep;
          setState(() {
            _log = log;
            _keep = keep;
          });
          if (keepChanged) _set(() {});
        }),
      );
  }

  /// Applies a data change and works the plan out again, once, outside build.
  void _set(VoidCallback change) {
    if (!mounted) return;
    setState(() {
      change();
      final a = _accounts, e = _entries, r = _recurring;
      if (a != null && e != null && r != null) {
        _plan = buildPaydayPlan(accounts: a, entries: e, subs: r, now: DateTime.now(), keepAsideCents: _keep);
      }
    });
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  Future<void> _checkNow() async {
    if (_checking) return;
    setState(() => _checking = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final fresh = await checkMoneyAlerts(context.db);
      messenger.showOnly(
        SnackBar(
          persist: false,
          content: Text(
            fresh.isEmpty
                ? 'Nothing new'
                : fresh.length == 1
                ? '1 new alert'
                : '${fresh.length} new alerts',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final currency = context.settings.currency;
    final plan = _plan;
    final unread = _log.where((a) => !a.read).length;
    final cramped = crampedText(context);
    return Scaffold(
      appBar: HubBar(
        title: const Text('Plan ahead'),
        actions: [
          IconButton(
            tooltip: 'Alert settings',
            icon: Icon(Icons.tune_rounded, color: p.ink),
            onPressed: () => showAlertSettings(context),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: plan == null
          ? const ContentWidth(child: Skeleton(lines: 5, leading: false))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                WalletSection(
                  title: plan.payday == null ? 'Until the month ends' : 'Until payday',
                  child: _UntilPayday(plan: plan, currency: currency),
                ),
                const SizedBox(height: 20),
                WalletSection(
                  title: 'Upcoming',
                  trailing: cramped
                      ? null
                      : Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Text(
                            '${money(_outTotal(plan.upcoming), currency)} out in 30 days',
                            style: TextStyle(fontSize: 13, color: p.muted),
                          ),
                        ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (cramped)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                          child: Text(
                            '${money(_outTotal(plan.upcoming), currency)} out in 30 days',
                            style: TextStyle(fontSize: 13, color: p.muted),
                          ),
                        ),
                      _Upcoming(
                        plan: plan,
                        currency: currency,
                        selected: _selectedDay,
                        onSelect: (d) => setState(() => _selectedDay = d == _selectedDay ? null : d),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                WalletSection(
                  title: unread == 0 ? 'Alerts' : 'Alerts ($unread new)',
                  trailing: unread == 0 || cramped
                      ? null
                      : TextButton(onPressed: () => markAlertsRead(context.db), child: const Text('Mark all read')),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (unread > 0 && cramped)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                            child: TextButton(
                              onPressed: () => markAlertsRead(context.db),
                              child: const Text('Mark all read'),
                            ),
                          ),
                        ),
                      _Alerts(log: _log, checking: _checking, onCheck: _checkNow),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

int _outTotal(List<UpcomingPayment> list) {
  var t = 0;
  for (final u in list) {
    if (!u.isIncome) t += u.amountCents;
  }
  return t;
}

class _UntilPayday extends StatelessWidget {
  const _UntilPayday({required this.plan, required this.currency});
  final PaydayPlan plan;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final safe = plan.safeCents;
    final payday = plan.payday;
    final untilText = DateFormat('EEE d MMM').format(plan.until);
    final days = plan.daysLeft;
    final muted = TextStyle(fontSize: 13, color: p.muted, height: 1.35);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Safe to spend', style: muted),
          const SizedBox(height: 2),
          FittedBox(
            alignment: Alignment.centerLeft,
            fit: BoxFit.scaleDown,
            child: Text(
              money(safe, currency),
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: 38,
                fontWeight: FontWeight.w500,
                letterSpacing: -0.8,
                color: safe < 0 ? p.danger : p.ink,
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            safe <= 0
                ? 'Bills before $untilText take more than you have'
                : '${money(plan.perDayCents, currency)} a day for $days ${days == 1 ? 'day' : 'days'}',
            style: TextStyle(fontSize: 14, color: safe <= 0 ? p.danger : p.ink),
          ),
          const SizedBox(height: 4),
          Text(
            payday == null
                ? 'No salary found yet, so this runs to $untilText'
                : plan.paydayToday
                ? 'Payday is today, ${payday.name} ${money(payday.amountCents, currency)}. This runs to $untilText'
                : 'Payday $untilText, ${payday.name} ${money(payday.amountCents, currency)}',
            style: muted,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (!plan.hasBalance) ...[
            const SizedBox(height: 4),
            Text('Set a balance on your accounts for a real figure', style: muted),
          ],
          const SizedBox(height: 14),
          Semantics(
            label: plan.curve.isEmpty
                ? 'Balance line'
                : 'Balance until ${plan.paydayToday || payday == null ? untilText : 'payday'}: now ${money(plan.balanceCents, currency)}, lowest '
                      '${money(plan.curve.reduce(math.min), currency)}, at the end ${money(plan.curve.last, currency)}',
            excludeSemantics: true,
            child: SizedBox(
              height: 96,
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _BalanceLinePainter(
                    values: plan.curve,
                    start: plan.balanceCents,
                    line: p.accent,
                    guide: p.line,
                    below: p.danger,
                  ),
                  size: Size.infinite,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          if (crampedText(context)) ...[
            Text('Today', style: muted),
            Text(
              'About ${money(plan.projectedOnPaydayCents, currency)} on ${DateFormat('d MMM').format(plan.until)}',
              style: muted,
            ),
          ] else
            Row(
              children: [
                Text('Today', style: muted),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'About ${money(plan.projectedOnPaydayCents, currency)} on ${DateFormat('d MMM').format(plan.until)}',
                    style: muted,
                    textAlign: TextAlign.right,
                  ),
                ),
              ],
            ),
          const SizedBox(height: 12),
          Divider(height: 1, color: p.line),
          const SizedBox(height: 8),
          _Line('Balance now', money(plan.balanceCents, currency)),
          _Line('Bills before payday', money(-plan.billsBeforeCents, currency)),
          _Line(
            'Kept aside',
            money(-plan.keepAsideCents, currency),
            onTap: () => editKeepAside(context, plan.keepAsideCents),
          ),
          if (plan.incomeBeforeCents > 0)
            _Line('Other income expected', money(plan.incomeBeforeCents, currency, signed: true), dim: true),
          _Line('Usual spending a day', money(plan.usualDailyCents, currency), dim: true),
        ],
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value, {this.onTap, this.dim = false});
  final String label;
  final String value;
  final VoidCallback? onTap;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final cramped = crampedText(context);
    final valueText = Text(
      value,
      style: TextStyle(fontSize: 14, color: dim ? p.muted : p.ink, fontFeatures: const [FontFeature.tabularFigures()]),
    );
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: cramped
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(fontSize: 14, color: dim ? p.muted : p.ink)),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Flexible(child: valueText),
                    if (onTap != null) ...[
                      const SizedBox(width: 6),
                      Icon(Icons.edit_rounded, size: 14, color: p.muted),
                    ],
                  ],
                ),
              ],
            )
          : Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 14, color: dim ? p.muted : p.ink),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (onTap != null) ...[Icon(Icons.edit_rounded, size: 14, color: p.muted), const SizedBox(width: 6)],
                valueText,
              ],
            ),
    );
    if (onTap == null) return row;
    return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(8), child: row);
  }
}

/// The projected balance, day by day until payday, with a faint zero line when it would dip below.
class _BalanceLinePainter extends CustomPainter {
  _BalanceLinePainter({
    required this.values,
    required this.start,
    required this.line,
    required this.guide,
    required this.below,
  });
  final List<int> values;
  final int start;
  final Color line;
  final Color guide;
  final Color below;

  @override
  void paint(Canvas canvas, Size size) {
    final pts = [start, ...values];
    if (pts.length < 2 || size.width <= 0) return;
    final lo = math.min(pts.reduce(math.min), 0);
    final hi = math.max(pts.reduce(math.max), 1);
    final span = (hi - lo).toDouble() == 0 ? 1.0 : (hi - lo).toDouble();
    const pad = 4.0;
    double y(int v) => pad + (size.height - pad * 2) * (1 - (v - lo) / span);
    double x(int i) => size.width * i / (pts.length - 1);

    final zero = y(0);
    final g = Paint()
      ..color = guide
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, zero), Offset(size.width, zero), g);

    final path = Path()..moveTo(x(0), y(pts[0]));
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(x(i), y(pts[i]));
    }
    final anyBelow = pts.any((v) => v < 0);
    canvas.drawPath(
      path,
      Paint()
        ..color = anyBelow ? below : line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(Offset(x(0), y(pts[0])), 3.5, Paint()..color = line);
    canvas.drawCircle(Offset(x(pts.length - 1), y(pts.last)), 3.5, Paint()..color = anyBelow ? below : line);
  }

  @override
  bool shouldRepaint(_BalanceLinePainter old) =>
      old.values != values || old.start != start || old.line != line || old.below != below || old.guide != guide;
}

class _Upcoming extends StatelessWidget {
  const _Upcoming({required this.plan, required this.currency, required this.selected, required this.onSelect});
  final PaydayPlan plan;
  final String currency;
  final DateTime? selected;
  final ValueChanged<DateTime> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final today = plan.today;
    final items = selected == null ? plan.upcoming : plan.upcoming.where((u) => dateOnly(u.date) == selected).toList();
    // Group by week, Monday first.
    final groups = <DateTime, List<UpcomingPayment>>{};
    for (final u in items) {
      final d = dateOnly(u.date);
      (groups[addDays(d, -(d.weekday - 1))] ??= []).add(u);
    }
    final thisWeek = addDays(today, -(today.weekday - 1));
    String weekLabel(DateTime w) {
      final diff = daysBetween(thisWeek, w) ~/ 7;
      if (diff == 0) return 'This week';
      if (diff == 1) return 'Next week';
      return 'Week of ${DateFormat('d MMM').format(w)}';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CalendarStrip(plan: plan, selected: selected, onSelect: onSelect),
        Divider(height: 1, color: p.line),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              selected == null ? 'Nothing recurring in the next 30 days' : 'Nothing due that day',
              style: TextStyle(fontSize: 14, color: p.muted),
            ),
          ),
        for (final MapEntry(key: week, value: list) in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 2,
              children: [
                Text(
                  weekLabel(week),
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.muted),
                ),
                Text(money(-_outTotal(list), currency), style: TextStyle(fontSize: 13, color: p.muted)),
              ],
            ),
          ),
          for (final u in list) _UpcomingTile(item: u, currency: currency, today: today),
        ],
        const SizedBox(height: 6),
      ],
    );
  }
}

class _UpcomingTile extends StatelessWidget {
  const _UpcomingTile({required this.item, required this.currency, required this.today});
  final UpcomingPayment item;
  final String currency;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final u = item;
    final sub = u.sub;
    final when = friendlyDay(u.date, now: today);
    final detail = [when, if (u.account.isNotEmpty) u.account, if (u.detected) 'Expected'].join(' · ');
    final cramped = crampedText(context);
    final amountText = Text(
      money(u.signedCents, currency, signed: u.isIncome),
      style: TextStyle(
        fontSize: 15,
        color: u.isIncome ? p.positive : p.ink,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    return InkWell(
      onTap: sub == null ? null : () => editRecurring(context, sub),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(10)),
              child: Text(
                '${u.date.day}',
                textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.25),
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.ink),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    u.name,
                    style: TextStyle(fontSize: 15, color: p.ink),
                    maxLines: cramped ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    detail,
                    style: TextStyle(fontSize: 12.5, color: p.muted),
                    maxLines: cramped ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (cramped) ...[const SizedBox(height: 2), amountText],
                ],
              ),
            ),
            if (!cramped) ...[const SizedBox(width: 8), amountText],
          ],
        ),
      ),
    );
  }
}

/// The next 30 days in a row, with a dot under days that have a bill (and a ring around payday).
class _CalendarStrip extends StatelessWidget {
  const _CalendarStrip({required this.plan, required this.selected, required this.onSelect});
  final PaydayPlan plan;
  final DateTime? selected;
  final ValueChanged<DateTime> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final today = plan.today;
    final out = <DateTime>{}, inc = <DateTime>{};
    for (final u in plan.upcoming) {
      (u.isIncome ? inc : out).add(dateOnly(u.date));
    }
    final payday = plan.payday?.next;
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.25);
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: scaler),
      child: SizedBox(
        height: 36 + scaler.scale(32),
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          itemCount: 31,
          itemBuilder: (context, i) {
            final d = addDays(today, i);
            final isSel = selected == d;
            final hasOut = out.contains(d), hasIn = inc.contains(d);
            final isPayday = payday != null && d == payday;
            return Semantics(
              button: true,
              label: DateFormat('EEEE d MMMM').format(d),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: hasOut || hasIn ? () => onSelect(d) : null,
                child: Container(
                  width: 40,
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: BoxDecoration(
                    color: isSel ? p.accent : null,
                    borderRadius: BorderRadius.circular(10),
                    border: isPayday && !isSel ? Border.all(color: p.positive, width: 1.5) : null,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        DateFormat('EEEEE').format(d),
                        style: TextStyle(fontSize: 11, color: isSel ? p.onAccent : p.muted),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${d.day}',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w500,
                          color: isSel ? p.onAccent : p.ink,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _Dot(visible: hasOut, color: isSel ? p.onAccent : p.ink),
                          if (hasOut && hasIn) const SizedBox(width: 3),
                          if (hasIn) _Dot(visible: true, color: isSel ? p.onAccent : p.positive),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.visible, required this.color});
  final bool visible;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 5,
    height: 5,
    decoration: BoxDecoration(color: visible ? color : Colors.transparent, shape: BoxShape.circle),
  );
}

class _Alerts extends StatelessWidget {
  const _Alerts({required this.log, required this.checking, required this.onCheck});
  final List<MoneyAlert> log;
  final bool checking;
  final VoidCallback onCheck;

  IconData _icon(MoneyAlertKind k) => switch (k) {
    MoneyAlertKind.large => Icons.north_east_rounded,
    MoneyAlertKind.low => Icons.trending_down_rounded,
    MoneyAlertKind.bill => Icons.event_rounded,
    MoneyAlertKind.budget => Icons.pie_chart_outline_rounded,
    MoneyAlertKind.change => Icons.sync_alt_rounded,
    MoneyAlertKind.trial => Icons.hourglass_bottom_rounded,
    MoneyAlertKind.consent => Icons.link_off_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final shown = log.take(30).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(
              hasBankLinks
                  ? 'No alerts yet. They show up here after each bank sync.'
                  : 'No alerts yet. Tap Check now to look for some.',
              style: TextStyle(fontSize: 14, color: p.muted),
            ),
          ),
        for (final a in shown)
          InkWell(
            onTap: a.read ? null : () => markAlertsRead(context.db, id: a.id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Builder(
                builder: (context) {
                  final cramped = crampedText(context);
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(_icon(a.kind), size: 20, color: a.read ? p.muted : p.accent),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              shownText(a.title),
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: a.read ? FontWeight.w400 : FontWeight.w600,
                                color: p.ink,
                              ),
                              maxLines: cramped ? 3 : 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              // Written when the alert came in, with the amounts in it.
                              shownText(a.text),
                              style: TextStyle(fontSize: 13, color: p.muted, height: 1.3),
                              maxLines: cramped ? 4 : 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (cramped) ...[
                              const SizedBox(height: 2),
                              Text(relativeTime(a.time), style: TextStyle(fontSize: 12, color: p.muted)),
                            ],
                          ],
                        ),
                      ),
                      if (!cramped) ...[
                        const SizedBox(width: 8),
                        Text(relativeTime(a.time), style: TextStyle(fontSize: 12, color: p.muted)),
                      ],
                      if (!a.read) ...[
                        const SizedBox(width: 6),
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: _Dot(visible: true, color: p.accent),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: TextButton.icon(
              onPressed: checking ? null : onCheck,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Check now'),
            ),
          ),
        ),
      ],
    );
  }
}

/// Asks how much to keep aside until payday.
Future<void> editKeepAside(BuildContext context, int current) async {
  final settings = context.settings;
  final ctrl = TextEditingController(text: current > 0 ? moneyInput(current) : '');
  final cents = await showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Keep aside until payday'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Money you plan to save this month. It is taken off what is safe to spend.'),
          const SizedBox(height: 12),
          TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(prefixText: '${currencySymbol(settings.currency)} '),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, parseMoney(ctrl.text) ?? 0), child: const Text('Save')),
      ],
    ),
  );
  if (cents == null) return;
  await settings.setRaw(planKeepAsideKey, '${cents < 0 ? 0 : cents}');
}

/// Switches and thresholds for the money alerts.
Future<void> showAlertSettings(BuildContext context) =>
    showSheet(context: context, isScrollControlled: true, builder: (_) => const _AlertSettingsSheet());

class _AlertSettingsSheet extends StatefulWidget {
  const _AlertSettingsSheet();

  @override
  State<_AlertSettingsSheet> createState() => _AlertSettingsSheetState();
}

class _AlertSettingsSheetState extends State<_AlertSettingsSheet> {
  late MoneyAlertSettings _s;
  late final TextEditingController _large;
  late final TextEditingController _low;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _s = MoneyAlertSettings.parse(context.settings.raw(moneyAlertsKey));
    _large = TextEditingController(text: moneyInput(_s.largeCents));
    _low = TextEditingController(text: moneyInput(_s.lowCents));
  }

  @override
  void dispose() {
    _large.dispose();
    _low.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final next = _s.copyWith(largeCents: parseMoney(_large.text), lowCents: parseMoney(_low.text));
    final nav = Navigator.of(context);
    await context.settings.setRaw(moneyAlertsKey, next.encode());
    nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final symbol = currencySymbol(context.settings.currency);
    Widget toggle(String title, String sub, bool v, MoneyAlertSettings Function(bool) f) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text(sub, style: TextStyle(color: p.muted, fontSize: 13)),
      value: v,
      onChanged: (x) => setState(() => _s = f(x)),
    );
    Widget amount(TextEditingController c, String label, bool enabled) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: c,
        enabled: enabled,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(labelText: label, prefixText: '$symbol '),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Alerts',
                style: TextStyle(fontFamily: 'Inter', fontSize: 22, fontWeight: FontWeight.w500, color: p.ink),
              ),
              const SizedBox(height: 4),
              Text(
                hasBankLinks
                    ? 'Checked after each bank sync. Each one is told once.'
                    : 'Checked when you tap Check now. Each one is told once.',
                style: TextStyle(fontSize: 13, color: p.muted),
              ),
              const SizedBox(height: 8),
              toggle('Large payments', 'Money in or out above an amount', _s.large, (x) => _s.copyWith(large: x)),
              amount(_large, 'Large from', _s.large),
              toggle('Low balance', 'An account drops below an amount', _s.low, (x) => _s.copyWith(low: x)),
              amount(_low, 'Low below', _s.low),
              toggle(
                'Bills due tomorrow',
                'The day before a payment leaves, and before a free trial ends',
                _s.bills,
                (x) => _s.copyWith(bills: x),
              ),
              toggle('Budgets', 'At 80% and when a budget is used up', _s.budgets, (x) => _s.copyWith(budgets: x)),
              toggle(
                'Price changes',
                'A recurring payment charged a different amount',
                _s.changes,
                (x) => _s.copyWith(changes: x),
              ),
              const SizedBox(height: 12),
              FilledButton(onPressed: _save, child: const Text('Save')),
            ],
          ),
        ),
      ),
    );
  }
}
