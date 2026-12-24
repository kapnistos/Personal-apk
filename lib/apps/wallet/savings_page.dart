import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'insights.dart';

export 'pace.dart' show monthsLeft;

const goalColors = [0xFF1F7A5A, 0xFF3A78C9, 0xFFCF9418, 0xFFB5487A, 0xFF6650AE, 0xFF2D8C9E, 0xFFC0563F];

class SavingsTab extends StatelessWidget {
  const SavingsTab({super.key});

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final currency = context.settings.currency;
    final p = Palette.of(context);
    return WatchBuilder<List<SavingsGoal>>(
      watch: () => db.watchGoals(),
      builder: (context, gSnap) => WatchBuilder<List<SavingsMove>>(
        watch: () => db.watchMoves(),
        builder: (context, mSnap) {
          final all = gSnap.data ?? const <SavingsGoal>[];
          // Purchase goals live in their own tab; round-ups and payday rules may still feed them.
          final goals = all.where((g) => !isPurchase(g)).toList();
          final ids = {for (final g in goals) g.id};
          final moves = (mSnap.data ?? const <SavingsMove>[]).where((m) => ids.contains(m.goalId)).toList();
          final saved = <int, int>{};
          final first = <int, DateTime>{};
          for (final m in moves) {
            saved[m.goalId] = (saved[m.goalId] ?? 0) + m.amountCents;
            if (m.amountCents > 0 && (first[m.goalId] == null || m.date.isBefore(first[m.goalId]!))) {
              first[m.goalId] = m.date;
            }
          }
          final total = saved.values.fold<int>(0, (a, b) => a + b);
          final now = DateTime.now();
          final thisMonth = moves
              .where((m) => m.date.year == now.year && m.date.month == now.month)
              .fold<int>(0, (a, m) => a + m.amountCents);
          final active = goals.where((g) => !g.archived).toList();
          final archived = goals.where((g) => g.archived).toList();
          final wide = MediaQuery.sizeOf(context).width >= 820;
          final maxWidth = wide ? 1040.0 : 720.0;
          final totalCard = _TotalCard(
            label: 'Saved in total',
            value: money(total, currency),
            footer: thisMonth == 0
                ? 'Nothing put aside yet this month'
                : '${money(thisMonth, currency, signed: true)} this month',
            footerColor: thisMonth > 0 ? p.positive : null,
          );
          return ListView(
            primary: PrimaryScrollController.maybeOf(context) != null,
            // The bottom inset lets the list scroll on under the bottom bar when Wallet is a tab.
            padding: EdgeInsets.fromLTRB(16, 12, 16, 96 + MediaQuery.paddingOf(context).bottom),
            children: [
              if (wide)
                ContentWidth(
                  maxWidth: maxWidth,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: NetWorthCard(currency: currency)),
                      const SizedBox(width: 14),
                      Expanded(child: totalCard),
                    ],
                  ),
                )
              else ...[
                ContentWidth(
                  maxWidth: maxWidth,
                  child: NetWorthCard(currency: currency),
                ),
                const SizedBox(height: 12),
                ContentWidth(maxWidth: maxWidth, child: totalCard),
              ],
              const SizedBox(height: 12),
              ContentWidth(
                maxWidth: maxWidth,
                child: RoundUpTile(goals: all),
              ),
              const SizedBox(height: 12),
              ContentWidth(
                maxWidth: maxWidth,
                child: PaydayTile(goals: all, moves: mSnap.data ?? const <SavingsMove>[]),
              ),
              const SizedBox(height: 12),
              if (goals.isEmpty)
                const EmptyState(
                  icon: Icons.savings_outlined,
                  title: 'No savings goals yet',
                  message: 'Make a goal like "Emergency fund" or "Summer trip" and track what you put aside.',
                ),
              for (final g in active)
                ContentWidth(
                  maxWidth: maxWidth,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: GoalCard(goal: g, saved: saved[g.id] ?? 0, currency: currency, firstMove: first[g.id]),
                  ),
                ),
              if (archived.isNotEmpty) ...[
                ContentWidth(
                  maxWidth: maxWidth,
                  child: const Padding(
                    padding: EdgeInsets.fromLTRB(4, 10, 4, 8),
                    child: SectionLabel('Reached or put away'),
                  ),
                ),
                for (final g in archived)
                  ContentWidth(
                    maxWidth: maxWidth,
                    child: Card(
                      child: ListTile(
                        leading: Icon(Icons.check_circle_rounded, color: Color(g.color)),
                        title: Text(g.name),
                        subtitle: Text(money(saved[g.id] ?? 0, currency), style: TextStyle(color: p.muted)),
                        onTap: () => showGoal(context, g),
                      ),
                    ),
                  ),
              ],
              if (moves.isNotEmpty) ...[
                ContentWidth(
                  maxWidth: maxWidth,
                  child: const Padding(padding: EdgeInsets.fromLTRB(4, 14, 4, 8), child: SectionLabel('Latest moves')),
                ),
                ContentWidth(
                  maxWidth: maxWidth,
                  child: Card(
                    child: Column(
                      children: [
                        for (final m in moves.take(8))
                          ListTile(
                            dense: true,
                            leading: Icon(
                              m.amountCents >= 0 ? Icons.south_west_rounded : Icons.north_east_rounded,
                              size: 18,
                              color: m.amountCents >= 0 ? p.positive : p.danger,
                            ),
                            title: Text(goals.where((g) => g.id == m.goalId).firstOrNull?.name ?? 'Goal'),
                            subtitle: Text([friendlyDay(m.date), if (m.note.isNotEmpty) m.note].join(' · ')),
                            trailing: Text(
                              money(m.amountCents, currency, signed: true),
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _TotalCard extends StatelessWidget {
  const _TotalCard({required this.label, required this.value, required this.footer, this.footerColor});
  final String label;
  final String value;
  final String footer;
  final Color? footerColor;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(cardRadius),
        color: p.surface,
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionLabel(label),
          const SizedBox(height: 6),
          BigAmount(value, size: 38, color: p.ink),
          const SizedBox(height: 6),
          Text(
            footer,
            style: TextStyle(color: footerColor ?? p.muted, fontWeight: footerColor != null ? FontWeight.w500 : null),
          ),
        ],
      ),
    );
  }
}

/// "On track", "€40 ahead" or "€120 behind" against an even pace from the day the goal was made.
class GoalTrackLine extends StatelessWidget {
  const GoalTrackLine({super.key, required this.track, required this.currency});
  final GoalPace track;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final (color, text) = switch (track.state) {
      GoalState.reached => (p.positive, 'Goal reached'),
      GoalState.onTrack => (p.positive, 'On track'),
      GoalState.ahead => (p.positive, '${money(track.gap, currency)} ahead of plan'),
      GoalState.behind => (paceAmber(context), '${money(-track.gap, currency)} behind plan'),
    };
    return Row(
      children: [
        Icon(
          track.state == GoalState.behind ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
          size: 16,
          color: color,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}

class GoalCard extends StatelessWidget {
  const GoalCard({super.key, required this.goal, required this.saved, required this.currency, this.firstMove});
  final SavingsGoal goal;
  final int saved;
  final String currency;

  /// The earliest money put in, when it predates the goal itself (an imported or back-dated move).
  final DateTime? firstMove;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final color = Color(goal.color);
    final ratio = goal.targetCents <= 0 ? 0.0 : (saved / goal.targetCents).clamp(0.0, 1.0);
    final left = goal.targetCents - saved;
    final track = goalPace(
      target: goal.targetCents,
      saved: saved,
      created: firstMove != null && firstMove!.isBefore(goal.createdAt) ? firstMove! : goal.createdAt,
      deadline: goal.deadline,
      now: DateTime.now(),
    );
    String? pace;
    if (goal.deadline != null && left > 0) {
      final months = monthsLeft(goal.deadline!);
      pace =
          '${money((left / months).ceil(), currency)} a month to reach it by ${DateFormat('MMM y').format(goal.deadline!)}';
    }
    return Press(
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => showGoal(context, goal),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(goal.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                    ),
                    Text(
                      '${(ratio * 100).round()}%',
                      style: TextStyle(color: color, fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(value: ratio, minHeight: 10, color: color, backgroundColor: p.raised),
                ),
                const SizedBox(height: 8),
                Text(
                  '${money(saved, currency)} of ${money(goal.targetCents, currency)}',
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
                if (left <= 0)
                  Text('Goal reached', style: TextStyle(color: p.positive, fontSize: 14))
                else ...[
                  if (track != null) ...[const SizedBox(height: 2), GoalTrackLine(track: track, currency: currency)],
                  if (pace != null) Text(pace, style: TextStyle(color: p.muted, fontSize: 14)),
                ],
                const SizedBox(height: 6),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => moveMoney(context, goal, deposit: true),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Add money'),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: saved > 0 ? () => moveMoney(context, goal, deposit: false) : null,
                      child: const Text('Take out'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> moveMoney(BuildContext context, SavingsGoal goal, {required bool deposit}) async {
  final amount = TextEditingController();
  final note = TextEditingController();
  final db = context.db;
  final currency = context.settings.currency;
  final held = (await (db.select(
    db.savingsMoves,
  )..where((m) => m.goalId.equals(goal.id))).get()).fold<int>(0, (t, m) => t + m.amountCents);
  if (!context.mounted) return;
  String? error;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, set) => AlertDialog(
        title: Text(deposit ? 'Add to ${goal.name}' : 'Take from ${goal.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: amount,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Amount',
                prefixText: '${currencySymbol(currency)} ',
                helperText: deposit ? null : '${money(held, currency)} saved',
                errorText: error,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: note,
              decoration: const InputDecoration(labelText: 'Note (optional)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final typed = parseMoney(amount.text) ?? 0;
              // A goal cannot hold less than nothing.
              if (!deposit && typed > held) {
                set(() => error = 'Only ${money(held, currency)} is saved');
                return;
              }
              Navigator.pop(context, true);
            },
            child: Text(deposit ? 'Add' : 'Take out'),
          ),
        ],
      ),
    ),
  );
  final cents = parseMoney(amount.text);
  if (ok == true && cents != null && cents > 0) {
    await db.addMove(goal.id, deposit ? cents : -cents, note: note.text.trim());
  }
}

void showGoal(BuildContext context, SavingsGoal goal) {
  final db = context.db;
  final currency = context.settings.currency;
  showSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) => Hub(
      db: db,
      settings: context.settings,
      child: WatchBuilder<List<SavingsMove>>(
        watch: () => db.watchMoves(),
        builder: (sheet, snap) {
          final moves = (snap.data ?? const <SavingsMove>[]).where((m) => m.goalId == goal.id).toList();
          final p = Palette.of(sheet);
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.75),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              children: [
                Row(
                  children: [
                    Expanded(child: Text(goal.name, style: Theme.of(sheet).textTheme.titleLarge)),
                    IconButton(
                      tooltip: 'Edit goal',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () {
                        Navigator.pop(sheet);
                        editGoal(context, goal: goal);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (moves.isEmpty) Text('No money moved yet', style: TextStyle(color: p.muted)),
                for (final m in moves)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(money(m.amountCents, currency, signed: true)),
                    subtitle: Text([DateFormat('d MMM y').format(m.date), if (m.note.isNotEmpty) m.note].join(' · ')),
                    trailing: IconButton(
                      tooltip: 'Remove',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => db.deleteMove(m.id),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

Future<void> editGoal(BuildContext context, {SavingsGoal? goal}) {
  return showSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => Hub(
      db: context.db,
      settings: context.settings,
      child: _GoalEditor(goal: goal),
    ),
  );
}

class _GoalEditor extends StatefulWidget {
  const _GoalEditor({this.goal});
  final SavingsGoal? goal;

  @override
  State<_GoalEditor> createState() => _GoalEditorState();
}

class _GoalEditorState extends State<_GoalEditor> {
  late final _name = TextEditingController(text: widget.goal?.name ?? '');
  late final _target = TextEditingController(
    text: widget.goal == null ? '' : (widget.goal!.targetCents / 100).toStringAsFixed(2).replaceAll('.00', ''),
  );
  late DateTime? _deadline = widget.goal?.deadline;
  late int _color = widget.goal?.color ?? goalColors.first;
  late bool _archived = widget.goal?.archived ?? false;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _target.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final cents = parseMoney(_target.text);
    if (_saving || _name.text.trim().isEmpty || cents == null || cents <= 0) return;
    _saving = true;
    await context.db.saveGoal(
      SavingsGoalsCompanion(
        id: widget.goal == null ? const Value.absent() : Value(widget.goal!.id),
        name: Value(_name.text.trim()),
        targetCents: Value(cents),
        deadline: Value(_deadline),
        color: Value(_color),
        archived: Value(_archived),
      ),
    );
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final currency = context.settings.currency;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.goal == null ? 'New savings goal' : 'Edit goal', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 14),
          TextField(
            controller: _name,
            autofocus: widget.goal == null,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Name', hintText: 'Emergency fund'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _target,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Target', prefixText: '${currencySymbol(currency)} '),
          ),
          const SizedBox(height: 10),
          InputChip(
            avatar: Icon(Icons.flag_outlined, size: 18, color: p.muted),
            label: Text(_deadline == null ? 'No deadline' : 'By ${DateFormat('d MMM y').format(_deadline!)}'),
            onPressed: () async {
              final now = DateTime.now();
              // A goal whose deadline has passed opens on today instead of crashing the picker.
              final d = await showDatePicker(
                context: context,
                initialDate: clampDay(_deadline ?? DateTime(now.year + 1, now.month, 1), now, DateTime(now.year + 30)),
                firstDate: now,
                lastDate: DateTime(now.year + 30),
              );
              if (d != null) setState(() => _deadline = d);
            },
            onDeleted: _deadline == null ? null : () => setState(() => _deadline = null),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            children: [
              for (final c in goalColors)
                Semantics(
                  button: true,
                  selected: _color == c,
                  label: 'Colour ${goalColors.indexOf(c) + 1}',
                  child: GestureDetector(
                    onTap: () => setState(() => _color = c),
                    child: CircleAvatar(
                      radius: 14,
                      backgroundColor: Color(c),
                      child: _color == c ? Icon(Icons.check_rounded, size: 16, color: textOn(Color(c))) : null,
                    ),
                  ),
                ),
            ],
          ),
          if (widget.goal != null)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Reached or put away'),
              value: _archived,
              onChanged: (v) => setState(() => _archived = v),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              if (widget.goal != null)
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: p.danger),
                  onPressed: () async {
                    final yes = await confirmDelete(context, 'Delete "${widget.goal!.name}" and its history?');
                    if (!yes || !context.mounted) return;
                    await context.db.deleteGoal(widget.goal!.id);
                    if (context.mounted) Navigator.pop(context);
                  },
                  child: const Text('Delete'),
                ),
              const Spacer(),
              FilledButton(onPressed: _save, child: const Text('Save')),
            ],
          ),
        ],
      ),
    );
  }
}

Future<bool> confirmDelete(BuildContext context, String message) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    ) ??
    false;
