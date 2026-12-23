import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../core/format.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/snack.dart';
import '../core/theme.dart';
import '../core/weekly_review.dart';
import '../core/widgets.dart';

String _weekRange(DateTime start, DateTime end) {
  final last = addDays(end, -1);
  if (start.month == last.month) return '${start.day} – ${DateFormat('d MMMM').format(last)}';
  return '${DateFormat('d MMM').format(start)} – ${DateFormat('d MMM').format(last)}';
}

/// Formats a short, calm plain-text summary of [review] for copying or sharing.
/// When [hideAmounts] is true, every monetary figure is masked as `••••` and
/// percentage comparisons are omitted so no spending numbers leak.
String formatWeekRecap(WeekReview review, {required String currency, required bool hideAmounts}) {
  String amount(int cents) => hideAmounts ? '••••' : money(cents, currency, forceShow: true);

  final lines = <String>['$reviewTitle (${_weekRange(review.start, review.end)})', 'Tasks done: ${review.done.length}'];

  if (review.habits.isNotEmpty) {
    final habitsText = review.habits.map((h) => '${h.name.trim()} ${h.done} of ${h.target}').join(', ');
    lines.add('Habits: $habitsText');
  }

  if (review.hasMoney) {
    final spentText = amount(review.spentCents);
    final usual = review.usualCents;
    if (usual == null) {
      lines.add('Spent: $spentText');
    } else {
      final usualText = amount(usual);
      String? versus;
      if (!hideAmounts && usual > 0) {
        final ratio = (review.spentCents - usual) / usual;
        versus = ratio.abs() < 0.05
            ? 'about the same as usual'
            : '${(ratio.abs() * 100).round()}% ${ratio > 0 ? 'more' : 'less'} than usual';
      }
      final detail = ['usual week $usualText', ?versus].join(' · ');
      lines.add('Spent: $spentText ($detail)');
    }
  }

  return lines.join('\n');
}

/// "Your week" on one calm page: what got done, what it cost, the habits kept and what next week holds. The
/// weekly review notification opens it, and so does a row under it in Settings > Notifications.
class WeekReviewPage extends StatefulWidget {
  const WeekReviewPage({super.key, this.now});

  /// The moment to look back from; now by default. A review on the first day of a week shows the week that ended.
  final DateTime? now;

  @override
  State<WeekReviewPage> createState() => _WeekReviewPageState();
}

class _WeekReviewPageState extends State<WeekReviewPage> {
  Future<WeekReview>? _review;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final now = widget.now ?? DateTime.now();
    _review ??= loadWeekReview(context.db, at: now, now: now);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // Read here so the page redraws when amounts are hidden or shown.
    final hidden = context.settings.hideAmounts;
    final currency = context.settings.currency;
    return FutureBuilder<WeekReview>(
      future: _review,
      builder: (context, snap) {
        final r = snap.data;
        const gap = SizedBox(height: 22);
        final muted = TextStyle(color: p.muted);
        return Scaffold(
          appBar: HubBar(
            title: const Text(reviewTitle),
            actions: [
              IconButton(
                tooltip: 'Copy summary',
                icon: const Icon(Icons.copy_outlined),
                onPressed: r == null
                    ? null
                    : () async {
                        final text = formatWeekRecap(r, currency: currency, hideAmounts: hidden);
                        await Clipboard.setData(ClipboardData(text: text));
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showOnly(const SnackBar(content: Text('Weekly summary copied')));
                      },
              ),
            ],
          ),
          body: r == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + MediaQuery.paddingOf(context).bottom),
                  children: [
                    ContentWidth(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(4, 4, 4, 14),
                        child: Text(_weekRange(r.start, r.end), style: muted.copyWith(fontSize: 15)),
                      ),
                    ),
                    ContentWidth(
                      child: GroupSection(
                        key: const ValueKey('review.done'),
                        title: r.done.isEmpty ? 'Done' : 'Done · ${r.done.length}',
                        indent: 16,
                        children: [
                          if (r.done.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text('Nothing ticked off this week', style: muted),
                            ),
                          for (final t in r.done.take(12))
                            ListTile(
                              title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                              trailing: Text(DateFormat.E().format(t.completedAt!), style: muted),
                            ),
                          if (r.done.length > 12)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                              child: Text('and ${r.done.length - 12} more', style: muted),
                            ),
                        ],
                      ),
                    ),
                    if (r.hasMoney) ...[
                      gap,
                      ContentWidth(
                        child: _MoneyCard(review: r, currency: currency, hidden: hidden),
                      ),
                    ],
                    if (r.habits.isNotEmpty) ...[
                      gap,
                      ContentWidth(
                        child: GroupSection(
                          key: const ValueKey('review.habits'),
                          title: 'Habits',
                          indent: 16,
                          children: [
                            for (final h in r.habits)
                              ListTile(
                                title: Text(h.name),
                                trailing: Text(
                                  '${h.done} of ${h.target}',
                                  style: TextStyle(
                                    color: h.done >= h.target ? p.accent : p.muted,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    gap,
                    ContentWidth(
                      child: GroupSection(
                        key: const ValueKey('review.next'),
                        title: 'Next week',
                        indent: 16,
                        children: [
                          if (r.nextEvents.isEmpty && r.nextTasks.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text('Nothing planned yet', style: muted),
                            ),
                          for (final o in r.nextEvents.take(10))
                            ListTile(
                              leading: Icon(Icons.circle, size: 10, color: o.color),
                              minLeadingWidth: 10,
                              title: Text(o.event.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                              trailing: Text(
                                o.allDay ? DateFormat.E().format(o.start) : DateFormat('EEE HH:mm').format(o.start),
                                style: muted,
                              ),
                            ),
                          if (r.nextEvents.length > 10)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                              child: Text('and ${r.nextEvents.length - 10} more events', style: muted),
                            ),
                          for (final t in r.nextTasks.take(10))
                            ListTile(
                              leading: Icon(Icons.radio_button_unchecked_rounded, size: 14, color: p.muted),
                              minLeadingWidth: 10,
                              title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                              trailing: Text('Due ${DateFormat.E().format(t.due!)}', style: muted),
                            ),
                          if (r.nextTasks.length > 10)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                              child: Text('and ${r.nextTasks.length - 10} more tasks', style: muted),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

/// The week's spending, large, with the usual week under it.
class _MoneyCard extends StatelessWidget {
  const _MoneyCard({required this.review, required this.currency, required this.hidden});
  final WeekReview review;
  final String currency;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = review;
    final usual = r.usualCents;
    String? versus;
    if (usual != null && usual > 0 && !hidden) {
      final ratio = (r.spentCents - usual) / usual;
      versus = ratio.abs() < 0.05
          ? 'About the same as usual'
          : '${(ratio.abs() * 100).round()}% ${ratio > 0 ? 'more' : 'less'} than usual';
    }
    return GroupSection(
      key: const ValueKey('review.money'),
      title: 'Spent',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: BigAmount(money(r.spentCents, currency), size: 32),
            ),
            if (usual != null) ...[
              const SizedBox(height: 6),
              Text(
                ['Usual week ${money(usual, currency)}', ?versus].join(' · '),
                style: TextStyle(color: p.muted, fontSize: 13.5),
              ),
            ],
            const SizedBox(height: 4),
            Text('Booked payments only, own transfers left out', style: TextStyle(color: p.muted, fontSize: 12.5)),
          ],
        ),
      ),
    );
  }
}
