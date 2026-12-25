import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/finance/duplicates.dart';
import '../../core/finance/fx.dart';
import '../../core/finance/wallet_currency.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'bank_import.dart';

/// Where one row of a bank file stands against what the wallet already holds.
enum ImportState {
  /// Not in the wallet.
  fresh,

  /// Read from a file before.
  imported,

  /// Looks like an entry that came in another way.
  match,

  /// In a currency without a known rate, so there is no honest amount in the wallet's currency.
  noRate,
}

/// A row of the file, ready to be added or left out.
class ImportRow {
  ImportRow({required this.tx, required this.currency, required this.walletCents, required this.state, this.match})
    : picked = state == ImportState.fresh;

  final ImportedTx tx;
  final String currency;

  /// Signed, in the wallet's currency (see wallet_currency.dart), or null without a rate.
  final int? walletCents;
  final ImportState state;

  /// The entry it looks like.
  final Entry? match;
  bool picked;

  bool get canPick => state == ImportState.fresh || state == ImportState.match;
}

/// Compares the rows of a file with the wallet. [accounts] renames the accounts the file names, and
/// [currency] is used for files that do not say theirs.
Future<List<ImportRow>> prepareImport(
  AppDatabase db,
  List<ImportedTx> txs, {
  Map<String, String> accounts = const {},
  String? currency,
}) async {
  if (txs.isEmpty) return const [];
  final entries = await db.select(db.entries).get();
  final keys = {for (final e in entries) ?e.importKey};
  final byCents = <int, List<Entry>>{};
  for (final e in entries) {
    (byCents[e.amountCents] ??= []).add(e);
  }
  final rates = EcbRates(db);
  final wallet = await walletCurrency(db);
  final known = <(String, String), double?>{};
  // One entry can only be one of the rows.
  final taken = <int>{};
  final out = <ImportRow>[];
  for (final (i, tx) in txs.indexed) {
    final cur = currency ?? tx.currency;
    final at = (cur, dayKey(tx.date));
    if (!known.containsKey(at)) known[at] = await rates.rateBetween(cur, wallet, tx.date);
    final rate = known[at];
    final cents = rate == null
        ? null
        : cur == wallet
        ? tx.amountCents
        : await rates.convert(tx.amountCents, cur, wallet, tx.date);
    if (keys.contains(tx.key)) {
      out.add(ImportRow(tx: tx, currency: cur, walletCents: cents, state: ImportState.imported));
      continue;
    }
    if (cents == null) {
      out.add(ImportRow(tx: tx, currency: cur, walletCents: null, state: ImportState.noRate));
      continue;
    }
    final asEntry = Entry(
      id: -1 - i,
      amountCents: cents.abs(),
      kind: tx.kind,
      category: tx.category,
      note: tx.description,
      account: accounts[tx.account] ?? tx.account,
      date: tx.date,
      importKey: tx.key,
      currency: cur,
      counterparty: '',
      source: 'csv',
      categoryLocked: false,
    );
    Entry? match;
    for (final e in byCents[cents.abs()] ?? const <Entry>[]) {
      if (!taken.contains(e.id) && looksLikeSamePayment(asEntry, e)) {
        match = e;
        break;
      }
    }
    if (match != null) taken.add(match.id);
    out.add(
      ImportRow(
        tx: tx,
        currency: cur,
        walletCents: cents,
        state: match == null ? ImportState.fresh : ImportState.match,
        match: match,
      ),
    );
  }
  return out;
}

/// Adds the picked rows. Returns how many came in; one that is there already is left out.
Future<int> saveImport(AppDatabase db, List<ImportRow> rows, {Map<String, String> accounts = const {}}) async {
  final wallet = await walletCurrency(db);
  return db.insertEntries([
    for (final r in rows)
      if (r.picked && r.canPick)
        EntriesCompanion.insert(
          amountCents: r.walletCents!.abs(),
          kind: r.tx.kind,
          category: r.tx.category,
          note: Value(r.tx.description),
          account: Value(accounts[r.tx.account] ?? r.tx.account),
          date: r.tx.date,
          importKey: Value(r.tx.key),
          source: const Value('csv'),
          currency: Value(r.currency),
          originalCents: r.currency == wallet ? const Value.absent() : Value(r.tx.amountCents.abs()),
        ),
  ]);
}

/// What is in a bank file before any of it is added: which rows are new, which are there already, and
/// into which account they go. Pops with the number of rows added.
class ImportPreviewPage extends StatefulWidget {
  const ImportPreviewPage({super.key, required this.result});
  final ImportResult result;

  @override
  State<ImportPreviewPage> createState() => _ImportPreviewPageState();
}

class _ImportPreviewPageState extends State<ImportPreviewPage> {
  List<ImportRow>? _rows;
  final _accounts = <String, String>{};
  List<String> _known = const [];
  List<String> _currencies = const ['EUR'];

  /// What a file that does not say its currency is taken for: the wallet's own, until another is picked.
  String? _currency;
  bool _started = false;
  bool _saving = false;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!widget.result.currencyKnown) _currency = context.settings.currency;
    _load();
  }

  Future<void> _load() async {
    final db = context.db;
    final accounts = await db.select(db.accounts).get();
    _known = [for (final a in accounts) a.name];
    var rows = await prepareImport(db, widget.result.rows, currency: _currency);
    if (rows.any((r) => r.state == ImportState.noRate)) {
      try {
        await EcbRates(db).refresh();
        rows = await prepareImport(db, widget.result.rows, currency: _currency);
      } catch (_) {
        // Offline: those rows stay out, and the page says why.
      }
    }
    final stored = await db.customSelect('SELECT DISTINCT currency AS c FROM fx_rates ORDER BY currency').get();
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _currencies = {?_currency, 'EUR', for (final r in stored) r.read<String>('c')}.toList();
    });
  }

  Future<void> _again() async {
    final rows = await prepareImport(context.db, widget.result.rows, accounts: _accounts, currency: _currency);
    if (mounted) setState(() => _rows = rows);
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final n = await saveImport(context.db, _rows!, accounts: _accounts);
      if (mounted) Navigator.pop(context, n);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Nothing was added: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final rows = _rows;
    final picked = rows?.where((r) => r.picked).length ?? 0;
    return Scaffold(
      appBar: HubBar(title: Text('Import from ${widget.result.format}')),
      body: rows == null
          ? const ContentWidth(child: Skeleton(lines: 5))
          : CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: ContentWidth(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _head(p, rows)),
                    ),
                  ),
                ),
                for (final (state, title, note) in [
                  (ImportState.fresh, 'New', null),
                  (
                    ImportState.match,
                    'Probably in your wallet already',
                    'Same amount and name as an entry you have. Tick one to add it anyway.',
                  ),
                  (
                    ImportState.noRate,
                    'No exchange rate',
                    'Ember has no rate for this currency, so it cannot say what this is in '
                        '${context.settings.currency == 'EUR' ? 'euros' : context.settings.currency}. '
                        'Go online and try again.',
                  ),
                  (ImportState.imported, 'Imported before', 'These are skipped.'),
                ])
                  ..._section(p, title, note, [
                    for (final r in rows)
                      if (r.state == state) r,
                  ]),
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            ),
      bottomNavigationBar: rows == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_error case final error?)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text(error, style: TextStyle(color: p.danger)),
                          ),
                        FilledButton(
                          onPressed: picked == 0 || _saving ? null : _save,
                          child: Text(
                            picked == 0
                                ? 'Nothing to add'
                                : 'Add $picked ${picked == 1 ? 'transaction' : 'transactions'}',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  List<Widget> _head(Palette p, List<ImportRow> rows) {
    final dates = [for (final r in rows) r.tx.date]..sort();
    final day = DateFormat('d MMM y');
    int count(ImportState s) => rows.where((r) => r.state == s).length;
    final found = {for (final r in rows) r.tx.account};
    return [
      Text(
        '${rows.length} ${rows.length == 1 ? 'transaction' : 'transactions'}, '
        '${day.format(dates.first)} to ${day.format(dates.last)}',
        style: TextStyle(color: p.ink, fontSize: 15, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 4),
      Text(
        [
          '${count(ImportState.fresh)} new',
          if (count(ImportState.match) > 0) '${count(ImportState.match)} probably in your wallet',
          if (count(ImportState.imported) > 0) '${count(ImportState.imported)} imported before',
          if (count(ImportState.noRate) > 0) '${count(ImportState.noRate)} without a rate',
        ].join(' · '),
        style: TextStyle(color: p.muted, fontSize: 13.5),
      ),
      const SizedBox(height: 12),
      GroupCard(
        children: [
          for (final a in found)
            _Choice(
              label: found.length == 1 ? 'Account' : a,
              value: _accounts[a] ?? a,
              options: {a, ..._known}.toList(),
              onPick: (v) {
                _accounts[a] = v;
                _again();
              },
            ),
          if (!widget.result.currencyKnown)
            _Choice(
              label: 'Currency',
              value: _currency ?? 'EUR',
              options: _currencies,
              onPick: (v) {
                _currency = v;
                _again();
              },
            ),
        ],
      ),
      const SizedBox(height: 8),
      Text(
        'Categories are guessed. Tap an entry in your wallet later to change one.',
        style: TextStyle(color: p.muted, fontSize: 13),
      ),
    ];
  }

  List<Widget> _section(Palette p, String title, String? note, List<ImportRow> rows) {
    if (rows.isEmpty) return const [];
    final can = rows.first.canPick;
    final all = rows.every((r) => r.picked);
    return [
      SliverToBoxAdapter(
        child: ContentWidth(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '$title (${rows.length})',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.muted),
                      ),
                    ),
                    if (can)
                      TextButton(
                        onPressed: () => setState(() {
                          for (final r in rows) {
                            r.picked = !all;
                          }
                        }),
                        child: Text(all ? 'None' : 'All'),
                      ),
                  ],
                ),
                if (note != null) Text(note, style: TextStyle(color: p.muted, fontSize: 13)),
              ],
            ),
          ),
        ),
      ),
      SliverList.builder(
        itemCount: rows.length,
        itemBuilder: (context, i) => ContentWidth(
          child: _Row(row: rows[i], onChanged: can ? (v) => setState(() => rows[i].picked = v) : null),
        ),
      ),
    ];
  }
}

class _Choice extends StatelessWidget {
  const _Choice({required this.label, required this.value, required this.options, required this.onPick});
  final String label;
  final String value;
  final List<String> options;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return PopupMenuButton<String>(
      tooltip: 'Change',
      onSelected: onPick,
      itemBuilder: (_) => [for (final o in options) PopupMenuItem(value: o, child: Text(o))],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.muted, fontWeight: FontWeight.w500),
              ),
            ),
            Icon(Icons.arrow_drop_down_rounded, color: p.muted),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.row, required this.onChanged});
  final ImportRow row;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final tx = row.tx;
    final cents = row.walletCents;
    final wallet = context.settings.currency;
    final match = row.match;
    final sign = tx.kind == EntryKind.transfer ? 0 : tx.amountCents.sign;
    final other = row.currency != wallet;
    return CheckboxListTile(
      controlAffinity: ListTileControlAffinity.leading,
      value: row.picked,
      onChanged: onChanged == null ? null : (v) => onChanged!(v ?? false),
      title: Text(tx.description.isEmpty ? tx.category : tx.description, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          DateFormat('d MMM y').format(tx.date),
          if (match != null)
            'like ${match.note.trim().isEmpty ? match.category : match.note.trim()}, ${friendlyDay(match.date)}'
          else
            tx.category,
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: p.muted, fontSize: 13),
      ),
      secondary: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (cents != null)
            Text(
              money(cents, wallet, signed: sign != 0),
              style: TextStyle(fontWeight: FontWeight.w600, color: sign > 0 ? p.positive : p.ink),
            ),
          if (other || cents == null)
            Text(money(tx.amountCents, row.currency), style: TextStyle(fontSize: 11.5, color: p.muted)),
        ],
      ),
    );
  }
}
