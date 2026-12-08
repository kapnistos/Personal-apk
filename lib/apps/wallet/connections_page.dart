import 'package:drift/drift.dart' show OrderingTerm;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/db/database.dart';
import '../../core/finance/enable_banking.dart';
import '../../core/finance/finance_sync.dart';
import '../../core/finance/secrets.dart';
import '../../core/finance/trading212.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';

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
    messenger.showSnackBar(
      SnackBar(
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
          style: TextStyle(fontFamily: serif, fontSize: 20, fontWeight: FontWeight.w500, letterSpacing: -0.3),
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
                      ),
                      for (final b in banks) ...[
                        const Divider(indent: 64),
                        _LinkTile(
                          name: b.institution,
                          initials: b.institution.isEmpty ? '?' : b.institution[0],
                          color: p.muted,
                          status: _status(b, keyHere: _hasEb, kind: 'consent'),
                          warn: needsAttention([b], DateTime.now()).isNotEmpty,
                        ),
                      ],
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                        child: Text(
                          'Linking ABN AMRO, Revolut and Eurobank here comes in the next update. '
                          'Set up the Enable Banking key now and link the three accounts in its Control Panel.',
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

  String _status(FinConnection? c, {required bool? keyHere, required String kind}) {
    if (c == null) return keyHere == true ? 'Key saved, not synced yet' : 'Not connected';
    final parts = <String>[];
    if (c.status == 'expired') {
      parts.add('Consent ended, reconnect needed');
    } else if (c.status == 'error' && c.lastError.isNotEmpty) {
      parts.add(c.lastError);
    } else if (c.lastSyncAt != null) {
      parts.add('Synced ${relativeTime(c.lastSyncAt!)}');
    }
    if (c.validUntil != null && c.status != 'expired') {
      final d = consentDaysLeft(c, DateTime.now());
      parts.add(d <= 0 ? 'consent ends today' : 'consent ends in $d ${d == 1 ? 'day' : 'days'}');
    }
    if (keyHere == false) parts.add('fetched by another device');
    return parts.isEmpty ? 'Connected' : parts.join(' · ');
  }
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
  });

  final String name;
  final String initials;
  final Color color;
  final String status;
  final bool warn;
  final String? action;
  final VoidCallback? onAction;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ListTile(
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: color,
        child: Text(
          initials,
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
        ),
      ),
      title: Text(name, style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: Text(status, style: TextStyle(color: warn ? p.danger : p.muted)),
      trailing: onRemove != null
          ? PopupMenuButton<String>(
              tooltip: 'Key options',
              icon: const Icon(Icons.more_horiz_rounded),
              onSelected: (v) => v == 'remove' ? onRemove!() : onAction?.call(),
              itemBuilder: (_) => [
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
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  child: Text('Nothing synced yet.', style: TextStyle(color: p.muted)),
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
  key.dispose();
  secret.dispose();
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
                      final f = (await FilePicker.pickFiles(type: FileType.any)).firstOrNull;
                      if (f == null) return;
                      final bytes = await f.xFile.readAsBytes();
                      set(() => pem.text = String.fromCharCodes(bytes));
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
                      set(
                        () => info =
                            'Connected to "${app['name']}" (${app['active'] == true ? 'active' : 'not active yet'}).',
                      );
                      if (d.mounted) Navigator.pop(d, true);
                    } on FormatException catch (e) {
                      set(() {
                        busy = false;
                        error = e.message;
                      });
                    } catch (e) {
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
  id.dispose();
  pem.dispose();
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
          _ => () {
            final d = consentDaysLeft(c, now);
            return '${c.institution}: reconnect needed ${d <= 0 ? 'today' : 'within $d ${d == 1 ? 'day' : 'days'}'}.';
          }(),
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
