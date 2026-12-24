import 'package:drift/drift.dart' show OrderingTerm;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/db/database.dart';
import '../../core/finance/bank_consent.dart';
import '../../core/finance/bank_link.dart';
import '../../core/finance/bank_provider.dart';
import '../../core/finance/enable_banking.dart';
import '../../core/finance/finance_sync.dart';
import '../../core/finance/secrets.dart';
import '../../core/finance/trading212.dart';
import '../../core/first_start.dart' show startCountryKey;
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';

import 'package:hub/core/snack.dart';

/// Where banks and the broker are linked, synced and checked: keys on this device, the state of
/// each link, a Sync now button and the log of recent runs with their errors.
class ConnectionsPage extends StatefulWidget {
  const ConnectionsPage({super.key, this.secrets});

  /// For tests.
  final FinanceSecrets? secrets;

  @override
  State<ConnectionsPage> createState() => _ConnectionsPageState();
}

class _ConnectionsPageState extends State<ConnectionsPage> {
  late final FinanceSecrets _secrets = widget.secrets ?? FinanceSecrets();
  bool? _hasT212;
  bool? _hasEb;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final t = await _secrets.trading212();
    final e = await _secrets.enableBanking();
    if (mounted) {
      setState(() {
        _hasT212 = t != null;
        _hasEb = e != null;
      });
    }
  }

  Future<void> _syncNow() async {
    final messenger = ScaffoldMessenger.of(context);
    final r = await FinanceSync(context.db, secrets: _secrets).run();
    if (!mounted) return;
    messenger.showOnly(
      SnackBar(
        persist: false,
        content: Text(
          r.ok
              ? (r.added == 0 ? 'Up to date' : '${r.added} new ${r.added == 1 ? 'item' : 'items'}')
              : r.errors.first.split(': ').skip(1).join(': '),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final db = context.db;
    final keysHere = (_hasT212 ?? false) || (_hasEb ?? false);
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Connections',
          style: TextStyle(fontFamily: display, fontSize: 20, fontWeight: FontWeight.w500, letterSpacing: -0.3),
        ),
        actions: [
          ValueListenableBuilder<bool>(
            valueListenable: FinanceSync.running,
            builder: (context, busy, _) => TextButton.icon(
              onPressed: busy || !keysHere ? null : _syncNow,
              icon: busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.sync_rounded),
              label: const Text('Sync now'),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: StreamBuilder<List<FinConnection>>(
        stream: db.select(db.finConnections).watch(),
        builder: (context, snap) {
          final conns = snap.data ?? const <FinConnection>[];
          final t212 = conns.where((c) => c.provider == 'trading212').firstOrNull;
          final banks = conns.where((c) => c.provider == 'enablebanking').toList();
          return ListView(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 32 + MediaQuery.paddingOf(context).bottom),
            children: [
              ContentWidth(
                child: Text(
                  keysHere
                      ? 'This device holds the keys, so it fetches your data: when the app opens (at most once an hour), '
                            'every 6 hours while it stays open, and when you tap Sync now. Your other devices get it through sync.'
                      : 'Keys live only on the device you enter them on. That device fetches the data and your other '
                            'devices receive it through sync. Pick the one that is on most, like the laptop.',
                  style: TextStyle(color: p.muted, fontSize: 14, height: 1.4),
                ),
              ),
              const SizedBox(height: 16),
              ContentWidth(
                child: GroupSection(
                  title: 'Broker',
                  child: _LinkTile(
                    name: 'Trading 212',
                    initials: 'T',
                    color: const Color(0xFF2B6CB0),
                    status: _status(t212, keyHere: _hasT212, kind: 'API key'),
                    warn: t212?.status == 'error',
                    action: _hasT212 == true ? 'Change key' : 'Add key',
                    onAction: () async {
                      if (await _editTrading212(context, _secrets)) {
                        await _load();
                        if (mounted) _syncNow();
                      }
                    },
                    onRemove: _hasT212 == true
                        ? () async {
                            await _secrets.forgetTrading212();
                            await _load();
                          }
                        : null,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              ContentWidth(
                child: GroupSection(
                  title: 'Banks',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _LinkTile(
                        name: 'Enable Banking',
                        initials: 'E',
                        color: const Color(0xFF1F7A5A),
                        status: _hasEb == true
                            ? 'Application key on this device'
                            : 'Not set up. Free for your own accounts.',
                        action: _hasEb == true ? 'Change key' : 'Set up',
                        onAction: () async {
                          if (await _editEnableBanking(context, _secrets)) await _load();
                        },
                        onRemove: _hasEb == true
                            ? () async {
                                await _secrets.forgetEnableBanking();
                                await _load();
                              }
                            : null,
                        onCheck: _hasEb == true ? () => _checkBankSetup(context, _secrets) : null,
                      ),
                      for (final b in banks) ...[
                        const Divider(indent: 64),
                        _BankTile(
                          bank: b,
                          status: _status(b, keyHere: _hasEb, kind: 'consent'),
                          canAct: _hasEb == true,
                          onReconnect: () => linkBank(context, _secrets, reconnect: b),
                          onDisconnect: () => _disconnect(b),
                        ),
                      ],
                      if (_hasEb == true) ...[
                        const Divider(indent: 64),
                        ListTile(
                          leading: CircleAvatar(
                            radius: 18,
                            backgroundColor: p.surface,
                            child: Icon(Icons.add_rounded, color: p.accent),
                          ),
                          title: Text(banks.isEmpty ? 'Link a bank' : 'Link another bank'),
                          subtitle: Text(
                            'More than 2,500 banks in Europe. Read-only.',
                            style: TextStyle(color: p.muted),
                          ),
                          onTap: () => linkBank(context, _secrets),
                        ),
                      ] else
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                          child: Text(
                            'Set up the Enable Banking key first, then link your banks here.',
                            style: TextStyle(color: p.muted, fontSize: 13.5, height: 1.35),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              ContentWidth(child: _SyncLog(db: db)),
              const SizedBox(height: 16),
              ContentWidth(
                child: Text(
                  'Read-only everywhere: nothing here can place trades or make payments. Keys stay in this device\'s '
                  'secure storage and are never synced, backed up or sent anywhere except to Trading 212 and Enable Banking.',
                  style: TextStyle(color: p.muted, fontSize: 13, height: 1.35),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _disconnect(FinConnection b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Disconnect ${b.institution}?'),
        content: const Text(
          'The consent ends at the bank. Its transactions stay, and its cards go back to being kept by hand.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Disconnect')),
        ],
      ),
    );
    if (ok == true && mounted) await BankLinker(context.db, secrets: _secrets).disconnect(b);
  }

  String _status(FinConnection? c, {required bool? keyHere, required String kind}) =>
      connectionStatusText(c, keyHere: keyHere, now: DateTime.now());
}

/// The line under a bank or broker on Connections: how the last sync went and how long the bank
/// consent has left. Within [consentWarnDays] it leads with "ABN AMRO access ends in 5 days"; where the
/// bank key is not on this device it says to reconnect on the computer.
@visibleForTesting
String connectionStatusText(FinConnection? c, {required bool? keyHere, required DateTime now}) {
  if (c == null) return keyHere == true ? 'Key saved, not synced yet' : 'Not connected';
  final parts = <String>[];
  final level = consentLevel(c, now);
  final days = consentDaysLeft(c, now);
  if (level == ConsentLevel.ended) {
    parts.add('Consent ended, reconnect needed');
  } else if (level == ConsentLevel.warn) {
    parts.add(bankAccessEndsText(c.institution, days));
  }
  if (level != ConsentLevel.ended) {
    if (c.status == 'error' && c.lastError.isNotEmpty) {
      parts.add(c.lastError);
    } else if (c.lastSyncAt != null) {
      parts.add('Synced ${relativeTime(c.lastSyncAt!, now: now)}');
    }
  }
  if (level == ConsentLevel.info) parts.add(accessEndsText(days));
  if (keyHere == false) {
    final needs = level == ConsentLevel.warn || level == ConsentLevel.ended;
    parts.add(needs ? reconnectHint(keyHere: false) : 'fetched by another device');
  }
  return parts.isEmpty ? 'Connected' : parts.join(' · ');
}

class _LinkTile extends StatelessWidget {
  const _LinkTile({
    required this.name,
    required this.initials,
    required this.color,
    required this.status,
    this.warn = false,
    this.action,
    this.onAction,
    this.onRemove,
    this.onCheck,
  });

  final String name;
  final String initials;
  final Color color;
  final String status;
  final bool warn;
  final String? action;
  final VoidCallback? onAction;
  final VoidCallback? onRemove;
  final VoidCallback? onCheck;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ListTile(
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: color,
        child: Text(
          initials,
          style: TextStyle(color: textOn(color), fontWeight: FontWeight.w600),
        ),
      ),
      title: Text(name, style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: Text(status, style: TextStyle(color: warn ? p.danger : p.muted)),
      trailing: onRemove != null
          ? PopupMenuButton<String>(
              tooltip: 'Key options',
              icon: const Icon(Icons.more_horiz_rounded),
              onSelected: (v) => switch (v) {
                'remove' => onRemove!(),
                'check' => onCheck?.call(),
                _ => onAction?.call(),
              },
              itemBuilder: (_) => [
                if (onCheck != null) const PopupMenuItem(value: 'check', child: Text('Check setup')),
                PopupMenuItem(value: 'change', child: Text(action ?? 'Change key')),
                const PopupMenuItem(value: 'remove', child: Text('Remove key from this device')),
              ],
            )
          : action == null
          ? null
          : TextButton(onPressed: onAction, child: Text(action!)),
    );
  }
}

class _BankTile extends StatelessWidget {
  const _BankTile({
    required this.bank,
    required this.status,
    required this.canAct,
    required this.onReconnect,
    required this.onDisconnect,
  });

  final FinConnection bank;
  final String status;
  final bool canAct;
  final VoidCallback onReconnect;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final warn = needsAttention([bank], DateTime.now()).isNotEmpty;
    return ListTile(
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: Color(BankLinker.colorFor(bank.institution)),
        child: Text(
          bank.institution.isEmpty ? '?' : bank.institution[0],
          style: TextStyle(color: textOn(Color(BankLinker.colorFor(bank.institution))), fontWeight: FontWeight.w600),
        ),
      ),
      title: Text(bank.institution, style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: Text(status, style: TextStyle(color: warn ? p.danger : p.muted)),
      trailing: !canAct
          ? null
          : warn
          ? TextButton(onPressed: onReconnect, child: const Text('Reconnect'))
          : PopupMenuButton<String>(
              tooltip: 'Bank options',
              icon: const Icon(Icons.more_horiz_rounded),
              onSelected: (v) => v == 'reconnect' ? onReconnect() : onDisconnect(),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'reconnect', child: Text('Reconnect now')),
                PopupMenuItem(value: 'disconnect', child: Text('Disconnect')),
              ],
            ),
    );
  }
}

/// Runs [BankLinker.checkSetup] and shows each check as a line with a tick or a cross.
Future<void> _checkBankSetup(BuildContext context, FinanceSecrets secrets) async {
  final checks = BankLinker(context.db, secrets: secrets).checkSetup();
  await showDialog<void>(
    context: context,
    builder: (d) {
      final p = Palette.of(d);
      return AlertDialog(
        title: const Text('Bank setup'),
        content: FutureBuilder<List<(bool, String)>>(
          future: checks,
          builder: (d, snap) {
            if (!snap.hasData) {
              return const Skeleton(lines: 3, leading: false, padding: EdgeInsets.symmetric(vertical: 4));
            }
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (ok, text) in snap.data!)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            ok ? Icons.check_rounded : Icons.close_rounded,
                            size: 18,
                            color: ok ? p.accent : p.danger,
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: SelectableText(text, style: const TextStyle(height: 1.35))),
                        ],
                      ),
                    ),
                ],
              ),
            );
          },
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Close'))],
      );
    },
  );
}

/// Picks a bank, opens its consent page, and waits for the approval to come back: by itself on a
/// phone (the return page opens Ember), or as a code pasted here on a computer.
Future<void> linkBank(BuildContext context, FinanceSecrets secrets, {FinConnection? reconnect}) async {
  final db = context.db;
  final linker = BankLinker(db, secrets: secrets);
  final messenger = ScaffoldMessenger.of(context);
  BankInstitution? bank;
  if (reconnect != null) {
    bank = BankInstitution(name: reconnect.institution, country: reconnect.country);
  } else {
    bank = await showSheet<BankInstitution>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _BankPicker(linker: linker),
    );
  }
  if (bank == null || !context.mounted) return;
  Uri url;
  try {
    url = await linker.start(bank, reconnect: reconnect?.id);
  } catch (e) {
    messenger.showOnly(SnackBar(persist: false, content: Text(e is BankException ? e.message : 'Could not start: $e')));
    return;
  }
  BankLinker.lastResult.value = null;
  await launchUrl(url, mode: LaunchMode.externalApplication);
  if (!context.mounted) return;
  final result = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _WaitForBank(linker: linker, bank: bank!.name),
  );
  if (result != null) messenger.showOnly(SnackBar(persist: false, content: Text(result)));
}

class _BankPicker extends StatefulWidget {
  const _BankPicker({required this.linker});
  final BankLinker linker;

  @override
  State<_BankPicker> createState() => _BankPickerState();
}

class _BankPickerState extends State<_BankPicker> {
  late String _country = _countries.keys.first;
  Future<List<BankInstitution>>? _banks;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// The person's own country first, when Ember knows it.
  late final Map<String, String> _countries = () {
    const all = BankLinker.countries;
    final own = context.settingsOnce.raw(startCountryKey);
    return {if (all.containsKey(own)) own!: all[own]!, ...all};
  }();

  void _load() => setState(() => _banks = widget.linker.institutions(_country));

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'Link a bank',
              style: TextStyle(fontFamily: display, fontSize: 22, fontWeight: FontWeight.w500, color: p.ink),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              children: [
                for (final MapEntry(key: code, value: name) in _countries.entries)
                  ChoiceChip(
                    label: Text(name),
                    selected: _country == code,
                    onSelected: (_) {
                      _country = code;
                      _load();
                    },
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(hintText: 'Search banks', prefixIcon: Icon(Icons.search_rounded)),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<BankInstitution>>(
              future: _banks,
              builder: (context, snap) {
                if (snap.hasError) {
                  final e = snap.error;
                  return Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      e is BankException ? e.message : 'Could not load the banks: $e',
                      style: TextStyle(color: p.danger),
                    ),
                  );
                }
                if (!snap.hasData) return const Skeleton(lines: 5, leading: false);
                final q = _search.text.trim().toLowerCase();
                final list = snap.data!.where((b) => q.isEmpty || b.name.toLowerCase().contains(q)).toList();
                if (list.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      'No bank by that name here. Revolut is under Lithuania.',
                      style: TextStyle(color: p.muted),
                    ),
                  );
                }
                return ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (context, i) => ListTile(
                    title: Text(list[i].name),
                    subtitle: list[i].maxConsentDays == null
                        ? null
                        : Text(
                            'Access for up to ${list[i].maxConsentDays! > 180 ? 180 : list[i].maxConsentDays} days',
                            style: TextStyle(color: p.muted),
                          ),
                    onTap: () => Navigator.pop(context, list[i]),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _WaitForBank extends StatefulWidget {
  const _WaitForBank({required this.linker, required this.bank});
  final BankLinker linker;
  final String bank;

  @override
  State<_WaitForBank> createState() => _WaitForBankState();
}

class _WaitForBankState extends State<_WaitForBank> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // On a phone the return page opens Ember and the link finishes by itself.
    BankLinker.lastResult.addListener(_onResult);
  }

  void _onResult() {
    // The app shows the result itself (see main.dart); just close.
    if (BankLinker.lastResult.value != null && mounted) Navigator.pop(context);
  }

  @override
  void dispose() {
    BankLinker.lastResult.removeListener(_onResult);
    _code.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    final parsed = BankLinker.parseReturn(_code.text);
    if (parsed == null) {
      setState(() => _error = 'Paste the code from the page the bank sent you to.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final msg = await widget.linker.complete(parsed.$1, state: parsed.$2);
      if (mounted) Navigator.pop(context, msg);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is BankException ? e.message : 'That did not work: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text('Approve at ${widget.bank}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Your browser opened your bank. Approve read-only access there. On a phone, Ember opens again by '
            'itself. On a computer, copy the code the last page shows and paste it here. If that page shows an '
            'error instead, copy the whole address from the browser\'s address bar and paste that.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _code,
            decoration: InputDecoration(
              labelText: 'Code',
              suffixIcon: IconButton(
                tooltip: 'Paste',
                icon: const Icon(Icons.content_paste_rounded),
                onPressed: () async {
                  final data = await Clipboard.getData('text/plain');
                  if (data?.text != null) setState(() => _code.text = data!.text!.trim());
                },
              ),
            ),
            autocorrect: false,
            onSubmitted: (_) => _finish(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: Palette.of(context).danger)),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _finish, child: Text(_busy ? 'Linking…' : 'Link')),
      ],
    );
  }
}

class _SyncLog extends StatelessWidget {
  const _SyncLog({required this.db});
  final AppDatabase db;

  static String _label(String source) => switch (source) {
    'fx' => 'Exchange rates',
    'trading212' => 'Trading 212',
    _ when source.startsWith('enablebanking:') => source.substring('enablebanking:'.length),
    _ => source,
  };

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return StreamBuilder<List<SyncRun>>(
      stream:
          (db.select(db.syncRuns)
                ..orderBy([(r) => OrderingTerm.desc(r.startedAt)])
                ..limit(30))
              .watch(),
      builder: (context, snap) {
        final runs = snap.data ?? const <SyncRun>[];
        return GroupSection(
          title: 'Sync log',
          child: runs.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('Nothing synced yet', style: TextStyle(color: p.muted)),
                )
              : Column(
                  children: [
                    for (final r in runs)
                      ListTile(
                        dense: true,
                        leading: Icon(
                          r.finishedAt == null
                              ? Icons.more_horiz_rounded
                              : r.ok
                              ? Icons.check_rounded
                              : Icons.error_outline_rounded,
                          color: r.ok || r.finishedAt == null ? p.muted : p.danger,
                          size: 20,
                        ),
                        title: Text(_label(r.source)),
                        subtitle: r.message.isEmpty
                            ? null
                            : Text(r.message, style: TextStyle(color: p.danger, fontSize: 13)),
                        trailing: Text(
                          '${r.ok && r.added > 0 ? '+${r.added} · ' : ''}${relativeTime(r.startedAt)}',
                          style: TextStyle(color: p.muted, fontSize: 13),
                        ),
                      ),
                  ],
                ),
        );
      },
    );
  }
}

/// Asks for the Trading 212 key and secret, checks them with one read-only call, and saves them.
Future<bool> _editTrading212(BuildContext context, FinanceSecrets secrets) async {
  final key = TextEditingController();
  final secret = TextEditingController();
  var demo = false;
  String? error;
  var busy = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => StatefulBuilder(
      builder: (d, set) => AlertDialog(
        title: const Text('Trading 212 API key'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'In Trading 212: Settings, API (Beta), Generate API key. Tick only the read permissions '
                '(account data, portfolio, history); leave order placing off. The secret is shown once.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: key,
                decoration: const InputDecoration(labelText: 'API key'),
                autocorrect: false,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: secret,
                decoration: const InputDecoration(labelText: 'API secret'),
                obscureText: true,
                autocorrect: false,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Practice (demo) account'),
                value: demo,
                onChanged: (v) => set(() => demo = v),
              ),
              if (error != null) Text(error!, style: TextStyle(color: Palette.of(d).danger)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    if (key.text.trim().isEmpty || secret.text.trim().isEmpty) {
                      set(() => error = 'Enter both the key and the secret.');
                      return;
                    }
                    set(() {
                      busy = true;
                      error = null;
                    });
                    try {
                      await Trading212Client(
                        apiKey: key.text.trim(),
                        apiSecret: secret.text.trim(),
                        demo: demo,
                      ).summary();
                      await secrets.setTrading212(key.text, secret.text, demo: demo);
                      if (d.mounted) Navigator.pop(d, true);
                    } catch (e) {
                      // Cancel closes the dialog while the check still runs.
                      if (!d.mounted) return;
                      set(() {
                        busy = false;
                        error = e is Trading212Exception ? e.message : 'Could not reach Trading 212.';
                      });
                    }
                  },
            child: Text(busy ? 'Checking…' : 'Save'),
          ),
        ],
      ),
    ),
  );
  // Not disposed here: the dialog still rebuilds with them while it fades out, which crashed.
  return ok ?? false;
}

/// Asks for the Enable Banking application id and its private key file, checks them, and saves them.
Future<bool> _editEnableBanking(BuildContext context, FinanceSecrets secrets) async {
  final id = TextEditingController();
  final pem = TextEditingController();
  String? error;
  String? info;
  var busy = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => StatefulBuilder(
      builder: (d, set) => AlertDialog(
        title: const Text('Enable Banking'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Create a Production application in the Enable Banking Control Panel, keep the .pem key file it '
                'downloads, then link your accounts there. Enter the application id and pick the key file.',
              ),
              TextButton.icon(
                onPressed: () => launchUrl(Uri.parse('https://enablebanking.com/cp/applications')),
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: const Text('Open the Control Panel'),
              ),
              TextField(
                controller: id,
                decoration: const InputDecoration(labelText: 'Application id'),
                autocorrect: false,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      pem.text.isEmpty ? 'No key file chosen' : 'Key file read',
                      style: TextStyle(color: Palette.of(d).muted),
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      try {
                        final f = (await FilePicker.pickFiles(type: FileType.any)).firstOrNull;
                        if (f == null) return;
                        final bytes = await f.xFile.readAsBytes();
                        if (d.mounted) set(() => pem.text = String.fromCharCodes(bytes));
                      } catch (_) {}
                    },
                    child: const Text('Choose .pem file'),
                  ),
                ],
              ),
              if (info != null) Text(info!),
              if (error != null) Text(error!, style: TextStyle(color: Palette.of(d).danger)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    if (id.text.trim().isEmpty || pem.text.trim().isEmpty) {
                      set(() => error = 'Enter the application id and choose the key file.');
                      return;
                    }
                    set(() {
                      busy = true;
                      error = null;
                    });
                    try {
                      final eb = EnableBanking(appId: id.text.trim(), privateKeyPem: pem.text);
                      final app = await eb.application();
                      await secrets.setEnableBanking(id.text, pem.text);
                      if (!d.mounted) return;
                      set(
                        () => info =
                            'Connected to "${app['name']}" (${app['active'] == true ? 'active' : 'not active yet'}).',
                      );
                      if (d.mounted) Navigator.pop(d, true);
                    } on FormatException catch (e) {
                      if (!d.mounted) return;
                      set(() {
                        busy = false;
                        error = e.message;
                      });
                    } catch (e) {
                      if (!d.mounted) return;
                      set(() {
                        busy = false;
                        error = '$e';
                      });
                    }
                  },
            child: Text(busy ? 'Checking…' : 'Save'),
          ),
        ],
      ),
    ),
  );
  // Not disposed here: the dialog still rebuilds with them while it fades out, which crashed.
  return ok ?? false;
}

/// A line at the top of Wallet when a bank or the broker needs the person: consent ending soon,
/// ended, or a sync failing. Tapping opens Connections.
class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    return StreamBuilder<List<FinConnection>>(
      stream: db.select(db.finConnections).watch(),
      builder: (context, snap) {
        final now = DateTime.now();
        final need = needsAttention(snap.data ?? const [], now);
        if (need.isEmpty) return const SizedBox.shrink();
        final c = need.first;
        final text = switch (c.status) {
          'expired' => '${c.institution}: consent ended. Reconnect to keep it up to date.',
          'error' => '${c.institution}: last sync failed. ${c.lastError}',
          _ => '${bankAccessEndsText(c.institution, consentDaysLeft(c, now))} · Reconnect',
        };
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: ContentWidth(
            child: Material(
              color: p.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: p.accent.withValues(alpha: 0.5)),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ConnectionsPage())),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
                  child: Row(
                    children: [
                      Icon(Icons.link_off_rounded, color: p.accent),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(text, style: TextStyle(color: p.ink)),
                      ),
                      Text(need.length > 1 ? '+${need.length - 1}' : '', style: TextStyle(color: p.muted)),
                      Icon(Icons.chevron_right_rounded, color: p.muted),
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
}
