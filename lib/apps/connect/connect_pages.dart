import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/snack.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../ai/ai_service.dart' show AiSetup;
import '../made/made_background.dart';
import 'app_directory.dart';
import 'connections.dart';
import 'mcp_client.dart';

/// One app being connected, wherever it is shown. Only one at a time: there is one browser to sign in with.
class Connecting extends ChangeNotifier {
  Connecting._();
  static final instance = Connecting._();

  /// Swapped in tests.
  static Future<bool> Function(Uri page) openPage = _openPage;

  String? _url;
  void Function()? _cancel;
  bool _stopped = false;

  bool busy(String url) => _url == url;
  bool get any => _url != null;

  /// Whether the owner is at the app's own page now, rather than Ember asking what the app can do.
  bool get signingIn => _cancel != null;

  /// On an iPhone Ember stops as soon as another app is in front, so the page opens inside Ember there.
  static Future<bool> _openPage(Uri page) =>
      launchUrl(page, mode: Platform.isIOS ? LaunchMode.inAppBrowserView : LaunchMode.externalApplication);

  /// Connects and gives the connection, or throws [McpException] with why not. Null when the owner stopped it.
  Future<Connection?> connect(AppSettings settings, String name, String url) async {
    if (any) return null;
    _url = url;
    _stopped = false;
    notifyListeners();
    try {
      return await Connections(settings).connect(
        name,
        url,
        open: (page) async {
          // The answer comes back to Ember while the browser is in front.
          MadeBackground.wait('Connecting $name');
          return openPage(page);
        },
        started: (cancel) {
          _cancel = cancel;
          notifyListeners();
        },
      );
    } on McpException {
      if (_stopped) return null;
      rethrow;
    } finally {
      MadeBackground.wait(null);
      if (Platform.isIOS && _cancel != null) unawaited(closeInAppWebView().catchError((_) {}));
      _url = null;
      _cancel = null;
      notifyListeners();
    }
  }

  void stop() {
    _stopped = true;
    _cancel?.call();
  }
}

/// Connects [name] and says how it went. True when it is connected.
Future<bool> connectApp(BuildContext context, String name, String url) async {
  final settings = context.settingsOnce;
  final messenger = ScaffoldMessenger.of(context);
  void say(String s) => messenger.showOnly(SnackBar(persist: false, content: Text(s)));
  if (Connecting.instance.any) {
    say('Finish the one you are connecting first');
    return false;
  }
  try {
    final c = await Connecting.instance.connect(settings, name, url);
    if (c == null) return false;
    unawaited(HapticFeedback.lightImpact());
    say('${c.name} is connected');
    return true;
  } on McpException catch (e) {
    say(e.message);
  } catch (_) {
    say('$name could not be connected. Try again.');
  }
  return false;
}

/// The connected apps, for the Connections page.
class ConnectedApps extends StatelessWidget {
  const ConnectedApps({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = context.settings;
    final all = Connections(s).all;
    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GroupSection(
          title: 'Apps',
          children: [
            for (final c in all)
              Press(
                child: ListTile(
                  leading: AppMark(c.url),
                  title: Text(c.name),
                  subtitle: c.signedOut
                      ? Text('Sign in again', style: TextStyle(color: p.danger))
                      : Text(_count(c.usable.length)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(ConnectionPage(id: c.id)),
                ),
              ),
            Press(
              child: ListTile(
                leading: const RowIcon(Icons.add_rounded),
                title: const Text('Add an app'),
                subtitle: all.isEmpty ? const Text('Todoist, Notion, Dropbox, flights and more') : null,
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => push(const AddAppPage()),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 22),
          child: Text(
            all.isNotEmpty && !AiSetup(s).canUseTools
                ? 'Ember can use these when it runs on an AI key. Choose one in AI settings.'
                : 'Ember can look things up in these apps, and asks before it changes anything.',
            style: TextStyle(color: p.muted, fontSize: 13, height: 1.35),
          ),
        ),
      ],
    );
  }

  static String _count(int n) => n == 1 ? 'Can do 1 thing' : 'Can do $n things';
}

/// An app's mark: the one from the list, or a link for one the owner added.
class AppMark extends StatelessWidget {
  const AppMark(this.url, {super.key});
  final String url;

  @override
  Widget build(BuildContext context) {
    final a = knownAppAt(url);
    return AppGlyph(icon: a?.icon ?? Icons.link_rounded, color: a?.color ?? Palette.of(context).muted, size: 38);
  }
}

/// The apps Ember knows, and a field for any other.
class AddAppPage extends StatelessWidget {
  const AddAppPage({super.key});

  @override
  Widget build(BuildContext context) {
    final connections = Connections(context.settings);
    return Scaffold(
      appBar: HubBar(title: const Text('Add an app')),
      body: ListenableBuilder(
        listenable: Connecting.instance,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          children: [
            for (final (title, apps) in knownApps)
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: GroupSection(
                    title: title,
                    children: [for (final a in apps) _KnownRow(app: a, connection: connections.at(a.url))],
                  ),
                ),
              ),
            ContentWidth(
              child: GroupSection(
                title: 'Another app',
                children: [
                  Press(
                    child: ListTile(
                      leading: const RowIcon(Icons.link_rounded),
                      title: const Text('Connect with a link'),
                      subtitle: const Text('For an app that gives you an MCP address'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => showDialog<void>(context: context, builder: (_) => const _LinkDialog()),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _KnownRow extends StatelessWidget {
  const _KnownRow({required this.app, required this.connection});
  final KnownApp app;
  final Connection? connection;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final now = Connecting.instance;
    final busy = now.busy(app.url);
    final c = connection;
    final Widget end = busy
        ? TextButton(onPressed: now.signingIn ? now.stop : null, child: Text(now.signingIn ? 'Stop' : 'Connecting…'))
        : c != null && !c.signedOut
        ? Icon(Icons.check_rounded, color: p.positive, semanticLabel: 'Connected')
        : TextButton(
            onPressed: () => connectApp(context, app.name, app.url),
            child: Text(c == null ? 'Connect' : 'Sign in'),
          );
    return ListTile(
      leading: AppMark(app.url),
      title: Text(app.name),
      subtitle: Text(busy && now.signingIn ? 'Finish signing in, in your browser' : app.what),
      trailing: AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        child: KeyedSubtree(
          key: ValueKey(
            busy
                ? now.signingIn
                      ? 'stop'
                      : 'busy'
                : c != null && !c.signedOut,
          ),
          child: end,
        ),
      ),
      onTap: c == null
          ? null
          : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ConnectionPage(id: c.id))),
    );
  }
}

class _LinkDialog extends StatefulWidget {
  const _LinkDialog();

  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  final _name = TextEditingController(), _link = TextEditingController();
  String? _wrong;

  @override
  void dispose() {
    _name.dispose();
    _link.dispose();
    super.dispose();
  }

  /// "mcp.example.com" is Example.
  static String _named(Uri u) {
    final parts = u.host.split('.')..removeWhere((x) => const {'www', 'mcp', 'api'}.contains(x));
    final one = parts.isEmpty ? u.host : parts.first;
    return one[0].toUpperCase() + one.substring(1);
  }

  void _go() {
    final url = mcpAddress(_link.text);
    if (url == null) return setState(() => _wrong = 'Use a full web address that starts with https://');
    final page = Navigator.of(context);
    final name = _name.text.trim();
    final under = page.context;
    page.pop();
    unawaited(connectApp(under, name.isEmpty ? _named(url) : name, '$url'));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Connect with a link'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _link,
          autofocus: true,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: InputDecoration(hintText: 'https://mcp.example.com', errorText: _wrong),
          onChanged: (_) => _wrong == null ? null : setState(() => _wrong = null),
          onSubmitted: (_) => _go(),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Name (optional)'),
          onSubmitted: (_) => _go(),
        ),
        const SizedBox(height: 12),
        Text(
          'Only connect apps you trust. Ember sends them what a question needs.',
          style: TextStyle(color: Palette.of(context).muted, fontSize: 13, height: 1.35),
        ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      TextButton(onPressed: _go, child: const Text('Connect')),
    ],
  );
}

/// One connected app: what Ember may do there, signing in again, and disconnecting.
class ConnectionPage extends StatelessWidget {
  const ConnectionPage({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final connections = Connections(context.settings);
    final c = connections.byId(id);
    if (c == null) {
      return Scaffold(
        appBar: HubBar(title: const Text('Connections')),
        body: const SizedBox.shrink(),
      );
    }
    final looks = [
      for (final t in c.tools)
        if (t.readOnly) t,
    ];
    final changes = [
      for (final t in c.tools)
        if (!t.readOnly) t,
    ];
    Widget group(String title, List<McpTool> tools) => ContentWidth(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: GroupSection(
          title: title,
          indent: 16,
          children: [
            for (final t in tools)
              _UseRow(tool: t, use: c.useOf(t), onPick: (u) => connections.setUse(c.id, t.name, u)),
          ],
        ),
      ),
    );
    return Scaffold(
      appBar: HubBar(title: Text(c.name)),
      body: ListenableBuilder(
        listenable: Connecting.instance,
        builder: (context, _) {
          final now = Connecting.instance;
          final busy = now.busy(c.url);
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            children: [
              if (c.signedOut)
                ContentWidth(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 18),
                    child: GroupCard(
                      children: [
                        ListTile(
                          title: const Text('You are signed out'),
                          subtitle: Text('Sign in so Ember can use ${c.name} again'),
                          trailing: TextButton(
                            onPressed: busy ? now.stop : () => connectApp(context, c.name, c.url),
                            child: Text(busy ? 'Stop' : 'Sign in'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (looks.isNotEmpty) group('Looks things up', looks),
              if (changes.isNotEmpty) group('Changes things', changes),
              ContentWidth(
                child: GroupCard(
                  children: [
                    Press(
                      child: ListTile(
                        title: const Text('Check for new features'),
                        trailing: busy ? const Text('Checking…') : null,
                        onTap: busy ? null : () => connectApp(context, c.name, c.url),
                      ),
                    ),
                    Press(
                      child: ListTile(
                        title: Text('Disconnect', style: TextStyle(color: p.danger)),
                        onTap: () => _disconnect(context, connections, c),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
                child: Text(Uri.parse(c.url).host, style: TextStyle(color: p.muted, fontSize: 13)),
              ),
            ],
          );
        },
      ),
    );
  }

  static Future<void> _disconnect(BuildContext context, Connections connections, Connection c) async {
    final page = Navigator.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Disconnect ${c.name}?'),
        content: Text('Ember forgets the sign-in. Nothing in ${c.name} changes.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text('Disconnect', style: TextStyle(color: Palette.of(d).danger)),
          ),
        ],
      ),
    );
    if (yes != true) return;
    page.pop();
    await connections.remove(c.id);
  }
}

class _UseRow extends StatelessWidget {
  const _UseRow({required this.tool, required this.use, required this.onPick});
  final McpTool tool;
  final McpUse use;
  final ValueChanged<McpUse> onPick;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return PopupMenuButton<McpUse>(
      tooltip: 'Choose for ${tool.label}',
      position: PopupMenuPosition.under,
      onSelected: onPick,
      itemBuilder: (_) => [
        for (final u in McpUse.values) CheckedPopupMenuItem(value: u, checked: u == use, child: Text(u.label)),
      ],
      child: ListTile(
        title: Text(tool.label, style: TextStyle(color: use == McpUse.off ? p.muted : null)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(use.label, style: TextStyle(color: p.muted, fontSize: 14)),
            const SizedBox(width: 4),
            Icon(Icons.unfold_more_rounded, size: 18, color: p.muted),
          ],
        ),
      ),
    );
  }
}
