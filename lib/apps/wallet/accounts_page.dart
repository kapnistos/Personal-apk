import 'package:drift/drift.dart' show TableUpdate, Value;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'savings_page.dart' show confirmDelete;
import 'wallet_model.dart';
import 'account_page.dart';

import 'package:hub/core/snack.dart';

const accountColors = [
  0xFF00716B, 0xFF2F55D4, 0xFFB3122E, 0xFF1F1F24, 0xFF7A5BC0, 0xFFCF7A18, 0xFF2F8F5B, 0xFF8A5A44, //
];

bool _onAccount(String entryAccount, Account a) => entryAccount.trim().toLowerCase() == a.name.trim().toLowerCase();

/// What an account holds now, and what moved through it this month.
class AccountState {
  AccountState(this.account, List<Entry> entries, List<Subscription> subs, {DateTime? now}) {
    final n = now ?? DateTime.now();
    final month = DateTime(n.year, n.month);
    balance = account.balanceCents;
    for (final e in entries) {
      final signed = e.kind.sign * e.amountCents;
      if (account.balanceAt != null && e.date.isAfter(account.balanceAt!) && !e.date.isAfter(n)) balance += signed;
      if (!e.date.isBefore(month) && !e.date.isAfter(n)) {
        if (signed > 0) monthIn += signed;
        if (signed < 0) monthOut -= signed;
      }
    }
    recurring = subs.where((s) => s.active && _onAccount(s.account, account)).toList()
      ..sort((a, b) => a.nextDate.compareTo(b.nextDate));
    final end = DateTime(n.year, n.month + 1);
    for (final s in recurring) {
      if (s.nextDate.isBefore(end)) dueThisMonth += s.kind.sign * s.amountCents;
      monthly += s.kind.sign * monthlyCents(s);
    }
  }

  /// The oldest entry that still counts: older ones are in the balance already, and before this month.
  static DateTime needsFrom(Account account, {DateTime? now}) {
    final n = now ?? DateTime.now();
    final month = DateTime(n.year, n.month);
    final at = account.balanceAt;
    return at != null && at.isBefore(month) ? at : month;
  }

  final Account account;
  int balance = 0;
  int monthIn = 0;
  int monthOut = 0;
  late final List<Subscription> recurring;

  /// Recurring money still to come in or go out before the month ends.
  int dueThisMonth = 0;

  /// Recurring money per month on this account, in minus out.
  int monthly = 0;

  bool get hasBalance => account.balanceAt != null;
  int get afterBills => balance + dueThisMonth;
}

/// The cards in a row: balance, this month and what is due next on each.
class AccountsStrip extends StatelessWidget {
  const AccountsStrip({super.key, required this.currency});
  final String currency;

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    return WatchBuilder<List<Account>>(
      watch: () => db.watchAccounts(),
      builder: (context, snap) {
        final accounts = snap.data ?? const <Account>[];
        return WatchBuilder<List<Subscription>>(
          watch: () => db.watchSubscriptions(),
          builder: (context, subSnap) {
            final subs = subSnap.data ?? const <Subscription>[];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 0, 8),
                  child: Row(
                    children: [
                      const Expanded(child: SectionLabel('Accounts')),
                      TextButton.icon(
                        onPressed: () => editAccount(context),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('Add'),
                      ),
                    ],
                  ),
                ),
                LayoutBuilder(
                  builder: (context, c) {
                    // Three side by side when there is room, otherwise swipe through them.
                    final wide = c.maxWidth >= 720;
                    final cardWidth = wide ? (c.maxWidth - 24) / 3 : (c.maxWidth * 0.82).clamp(250.0, 340.0);
                    final cards = [
                      for (final a in accounts)
                        SizedBox(
                          width: cardWidth,
                          child: _AccountEntries(
                            account: a,
                            builder: (entries) =>
                                AccountCard(state: AccountState(a, entries, subs), currency: currency),
                          ),
                        ),
                    ];
                    if (accounts.isEmpty) {
                      return Text('Add your bank cards to see each balance here', style: TextStyle(color: p.muted));
                    }
                    return SizedBox(
                      height: 196,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        clipBehavior: Clip.none,
                        itemCount: cards.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 12),
                        itemBuilder: (_, i) => cards[i],
                      ),
                    );
                  },
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _AccountEntries extends StatelessWidget {
  const _AccountEntries({required this.account, required this.builder});
  final Account account;
  final Widget Function(List<Entry>) builder;

  @override
  Widget build(BuildContext context) => WatchBuilder<List<Entry>>(
    watch: () => context.db.watchAccountEntries(account.name, from: AccountState.needsFrom(account)),
    args: (account.name, AccountState.needsFrom(account)),
    builder: (context, snap) => builder(snap.data ?? const <Entry>[]),
  );
}

class AccountCard extends StatelessWidget {
  const AccountCard({super.key, required this.state, required this.currency});
  final AccountState state;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final a = state.account;
    final bg = Color.lerp(Color(a.color), Palette.of(context).ink, 0.12) ?? Color(a.color);
    final fg = textOn(bg);
    final soft = fg.withValues(alpha: 0.78);
    final next = state.recurring.where((s) => s.kind.sign < 0).firstOrNull;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => AccountPage(accountId: a.id))),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      a.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (a.number.isNotEmpty)
                    Text('•••• ${a.number}', style: TextStyle(color: soft, fontSize: 13.5, letterSpacing: 0.5)),
                ],
              ),
              const Spacer(),
              if (state.hasBalance) ...[
                Text('Balance', style: TextStyle(color: soft, fontSize: 13)),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: BigAmount(money(state.balance, currency), size: 32, color: fg),
                ),
              ] else
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: fg,
                    side: BorderSide(color: fg.withValues(alpha: 0.6)),
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => setAccountBalance(context, a),
                  child: const Text('Set balance'),
                ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: _Mini('In', money(state.monthIn, currency), fg, soft)),
                  Expanded(child: _Mini('Out', money(state.monthOut, currency), fg, soft)),
                  Expanded(
                    child: _Mini(
                      next == null ? 'Bills' : '${next.name}, ${DateFormat('d MMM').format(next.nextDate)}',
                      next == null ? 'None due' : money(next.amountCents, currency),
                      fg,
                      soft,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Mini extends StatelessWidget {
  const _Mini(this.label, this.value, this.fg, this.soft);
  final String label;
  final String value;
  final Color fg;
  final Color soft;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: soft, fontSize: 12),
      ),
      Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w600),
      ),
    ],
  );
}

/// Picks which recurring payments and income go through [a].
Future<void> assignRecurring(BuildContext context, Account a, List<Subscription> subs) async {
  final db = context.db;
  final chosen = {
    for (final s in subs)
      if (_onAccount(s.account, a)) s.id,
  };
  final ok = await showSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('Paid through ${a.name}', style: Theme.of(context).textTheme.titleMedium),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final s in subs)
                      CheckboxListTile(
                        value: chosen.contains(s.id),
                        title: Text(s.name),
                        subtitle: Text(
                          [
                            money(s.kind.sign * s.amountCents, context.settings.currency, signed: true),
                            if (s.account.isNotEmpty && !_onAccount(s.account, a)) 'now on ${s.account}',
                          ].join(' · '),
                        ),
                        onChanged: (v) => setState(() => v == true ? chosen.add(s.id) : chosen.remove(s.id)),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  if (ok != true) return;
  for (final s in subs) {
    final on = _onAccount(s.account, a);
    if (chosen.contains(s.id) && !on) await db.setSubscriptionAccount(s.id, a.name);
    if (!chosen.contains(s.id) && on) await db.setSubscriptionAccount(s.id, '');
  }
}

/// Asks what is in the account right now.
Future<void> setAccountBalance(BuildContext context, Account a) async {
  final db = context.db;
  final c = TextEditingController(text: a.balanceAt == null ? '' : (a.balanceCents / 100).toStringAsFixed(2));
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('${a.name} balance'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('What your banking app shows right now', style: TextStyle(color: Palette.of(context).muted)),
          const SizedBox(height: 12),
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            decoration: InputDecoration(prefixText: '${currencySymbol(context.settings.currency)} '),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
      ],
    ),
  );
  final cents = parseMoney(c.text);
  if (ok == true && cents != null) await db.setAccountBalance(a.id, cents);
}

Future<void> editAccount(BuildContext context, {Account? account}) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.of(context);
  final name = TextEditingController(text: account?.name ?? '');
  final number = TextEditingController(text: account?.number ?? '');
  var color = account?.color ?? accountColors[3];
  final result = await showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(account == null ? 'New card' : 'Edit card'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              autofocus: account == null,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Name', hintText: 'e.g. ING'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: number,
              maxLength: 4,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Last 4 digits (optional)', counterText: ''),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in accountColors)
                  Semantics(
                    button: true,
                    selected: color == c,
                    label: 'Colour ${accountColors.indexOf(c) + 1}',
                    child: GestureDetector(
                      onTap: () => setState(() => color = c),
                      child: CircleAvatar(
                        radius: 15,
                        backgroundColor: Color(c),
                        child: color == c ? Icon(Icons.check_rounded, size: 16, color: textOn(Color(c))) : null,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
        actions: [
          if (account != null)
            TextButton(onPressed: () => Navigator.pop(context, 'delete'), child: const Text('Remove')),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, 'save'), child: const Text('Save')),
        ],
      ),
    ),
  );
  if (result == 'delete' && account != null && context.mounted) {
    if (await confirmDelete(context, 'Remove ${account.name}? Its entries stay in your wallet.')) {
      await db.deleteAccount(account.id);
    }
    return;
  }
  final n = name.text.trim();
  if (result != 'save' || n.isEmpty) return;
  // Entries belong to an account by its name: two with one name would each count the same money, and renaming
  // one to the other would mix their transactions for good.
  // Two that already share a name can still get another colour or number.
  final taken =
      account?.name != n &&
      (await db.select(db.accounts).get()).any(
        (a) => a.id != account?.id && a.name.trim().toLowerCase() == n.toLowerCase(),
      );
  if (taken) {
    messenger.showOnly(SnackBar(persist: false, content: Text('You already have an account called $n')));
    return;
  }
  if (account != null) {
    if (account.name != n) await renameAccountEverywhere(db, account.name, n);
    // The balance is left as it is now: a bank sync may have moved it while the dialog was open.
    await (db.update(db.accounts)..where((a) => a.id.equals(account.id))).write(
      AccountsCompanion(name: Value(n), color: Value(color), number: Value(number.text.trim())),
    );
    return;
  }
  await db.saveAccount(
    AccountsCompanion(
      name: Value(n),
      color: Value(color),
      number: Value(number.text.trim()),
      position: const Value(99),
    ),
  );
}

/// Keeps entries, recurring payments and the balance history on an account that gets a new name.
Future<void> renameAccountEverywhere(AppDatabase db, String from, String to) async {
  await db.transaction(() async {
    await db.customStatement('UPDATE entries SET account = ? WHERE lower(account) = lower(?)', [to, from]);
    await db.customStatement('UPDATE subscriptions SET account = ? WHERE lower(account) = lower(?)', [to, from]);
    // One balance a day per name: a day the new name already has keeps its own.
    await db.customStatement(
      'UPDATE balance_snapshots SET account = ?1 WHERE lower(account) = lower(?2) AND NOT EXISTS '
      '(SELECT 1 FROM balance_snapshots b WHERE b.account = ?1 AND b.day = balance_snapshots.day)',
      [to, from],
    );
  });
  // Written as plain SQL, which open screens would not notice.
  db.notifyUpdates({
    for (final t in ['entries', 'subscriptions', 'balance_snapshots']) TableUpdate(t),
  });
}

/// Quick-pick chips under an "Account" field.
class AccountChips extends StatelessWidget {
  const AccountChips({super.key, required this.controller, this.onChanged});
  final TextEditingController controller;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) => WatchBuilder<List<Account>>(
    watch: () => context.db.watchAccounts(),
    builder: (context, snap) {
      final list = snap.data ?? const <Account>[];
      if (list.isEmpty) return const SizedBox.shrink();
      return ListenableBuilder(
        listenable: controller,
        builder: (context, _) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final a in list)
                ChoiceChip(
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  avatar: CircleAvatar(radius: 5, backgroundColor: Color(a.color)),
                  label: Text(a.name),
                  selected: _onAccount(controller.text, a),
                  onSelected: (v) {
                    controller.text = v ? a.name : '';
                    onChanged?.call();
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}
