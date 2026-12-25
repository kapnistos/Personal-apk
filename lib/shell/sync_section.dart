import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/desk_window.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/sync/sync_service.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import 'background_sync.dart';
import 'desk_window_rows.dart';
import 'sync_details_page.dart';

/// Keeps devices the same through the owner's own computer: off, this is that computer, or connect to it.
class SyncSection extends StatefulWidget {
  const SyncSection({super.key, this.title = 'Sync'});
  final String title;

  @override
  State<SyncSection> createState() => _SyncSectionState();
}

class _SyncSectionState extends State<SyncSection> {
  final _url = TextEditingController();
  final _token = TextEditingController();
  bool _filled = false;
  String? _error;
  bool _busy = false;
  bool _finding = false;
  bool _pendingClient = false;
  List<String> _ips = [];

  @override
  void initState() {
    super.initState();
    SyncService.localAddresses().then((a) {
      if (mounted) setState(() => _ips = a);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_filled) return;
    _filled = true;
    final s = context.settings;
    _url.text = s.syncUrl;
    if (s.syncMode == 'client') _token.text = s.syncToken;
  }

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _setMode(String mode) async {
    final s = context.settings;
    setState(() {
      _error = null;
      _pendingClient = false;
    });
    if (mode == 'server') {
      await s.setSync(
        mode: 'server',
        token: s.syncToken.isEmpty || s.syncMode != 'server' ? SyncService.newToken() : s.syncToken,
      );
    } else if (mode == 'off') {
      await s.setSync(mode: 'off');
    } else {
      // Show the form; the current mode stays until Connect succeeds.
      setState(() => _pendingClient = true);
    }
  }

  /// Tries every address and looks around once. Before sync is set up only the key is known; the address it finds is
  /// filled in, and Connect stays a tap of its own.
  Future<void> _find() async {
    final sync = SyncService.instance;
    final settingUp = _pendingClient || context.settings.syncMode != 'client';
    if (settingUp && _token.text.trim().isEmpty) {
      setState(() => _error = 'Fill in the sync key first. It is on the computer, under Settings → Sync.');
      return;
    }
    setState(() {
      _finding = true;
      _error = null;
    });
    if (settingUp) {
      final found = await sync.findWith(_token.text);
      if (found != null && mounted) {
        _url.text = found.host;
        if (!found.sure) sync.olderFound.value = found.host;
      }
    } else {
      await sync.findComputer();
    }
    if (mounted) setState(() => _finding = false);
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await SyncService.test(_url.text, _token.text);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _busy = false;
        _error = err;
      });
      return;
    }
    await context.settings.setSync(mode: 'client', url: _url.text, token: _token.text);
    if (mounted) {
      setState(() {
        _busy = false;
        _pendingClient = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final p = Palette.of(context);
    final mode = _pendingClient ? 'client' : s.syncMode;
    return GroupSection(
      title: widget.title,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PillToggle<String>(
              options: const [('off', 'Off'), ('server', 'Server'), ('client', 'Connect')],
              value: mode,
              onChanged: _setMode,
            ),
            const SizedBox(height: 12),
            if (mode == 'off')
              Text(
                'Keep notes, tasks, calendars and the wallet the same on all your devices, through a computer of '
                'your own. Nothing goes to a cloud.\n\n'
                'Choose Server on the computer that is on most, then Connect on your phone.',
                style: TextStyle(color: p.muted, height: 1.45),
              ),
            if (mode == 'server') ...[
              Text(
                'Keep Ember open on this computer. On your phone, choose "Connect" and enter:',
                style: TextStyle(color: p.muted, height: 1.45),
              ),
              const SizedBox(height: 10),
              _copyRow(context, 'Address', _ips.firstOrNull ?? 'Not on a network'),
              _copyRow(context, 'Sync key', s.syncToken),
              if (_ips.length > 1)
                Text('Other addresses: ${_ips.skip(1).join(', ')}', style: TextStyle(color: p.muted, fontSize: 13)),
              ValueListenableBuilder<bool>(
                valueListenable: SyncService.instance.plainDevice,
                builder: (context, plain, _) => plain
                    ? Text(
                        'A device still syncs without encryption, so others on a shared network could read along. '
                        'Update Ember on it.',
                        style: TextStyle(color: p.danger, fontSize: 13),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
            if (mode == 'client') ...[
              TextField(
                controller: _url,
                decoration: const InputDecoration(hintText: 'Address of your computer, like 192.168.1.20'),
              ),
              ListenableBuilder(
                listenable: _url,
                builder: (context, _) => SyncService.readableOnTheWay(_url.text)
                    ? Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          'This address is on the internet and the connection is not encrypted, so others on the way '
                          'could read along. Your home address or a Tailscale address is safer.',
                          style: TextStyle(color: p.danger, fontSize: 13),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _token,
                decoration: const InputDecoration(hintText: 'Sync key'),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton(
                    onPressed: _busy ? null : _connect,
                    child: Text(_busy ? 'Checking…' : (s.syncMode == 'client' && !_pendingClient ? 'Save' : 'Connect')),
                  ),
                  if (s.syncMode == 'client')
                    OutlinedButton(onPressed: SyncService.instance.syncNow, child: const Text('Sync now')),
                ],
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _finding || _busy ? null : _find,
                  icon: const Icon(Icons.wifi_find_rounded, size: 18),
                  label: Text(_finding ? 'Looking…' : 'Find my computer'),
                ),
              ),
              SyncWhere(
                onUse: (host) {
                  _url.text = host;
                  _connect();
                },
              ),
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_error!, style: TextStyle(color: p.danger)),
              ),
            if (s.syncMode != 'off')
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: ValueListenableBuilder<String>(
                  valueListenable: SyncService.instance.status,
                  builder: (context, v, _) => Text(v, style: TextStyle(color: p.muted, fontSize: 13.5)),
                ),
              ),
            if (BackgroundSync.here && s.syncMode == 'client' && !_pendingClient)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Sync in the background'),
                subtitle: Text(
                  'A few times a day, on Wi-Fi, Ember syncs while it is closed, so the widget and your reminders '
                  'stay up to date.',
                  style: TextStyle(color: p.muted),
                ),
                value: BackgroundSync.on(s),
                onChanged: (on) => s.setRaw(BackgroundSync.key, on ? 'on' : 'off'),
              ),
            if (s.syncMode != 'off')
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SyncDetailsPage())),
                  child: const Text('Sync details'),
                ),
              ),
            if (DeskWindow.instance.here) const DeskWindowRows(),
          ],
        ),
      ),
    );
  }

  Widget _copyRow(BuildContext context, String label, String value) {
    final p = Palette.of(context);
    final name = Text(label, style: TextStyle(color: p.muted));
    final text = SelectableText(value, style: const TextStyle(fontWeight: FontWeight.w600));
    // At large text the name goes above what it names.
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          if (!large) SizedBox(width: 72, child: name),
          Expanded(
            child: large ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, text]) : text,
          ),
          IconButton(
            tooltip: 'Copy',
            icon: const Icon(Icons.copy_rounded, size: 18),
            onPressed: () => Clipboard.setData(ClipboardData(text: value)),
          ),
        ],
      ),
    );
  }
}

/// Which computer this device syncs with and where, or what looking for it came to. [onUse] takes the address of a
/// computer that only the person can recognise.
class SyncWhere extends StatelessWidget {
  const SyncWhere({super.key, this.onUse});
  final ValueChanged<String>? onUse;

  static const encryptedText = 'Encrypted: others on the same network can\'t read it.';
  static const plainText =
      'Not encrypted: Ember on your computer is too old for that, so others on a shared network could read along. '
      'Update Ember there.';

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), sync = SyncService.instance;
    final style = TextStyle(color: p.muted, height: 1.45);
    return ListenableBuilder(
      listenable: Listenable.merge([sync.place, sync.search, sync.olderFound, sync.encrypted]),
      builder: (context, _) {
        final older = sync.olderFound.value;
        final text = sync.search.value ?? (older == null ? sync.place.value?.text : null);
        if (older != null) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'A computer at $older answers like yours, but its Ember is too old to be sure. Only use it when your '
                'computer shows the same address under Settings → Sync. Updating Ember there makes this automatic.',
                style: style,
              ),
              if (onUse != null)
                TextButton(onPressed: () => onUse!(older), child: const Text('It is the same, use it')),
            ],
          );
        }
        final safe = sync.encrypted.value;
        if (text == null && safe == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (text != null) Text(text, style: style),
              if (safe != null)
                Text(safe ? encryptedText : plainText, style: safe ? style : style.copyWith(color: p.danger)),
            ],
          ),
        );
      },
    );
  }
}
