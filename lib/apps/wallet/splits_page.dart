import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/finance/splits.dart';
import '../../core/finance/splits_store.dart';
import '../../core/format.dart';
import '../../core/recently_deleted.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../../shell/shell.dart' show aboveBar;

import 'package:hub/core/snack.dart';

final _dayFormat = DateFormat('d MMM y');

/// Shared expenses: what each person owes you or you owe them, and the splits behind it.
class SplitsPage extends StatelessWidget {
  const SplitsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = SplitsStore.of(context.db);
    final currency = context.settings.currency;
    return Scaffold(
      appBar: const HubBar(title: Text('Shared expenses')),
      floatingActionButton: aboveBar(
        FloatingActionButton.extended(
          heroTag: 'splits-add',
          onPressed: () => openSplitSheet(context),
          icon: const Icon(Icons.add_rounded),
          label: const Text('Add shared expense'),
        ),
      ),
      body: ValueListenableBuilder<SplitBook>(
        valueListenable: store.book,
        builder: (context, book, _) => _Overview(book: book, currency: currency),
      ),
    );
  }
}

class _Overview extends StatelessWidget {
  const _Overview({required this.book, required this.currency});
  final SplitBook book;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final b = balances(book);
    final totals = balanceTotals(book);
    final transfers = simplifyDebts(book);
    final group = transfers.any((t) => t.from != splitMe && t.to != splitMe);
    final people = [...book.people]
      ..sort((x, y) {
        final c = (b[y.id] ?? 0).abs().compareTo((b[x.id] ?? 0).abs());
        return c != 0 ? c : x.name.toLowerCase().compareTo(y.name.toLowerCase());
      });
    final bottom = 120 + MediaQuery.paddingOf(context).bottom;
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 4, 16, bottom),
      children: [
        ContentWidth(
          child: Row(
            children: [
              Expanded(
                child: _Total(label: 'Owed to you', cents: totals.owedToMe, currency: currency, color: p.positive),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _Total(label: 'You owe', cents: totals.iOwe, currency: currency, color: p.ink),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        if (book.people.isEmpty)
          ContentWidth(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 24),
              child: Text(
                'Split a bill from any expense in your wallet, or add one someone else paid. '
                'Balances stay in step on all your devices.',
                style: TextStyle(color: p.muted, height: 1.45),
              ),
            ),
          )
        else
          ContentWidth(
            child: GroupSection(
              title: 'People',
              indent: 66,
              children: [
                for (final person in people) _PersonRow(person: person, cents: b[person.id] ?? 0, currency: currency),
              ],
            ),
          ),
        if (group) ...[
          const SizedBox(height: 20),
          ContentWidth(
            child: GroupSection(
              title: 'Simplest way to settle',
              indent: 16,
              children: [
                for (final t in transfers)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${book.nameOf(t.from)} pays ${t.to == splitMe ? 'you' : book.nameOf(t.to)}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(money(t.cents, currency), style: const TextStyle(fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (book.records.isNotEmpty) ...[
          const SizedBox(height: 20),
          ContentWidth(
            child: GroupSection(
              title: 'Recent splits',
              indent: 16,
              children: [for (final r in book.records.take(12)) _RecordRow(record: r, book: book, currency: currency)],
            ),
          ),
        ],
      ],
    );
  }
}

class _Total extends StatelessWidget {
  const _Total({required this.label, required this.cents, required this.currency, required this.color});
  final String label;
  final int cents;
  final String currency;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: p.muted, fontSize: 13.5)),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(money(cents, currency), style: numeralStyle(24, color: cents == 0 ? p.ink : color)),
          ),
        ],
      ),
    );
  }
}

class _Initials extends StatelessWidget {
  const _Initials(this.name);
  final String name;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final parts = name.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    final text = parts.isEmpty
        ? '?'
        : (parts.first.characters.first + (parts.length > 1 ? parts.last.characters.first : '')).toUpperCase();
    return Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle),
      child: Text(
        text,
        style: TextStyle(fontWeight: FontWeight.w600, color: p.ink, fontSize: 14),
      ),
    );
  }
}

String _balanceLabel(int cents) => cents > 0 ? 'Owes you' : (cents < 0 ? 'You owe' : 'Settled up');

class _PersonRow extends StatelessWidget {
  const _PersonRow({required this.person, required this.cents, required this.currency});
  final SplitPerson person;
  final int cents;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Press(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14),
        leading: _Initials(person.name),
        title: Text(person.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(_balanceLabel(cents), style: TextStyle(color: p.muted, fontSize: 13.5)),
        trailing: Text(
          cents == 0 ? '' : money(cents.abs(), currency),
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
            color: cents > 0 ? p.positive : p.ink,
          ),
        ),
        onTap: () =>
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => PersonSplitsPage(personId: person.id))),
      ),
    );
  }
}

class _RecordRow extends StatelessWidget {
  const _RecordRow({required this.record, required this.book, required this.currency, this.person});
  final SplitRecord record;
  final SplitBook book;
  final String currency;

  /// Shown from one person's page: the line then says what it means between the two of you.
  final String? person;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = record;
    final open = person == null ? null : r.openWith(person!);
    final detail = [
      _dayFormat.format(r.date),
      r.paidBy == splitMe ? 'You paid' : '${book.nameOf(r.paidBy)} paid',
      if (r.finished) 'Settled',
    ].join(' · ');
    final String amount;
    Color color = p.ink;
    if (person != null) {
      final share = r.paidBy == splitMe ? r.shareOf(person!) : r.shareOf(splitMe);
      amount = money(share, currency);
      if ((open ?? 0) > 0) color = p.positive;
      if (open == 0) color = p.muted;
    } else {
      amount = money(r.shareOf(splitMe), currency);
    }
    return InkWell(
      onTap: () => openSplitSheet(context, existing: r),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(r.title.isEmpty ? 'Shared expense' : r.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.muted, fontSize: 13),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  amount,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: color,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  person == null ? 'your share' : (r.paidBy == splitMe ? 'their share' : 'your share'),
                  style: TextStyle(color: p.muted, fontSize: 12),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One person: the balance, every split and payment with them, and settling up.
class PersonSplitsPage extends StatelessWidget {
  const PersonSplitsPage({super.key, required this.personId});
  final String personId;

  @override
  Widget build(BuildContext context) {
    final store = SplitsStore.of(context.db);
    final currency = context.settings.currency;
    return ValueListenableBuilder<SplitBook>(
      valueListenable: store.book,
      builder: (context, book, _) {
        final p = Palette.of(context);
        final person = book.person(personId);
        final name = person?.name ?? 'Someone';
        final cents = balanceWith(book, personId);
        final records = [
          for (final r in book.records)
            if (r.involves(personId)) r,
        ];
        final payments = [
          for (final s in book.settlements)
            if (s.person == personId) s,
        ];
        return Scaffold(
          appBar: HubBar(
            title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              PopupMenuButton<String>(
                tooltip: 'More',
                onSelected: (v) async {
                  if (v == 'rename') {
                    final next = await _askName(context, title: 'Rename', initial: name);
                    if (next != null) await store.update((b) => b.renamePerson(personId, next));
                  }
                  if (v == 'remove') {
                    await store.update((b) => b.removePerson(personId));
                    if (context.mounted) Navigator.of(context).pop();
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'rename', child: Text('Rename')),
                  if (records.isEmpty && payments.isEmpty) const PopupMenuItem(value: 'remove', child: Text('Remove')),
                ],
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: ListView(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + MediaQuery.paddingOf(context).bottom),
            children: [
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        cents > 0 ? '$name owes you' : (cents < 0 ? 'You owe $name' : 'All settled with $name'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.muted),
                      ),
                      const SizedBox(height: 6),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          money(cents.abs(), currency),
                          style: numeralStyle(36, color: cents > 0 ? p.positive : p.ink),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          FilledButton(
                            onPressed: cents == 0 ? null : () => _settleUp(context, personId, name, cents),
                            child: const Text('Settle up'),
                          ),
                          OutlinedButton(
                            onPressed: () => openSplitSheet(context, withPerson: personId),
                            child: const Text('Add expense'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (records.isNotEmpty)
                ContentWidth(
                  child: GroupSection(
                    title: 'Splits',
                    indent: 16,
                    children: [
                      for (final r in records) _RecordRow(record: r, book: book, currency: currency, person: personId),
                    ],
                  ),
                ),
              if (payments.isNotEmpty) ...[
                const SizedBox(height: 20),
                ContentWidth(
                  child: GroupSection(
                    title: 'Payments',
                    indent: 16,
                    children: [
                      for (final s in payments) _PaymentRow(payment: s, name: name, currency: currency, store: store),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _PaymentRow extends StatelessWidget {
  const _PaymentRow({required this.payment, required this.name, required this.currency, required this.store});
  final SplitSettlement payment;
  final String name;
  final String currency;
  final SplitsStore store;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = payment;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.incoming ? '$name paid you' : 'You paid $name', maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(_dayFormat.format(s.date), style: TextStyle(color: p.muted, fontSize: 13)),
              ],
            ),
          ),
          Text(
            money(s.cents, currency),
            style: TextStyle(fontWeight: FontWeight.w600, color: s.incoming ? p.positive : p.ink),
          ),
          if (!s.closed)
            IconButton(
              tooltip: 'Undo payment',
              icon: Icon(Icons.close_rounded, size: 18, color: p.muted),
              onPressed: () => removePayment(context, s),
            )
          else
            const SizedBox(width: 16),
        ],
      ),
    );
  }
}

/// Takes payment [s] back out of the book, and with it the "paid back" entry that saving it put in the wallet:
/// left behind, that money would stay in the account's balance. Undo brings both back.
Future<void> removePayment(BuildContext context, SplitSettlement s) async {
  final db = context.db;
  final store = SplitsStore.of(db);
  final messenger = ScaffoldMessenger.of(context);
  Entry? booked;
  if (s.entryGid case final gid?) {
    final row = await db
        .customSelect('SELECT id FROM entries WHERE gid = ?', variables: [Variable<String>(gid)])
        .getSingleOrNull();
    if (row != null) {
      booked = await (db.select(db.entries)..where((e) => e.id.equals(row.read<int>('id')))).getSingleOrNull();
    }
    // A payment the bank reported really came in: it stays.
    if (booked != null && (booked.source != 'manual' || !booked.note.endsWith(' paid back'))) booked = null;
  }
  final gone = booked == null ? null : await db.deletedBy(() => db.deleteEntry(booked!.id));
  await store.update((b) => b.removeSettlement(s.id));
  messenger.showOnly(
    SnackBar(
      persist: false,
      content: const Text('Payment removed'),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () async {
          if (gone != null) await db.bringBackAll(gone);
          await store.update(
            (b) => b.copyWith(settlements: [s, ...b.settlements]..sort((x, y) => y.date.compareTo(x.date))),
          );
        },
      ),
    ),
  );
}

Future<String?> _askName(BuildContext context, {String title = 'Add person', String initial = ''}) async {
  final controller = TextEditingController(text: initial);
  final name = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(hintText: 'Name'),
        onSubmitted: (v) => Navigator.pop(d, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, controller.text), child: const Text('Save')),
      ],
    ),
  );
  // Not disposed here: the dialog still rebuilds with it while it fades out, which crashed.
  final clean = name?.trim() ?? '';
  return clean.isEmpty ? null : clean;
}

Future<void> _settleUp(BuildContext context, String personId, String name, int balance) async {
  final store = SplitsStore.of(context.db);
  final db = context.db;
  final messenger = ScaffoldMessenger.of(context);
  final result = await showSheet<(int, bool)>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _SettleSheet(name: name, balance: balance),
  );
  if (result == null) return;
  final (cents, addIncome) = result;
  String? gid;
  if (addIncome && balance > 0) {
    final id = await db.addEntry(
      EntriesCompanion.insert(
        amountCents: cents,
        kind: EntryKind.income,
        category: 'Refund',
        note: Value('$name paid back'),
        date: DateTime.now(),
      ),
    );
    gid = await store.entryGid(id);
  }
  await store.update((b) => b.settleUp(personId, cents: cents, entryGid: gid));
  messenger.showOnly(
    SnackBar(persist: false, content: Text(balance > 0 ? 'Payment from $name saved' : 'Payment to $name saved')),
  );
}

class _SettleSheet extends StatefulWidget {
  const _SettleSheet({required this.name, required this.balance});
  final String name;
  final int balance;

  @override
  State<_SettleSheet> createState() => _SettleSheetState();
}

class _SettleSheetState extends State<_SettleSheet> {
  late final _amount = TextEditingController(text: moneyInput(widget.balance.abs()));
  bool _income = true;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final incoming = widget.balance > 0;
    final cents = parseMoney(_amount.text)?.abs() ?? 0;
    final full = widget.balance.abs();
    final currency = context.settings.currency;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              incoming ? '${widget.name} pays you' : 'You pay ${widget.name}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600),
              decoration: InputDecoration(prefixText: '${NumberFormat.simpleCurrency(name: currency).currencySymbol} '),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            Text(
              cents == 0
                  ? 'Enter an amount'
                  : cents < full
                  ? 'Part payment. ${money(full - cents, currency)} stays open.'
                  : cents == full
                  ? 'Clears the balance.'
                  : 'More than the balance. The rest turns around.',
              style: TextStyle(color: p.muted, fontSize: 13.5),
            ),
            if (incoming)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _income,
                onChanged: (v) => setState(() => _income = v ?? false),
                title: const Text('Add to the wallet'),
                subtitle: Text(
                  'Shows today as a refund. It does not count as income',
                  style: TextStyle(color: p.muted, fontSize: 13),
                ),
              ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: cents == 0
                    ? null
                    : () {
                        HapticFeedback.selectionClick();
                        Navigator.pop(context, (cents, incoming && _income));
                      },
                child: const Text('Save payment'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the split sheet: for a wallet [entry] (you paid its amount), for an [existing]
/// split, or blank for something someone else paid. [withPerson] starts with them included.
Future<void> openSplitSheet(BuildContext context, {Entry? entry, SplitRecord? existing, String? withPerson}) async {
  final store = SplitsStore.of(context.db);
  String? gid = existing?.entryGid;
  if (entry != null) gid = await store.entryGid(entry.id);
  if (!context.mounted) return;
  final record = existing ?? (gid == null ? null : store.book.value.forEntry(gid));
  await showSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => SplitSheet(entry: entry, entryGid: gid, existing: record, withPerson: withPerson),
  );
}

/// Picks who shares a cost and how: equally, by amount or by percentage, with a live preview.
class SplitSheet extends StatefulWidget {
  const SplitSheet({super.key, this.entry, this.entryGid, this.existing, this.withPerson});
  final Entry? entry;
  final String? entryGid;
  final SplitRecord? existing;
  final String? withPerson;

  @override
  State<SplitSheet> createState() => _SplitSheetState();
}

class _SplitSheetState extends State<SplitSheet> {
  late final SplitsStore _store = SplitsStore.of(context.db);
  late SplitMode _mode = widget.existing?.mode ?? SplitMode.equal;
  late String _payer = widget.existing?.paidBy ?? splitMe;
  late final List<String> _people = [
    if (widget.existing != null)
      for (final s in widget.existing!.shares) s.person
    else ...[splitMe, ?widget.withPerson],
  ];
  final _fields = <String, TextEditingController>{};
  late final _title = TextEditingController(
    text:
        widget.existing?.title ??
        (widget.entry == null ? '' : (widget.entry!.note.isEmpty ? widget.entry!.category : widget.entry!.note)),
  );
  late final _total = TextEditingController(
    text: widget.existing != null
        ? moneyInput(widget.existing!.totalCents)
        : (widget.entry == null ? '' : moneyInput(widget.entry!.amountCents)),
  );
  bool _saving = false;

  /// Linked to a wallet entry: its amount and payer are fixed.
  bool get _linked => widget.entry != null || widget.existing?.entryGid != null;

  int get _totalCents => _linked && widget.entry != null
      ? widget.entry!.amountCents
      : (parseMoney(_total.text)?.abs() ?? widget.existing?.totalCents ?? 0);

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e != null) {
      for (final s in e.shares) {
        if (s.person == e.paidBy) continue;
        _field(s.person).text = _mode == SplitMode.percent
            ? _percentText(e.totalCents == 0 ? 0 : s.cents * 100 / e.totalCents)
            : moneyInput(s.cents);
      }
    }
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    _title.dispose();
    _total.dispose();
    super.dispose();
  }

  TextEditingController _field(String person) => _fields.putIfAbsent(person, TextEditingController.new);

  static String _percentText(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');

  /// The shares as they stand, or an error to show instead.
  (List<SplitShare>?, String?) _preview(String currency) {
    final total = _totalCents;
    if (total <= 0) return (null, 'Enter the amount');
    if (_people.length < 2) return (null, 'Pick at least one other person');
    switch (_mode) {
      case SplitMode.equal:
        return (splitEqual(total, _people, payer: _payer), null);
      case SplitMode.amount:
        final typed = {
          for (final id in _people)
            if (id != _payer) id: parseMoney(_field(id).text)?.abs() ?? 0,
        };
        final rest = unassignedCents(total, typed.values);
        if (rest < 0) return (null, '${money(-rest, currency)} more than the total');
        if (!_people.contains(_payer) && rest > 0) return (null, '${money(rest, currency)} left to assign');
        return (splitByAmount(total, typed, payer: _payer), null);
      case SplitMode.percent:
        final typed = {
          for (final id in _people)
            if (id != _payer) id: double.tryParse(_field(id).text.replaceAll(',', '.').trim()) ?? 0,
        };
        final sum = typed.values.fold(0.0, (a, b) => a + b);
        if (sum > 100.0001) return (null, 'Adds up to more than 100%');
        if (!_people.contains(_payer) && sum < 99.9999) return (null, '${_percentText(100 - sum)}% left to assign');
        return (splitByPercent(total, typed, payer: _people.contains(_payer) ? _payer : _people.first), null);
    }
  }

  Future<void> _addPerson() async {
    final name = await _askName(context);
    if (name == null || !mounted) return;
    String? id;
    await _store.update((b) {
      final (next, newId) = b.addPerson(name);
      id = newId;
      return next;
    });
    if (!mounted || id == null) return;
    setState(() {
      if (!_people.contains(id)) _people.add(id!);
    });
  }

  Future<void> _save(List<SplitShare> shares) async {
    if (_saving) return;
    _saving = true;
    final e = widget.existing;
    final record = SplitRecord(
      id: e?.id ?? newSplitId(),
      entryGid: widget.entryGid ?? e?.entryGid,
      date: e?.date ?? widget.entry?.date ?? DateTime.now(),
      title: _title.text.trim(),
      totalCents: _totalCents,
      paidBy: _payer,
      shares: [
        for (final s in shares)
          if (s.cents > 0 || s.person == _payer)
            s.copyWith(settled: e?.shares.any((o) => o.person == s.person && o.settled && o.cents == s.cents) ?? false),
      ],
      mode: _mode,
    );
    await _store.update((b) => b.putRecord(record));
    if (mounted) Navigator.pop(context);
  }

  Future<void> _remove() async {
    final e = widget.existing;
    if (e == null) return;
    final messenger = ScaffoldMessenger.of(context);
    await _store.update((b) => b.removeRecord(e.id));
    if (mounted) Navigator.pop(context);
    messenger.showOnly(
      SnackBar(
        persist: false,
        content: const Text('Split removed'),
        action: SnackBarAction(label: 'Undo', onPressed: () => _store.update((b) => b.putRecord(e))),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final currency = context.settings.currency;
    return ValueListenableBuilder<SplitBook>(
      valueListenable: _store.book,
      builder: (context, book, _) {
        final (shares, error) = _preview(currency);
        final everyone = [splitMe, for (final person in book.people) person.id];
        return Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(widget.existing == null ? 'Split' : 'Edit split', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 12),
                if (_linked)
                  Text(
                    '${_title.text.isEmpty ? 'Expense' : _title.text} · ${money(_totalCents, currency)}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.muted),
                  )
                else ...[
                  TextField(
                    controller: _total,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600),
                    decoration: InputDecoration(
                      hintText: '0.00',
                      prefixText: '${NumberFormat.simpleCurrency(name: currency).currencySymbol} ',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _title,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(hintText: 'What was it for'),
                  ),
                ],
                const SizedBox(height: 16),
                Text(
                  'With',
                  style: TextStyle(color: p.muted, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final id in everyone)
                      FilterChip(
                        showCheckmark: false,
                        label: Text(book.nameOf(id)),
                        selected: _people.contains(id),
                        onSelected: (on) => setState(() => on ? _people.add(id) : _people.remove(id)),
                      ),
                    ActionChip(
                      avatar: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Add person'),
                      onPressed: _addPerson,
                    ),
                  ],
                ),
                if (!_linked) ...[
                  const SizedBox(height: 16),
                  Text(
                    'Paid by',
                    style: TextStyle(color: p.muted, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final id in everyone)
                        ChoiceChip(
                          showCheckmark: false,
                          label: Text(book.nameOf(id)),
                          selected: _payer == id,
                          onSelected: (_) => setState(() => _payer = id),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerLeft,
                  child: PillToggle<SplitMode>(
                    dense: true,
                    options: const [
                      (SplitMode.equal, 'Equally'),
                      (SplitMode.amount, 'Amounts'),
                      (SplitMode.percent, '%'),
                    ],
                    value: _mode,
                    onChanged: (m) => setState(() {
                      _mode = m;
                      for (final c in _fields.values) {
                        c.clear();
                      }
                    }),
                  ),
                ),
                const SizedBox(height: 10),
                for (final id in _people)
                  _ShareRow(
                    name: book.nameOf(id),
                    cents: shares?.where((s) => s.person == id).fold<int>(0, (a, s) => a + s.cents),
                    currency: currency,
                    mode: _mode,
                    controller: _mode == SplitMode.equal || id == _payer ? null : _field(id),
                    note: id == _payer && _mode != SplitMode.equal ? 'the rest' : null,
                    onChanged: () => setState(() {}),
                  ),
                const SizedBox(height: 6),
                Text(
                  error ??
                      (shares == null
                          ? ''
                          : 'Your share ${money(shares.where((s) => s.person == splitMe).fold(0, (a, s) => a + s.cents), currency)}'),
                  style: TextStyle(color: error == null ? p.muted : p.danger, fontSize: 13.5),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    if (widget.existing != null)
                      TextButton(
                        style: TextButton.styleFrom(foregroundColor: p.danger),
                        onPressed: _remove,
                        child: const Text('Remove split'),
                      ),
                    const Spacer(),
                    FilledButton(onPressed: shares == null ? null : () => _save(shares), child: const Text('Save')),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ShareRow extends StatelessWidget {
  const _ShareRow({
    required this.name,
    required this.cents,
    required this.currency,
    required this.mode,
    required this.controller,
    required this.onChanged,
    this.note,
  });
  final String name;
  final int? cents;
  final String currency;
  final SplitMode mode;
  final TextEditingController? controller;
  final VoidCallback onChanged;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (note != null) Text(note!, style: TextStyle(color: p.muted, fontSize: 12.5)),
              ],
            ),
          ),
          if (controller != null) ...[
            const SizedBox(width: 8),
            SizedBox(
              width: 84,
              child: TextField(
                controller: controller,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textAlign: TextAlign.end,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '0',
                  suffixText: mode == SplitMode.percent ? '%' : null,
                ),
                onChanged: (_) => onChanged(),
              ),
            ),
          ],
          const SizedBox(width: 10),
          SizedBox(
            width: 78,
            child: Text(
              cents == null ? '' : money(cents!, currency),
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]),
            ),
          ),
        ],
      ),
    );
  }
}
