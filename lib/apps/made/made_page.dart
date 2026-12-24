import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/db/database.dart';
import '../../core/diagnostics.dart';
import '../../core/mini_app.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/snack.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../../main.dart' show navigatorKey;
import '../../shell/menu_layout.dart' show setSideMenuIds, sideMenuIds;
import '../ai/agent_activity.dart';
import '../ai/ai_settings_sheet.dart' show showAiSettings;
import '../ai/ai_widgets.dart' show AiPill, aiColor;
import '../ai/hub_agent.dart';
import '../spaces/my_spaces.dart' show mySpaceColors;
import '../spaces/pins.dart';
import 'made_background.dart';
import 'made_bridge.dart';
import 'made_builder.dart';
import 'made_model.dart';
import 'made_runner.dart';

/// The id a made app has in the menu and on Home.
String madeMenuId(String uid) => 'made:$uid';

/// Made apps as Home tiles and menu entries. With [now], only those meant to show at that time.
List<MiniApp> madeMiniApps(List<MadeApp> apps, {DateTime? now, Map<String, String> status = const {}}) => [
  for (final a in apps)
    if (now == null || a.schedule.shownAt(now))
      MiniApp(
        id: madeMenuId(a.uid),
        title: a.name,
        subtitle: !a.built
            ? (MadeBuilds.instance.job(a.uid)?.running ?? false)
                  ? 'Being built…'
                  : 'Not finished'
            : status[a.uid] ?? (a.description.isEmpty ? 'Made by Ember' : a.description),
        icon: madeIcon(a.icon),
        color: Color(a.color),
        builder: (_) => MadeAppPage(uid: a.uid),
      ),
];

/// Hands down the made apps as [MiniApp]s and keeps them current: their names, the line each one wrote about itself,
/// a build going on, and for Home the hours each one shows.
class MadeAppsBuilder extends StatefulWidget {
  const MadeAppsBuilder({super.key, required this.builder, this.home = false});
  final Widget Function(BuildContext context, List<MiniApp> apps) builder;

  /// Only the apps meant to show now.
  final bool home;

  @override
  State<MadeAppsBuilder> createState() => _MadeAppsBuilderState();
}

class _MadeAppsBuilderState extends State<MadeAppsBuilder> {
  Timer? _minute;

  @override
  void dispose() {
    _minute?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WatchBuilder<List<MadeApp>>(
    watch: () => context.db.watchMadeApps(),
    builder: (context, snap) {
      final apps = snap.data ?? const <MadeApp>[];
      // The clock only matters when an app has hours.
      if (widget.home && apps.any((a) => !a.schedule.always)) {
        _minute ??= Timer.periodic(const Duration(minutes: 1), (_) {
          if (mounted) setState(() {});
        });
      }
      if (apps.isEmpty) return widget.builder(context, const []);
      return WatchBuilder<Map<String, String>>(
        watch: () => context.db.watchMadeStatus(),
        builder: (context, status) => ListenableBuilder(
          listenable: MadeBuilds.instance,
          builder: (context, _) => widget.builder(
            context,
            madeMiniApps(apps, now: widget.home ? DateTime.now() : null, status: status.data ?? const {}),
          ),
        ),
      );
    },
  );
}

/// Says a build ended, unless its page is open and shows it already.
void announceMadeBuild(MadeApp app, MadeJob job) {
  if (!MadeBackground.inFront) {
    unawaited(MadeBackground.notify(app, job));
    return;
  }
  final context = navigatorKey.currentContext;
  if (context == null || MadeAppPage.open.contains(app.uid)) return;
  final failed = job.stage == MadeStage.failed;
  ScaffoldMessenger.maybeOf(context)?.showOnly(
    SnackBar(
      persist: false,
      content: Text(MadeBackground.doneText(app, job)),
      action: SnackBarAction(label: failed ? 'See why' : 'Open', onPressed: () => openMadeApp(context, app.uid)),
    ),
  );
}

const madeIdeas = [
  'A gym log with sets, weights and a progress chart',
  'A daily word game with a streak',
  'A gift tracker with a budget per person',
  'A packing list I can reuse for every trip',
];

/// Asks what to build and starts it. Nothing to wait for: it has a card while it is built, and Ember says when it is
/// ready.
Future<void> newMadeApp(BuildContext context, {String text = ''}) async {
  final what = await _askText(
    context,
    title: 'New app',
    hint: 'What should it do? Say what you want to see, add and keep track of.',
    button: 'Build',
    ideas: madeIdeas,
    text: text,
  );
  if (what == null || !context.mounted) return;
  ScaffoldMessenger.of(context).showOnly(const SnackBar(persist: false, content: Text(madeStarted)));
  await MadeBuilds.instance.create(context.db, context.settingsOnce, what: what);
}

/// What to expect while it is built, which depends on what the phone allows.
String get madeGoesOn => Platform.isIOS
    ? 'This takes a minute or a few. You can leave this page. If you close Ember it starts again when you open it.'
    : 'This takes a minute or a few. You can leave this page or Ember: it goes on, and Ember tells you when it is ready.';

const madeStarted = 'Building your app. Ember tells you when it is ready.';

Future<void> openMadeApp(BuildContext context, String uid) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => MadeAppPage(uid: uid)));

/// Asks what should be different and starts the change. Returns whether it did.
Future<bool> askMadeChange(BuildContext context, String uid, {String text = ''}) async {
  final ask = await _askText(
    context,
    title: 'Change this app',
    hint: 'What should be different? Add something, change how it looks, or say what is wrong.',
    button: 'Change',
    text: text,
  );
  if (ask == null || !context.mounted) return false;
  MadeBuilds.instance.change(context.db, context.settingsOnce, uid, ask);
  return true;
}

/// Asks first, then deletes the app with all it saved. Returns whether it is gone.
Future<bool> deleteMade(BuildContext context, MadeApp a) async {
  final ok = await _confirm(
    context,
    'Delete ${a.name}? Everything you saved in it goes too.',
    yes: 'Delete',
    danger: true,
  );
  if (!ok || !context.mounted) return false;
  final messenger = ScaffoldMessenger.of(context), settings = context.settingsOnce, db = context.db;
  MadeBuilds.instance.stop(a.uid);
  final undo = await db.deleteMadeApp(a.uid);
  final menu = sideMenuIds(settings), inMenu = menu.contains(madeMenuId(a.uid));
  if (inMenu) {
    await setSideMenuIds(settings, [
      for (final id in menu)
        if (id != madeMenuId(a.uid)) id,
    ]);
  }
  messenger.showOnly(
    SnackBar(
      persist: false,
      content: Text('${a.name} deleted'),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () async {
          await undo();
          if (inMenu) await setSideMenuIds(settings, menu);
        },
      ),
    ),
  );
  return true;
}

/// [from] is the made app that asks, named on top so its words are not taken for Ember's own.
Future<bool> _confirm(
  BuildContext context,
  String text, {
  required String yes,
  required bool danger,
  String? from,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        scrollable: true,
        title: from == null ? null : _From(from),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(
            style: danger
                ? FilledButton.styleFrom(backgroundColor: Palette.of(d).danger, foregroundColor: Palette.of(d).onAccent)
                : null,
            onPressed: () => Navigator.pop(d, true),
            child: Text(yes),
          ),
        ],
      ),
    ) ??
    false;

Future<String?> _askText(
  BuildContext context, {
  required String title,
  required String hint,
  required String button,
  List<String> ideas = const [],
  String text = '',
}) async {
  final c = TextEditingController(text: text);
  return showSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(ctx).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(ctx).textTheme.titleLarge),
          const SizedBox(height: 14),
          TextField(
            controller: c,
            autofocus: true,
            minLines: 3,
            maxLines: 8,
            maxLength: 4000,
            buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(hintText: hint, hintMaxLines: 3),
          ),
          if (ideas.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final i in ideas)
                  AiPill(
                    label: i,
                    onTap: () => c.value = TextEditingValue(
                      text: i,
                      selection: TextSelection.collapsed(offset: i.length),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: ListenableBuilder(
              listenable: c,
              builder: (ctx, _) => FilledButton(
                onPressed: c.text.trim().isEmpty ? null : () => Navigator.pop(ctx, c.text.trim()),
                child: Text(button),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _From extends StatelessWidget {
  const _From(this.name);
  final String name;

  @override
  Widget build(BuildContext context) => Text(
    'From $name',
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(color: Palette.of(context).muted, fontSize: 13),
  );
}

/// One made app: the page itself, or how its build is going.
class MadeAppPage extends StatefulWidget {
  const MadeAppPage({super.key, required this.uid, this.title = '', this.icon, this.color});
  final String uid;

  /// What is known already where it was tapped, so the page opens with its own name and not an empty one.
  final String title;
  final IconData? icon;
  final Color? color;

  /// Apps on screen now, so a finished build is not announced over its own page.
  static final open = <String>{};

  @override
  State<MadeAppPage> createState() => _MadeAppPageState();
}

class _MadeAppPageState extends State<MadeAppPage> implements MadeScreen {
  MadeBridge? _bridge;
  String _bridgeFor = '';
  final _problems = <String>[];

  /// What it was last asked about. A change can want something new while the page stays open.
  String _askedFor = '';
  bool _hideFailure = false;

  MadeBuilds get _builds => MadeBuilds.instance;

  @override
  void initState() {
    super.initState();
    MadeAppPage.open.add(widget.uid);
  }

  @override
  void dispose() {
    MadeAppPage.open.remove(widget.uid);
    super.dispose();
  }

  /// A new page or a new answer about what it may use starts the page afresh.
  MadeBridge _bridgeOf(MadeApp a) {
    final key = '${a.version}|${a.html.hashCode}|${a.granted}';
    if (_bridgeFor == key) return _bridge!;
    _bridgeFor = key;
    _problems.clear();
    return _bridge = MadeBridge(db: context.db, settings: context.settingsOnce, uid: a.uid, screen: this)
      ..onProblem = (p) {
        if (mounted && _bridgeFor == key) setState(() => _problems.add(p));
      };
  }

  Future<void> _change([String text = '']) async {
    if (await askMadeChange(context, widget.uid, text: text)) _hideFailure = false;
  }

  void _fix() {
    _hideFailure = false;
    _builds.repair(context.db, context.settingsOnce, widget.uid, [..._problems]);
  }

  Future<void> _delete(MadeApp a) async {
    final nav = Navigator.of(context);
    if (await deleteMade(context, a)) nav.pop();
  }

  Future<void> _ask(MadeApp a) async {
    final wants = joinNeeds([for (final n in a.unasked) n.id]);
    if (wants.isEmpty || wants == _askedFor) return;
    _askedFor = wants;
    await showMadeNeeds(context, a);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return WatchBuilder<MadeApp?>(
      watch: () => context.db.watchMadeApp(widget.uid),
      builder: (context, snap) => ListenableBuilder(
        listenable: _builds,
        builder: (context, _) {
          final app = snap.data;
          final job = _builds.job(widget.uid);
          if (app == null) {
            return Scaffold(
              appBar: HubBar(title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
              body: snap.connectionState == ConnectionState.waiting
                  ? (widget.icon == null
                        ? const SizedBox.shrink()
                        : MadeStandIn(icon: widget.icon!, color: widget.color ?? p.ink))
                  : const EmptyState(
                      icon: Icons.widgets_outlined,
                      title: 'This app is gone',
                      message: 'It was deleted here or on another device.',
                    ),
            );
          }
          _name = app.name;
          final running = job?.running ?? false;
          // Before anything below looks at the problems: a new page starts without the old one's.
          final bridge = app.built ? _bridgeOf(app) : null;
          if (app.built && !running && app.unasked.isNotEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _ask(app);
            });
          }
          return Scaffold(
            appBar: HubBar(
              title: Text(app.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              actions: [
                if (app.built)
                  IconButton(
                    tooltip: 'Change this app',
                    icon: const Icon(Icons.auto_awesome_rounded),
                    onPressed: running ? null : _change,
                  ),
                _menu(app, running),
              ],
            ),
            body: !app.built
                ? _Building(
                    job: job,
                    brief: app.brief,
                    onStop: () => _builds.stop(app.uid),
                    onRetry: () => _builds.retry(context.db, context.settingsOnce, app),
                    onAiSettings: () => showAiSettings(context),
                  )
                : Column(
                    children: [
                      if (running)
                        _Strip(
                          busy: true,
                          text: job!.stage == MadeStage.writing ? 'Changing it…' : job.stage.label,
                          action: 'Stop',
                          onAction: () => _builds.stop(app.uid),
                        )
                      else if (job != null && job.stage == MadeStage.failed && !_hideFailure)
                        _Strip(
                          text: job.error,
                          action: 'Try again',
                          onAction: () => _change(job.ask == 'Fix what broke' ? '' : job.ask),
                          onClose: () => setState(() => _hideFailure = true),
                        )
                      else if (_problems.isNotEmpty)
                        _Strip(
                          text: 'Something in this app broke.',
                          action: 'Fix it',
                          onAction: _fix,
                          onClose: () => setState(_problems.clear),
                        ),
                      Expanded(
                        child: ColoredBox(
                          color: p.background,
                          child: MadeRunner.instance.view(key: ValueKey(_bridgeFor), app: app, bridge: bridge!),
                        ),
                      ),
                    ],
                  ),
          );
        },
      ),
    );
  }

  Widget _menu(MadeApp app, bool running) => PopupMenuButton<VoidCallback>(
    tooltip: 'More',
    icon: const Icon(Icons.more_horiz_rounded),
    onSelected: (go) => go(),
    itemBuilder: (_) {
      final settings = context.settingsOnce;
      final menu = sideMenuIds(settings), id = madeMenuId(app.uid);
      PopupMenuItem<VoidCallback> item(IconData icon, String text, VoidCallback go) => PopupMenuItem(
        value: go,
        child: Row(
          children: [
            Icon(icon, size: 20),
            const SizedBox(width: 12),
            Flexible(child: Text(text)),
          ],
        ),
      );
      return [
        item(Icons.edit_rounded, 'Name and icon', () => editMadeApp(context, app)),
        if (app.built && !running)
          item(Icons.history_rounded, 'Earlier versions', () => showMadeVersions(context, app)),
        if (app.needList.isNotEmpty)
          item(Icons.lock_outline_rounded, 'What it can use', () => showMadeNeeds(context, app)),
        pinnedSpaces(settings).contains(id)
            ? item(Icons.push_pin_rounded, 'Unpin', () => togglePin(settings, id))
            : item(Icons.push_pin_outlined, 'Pin to the top', () => togglePin(settings, id)),
        item(Icons.schedule_rounded, 'When Home shows it', () => showMadeSchedule(context, app)),
        menu.contains(id)
            ? item(Icons.menu_open_rounded, 'Remove from the side menu', () {
                setSideMenuIds(settings, [
                  for (final x in menu)
                    if (x != id) x,
                ]);
              })
            : item(Icons.menu_rounded, 'Add to the side menu', () => setSideMenuIds(settings, [...menu, id])),
        item(Icons.delete_outline_rounded, 'Delete', () => _delete(app)),
      ];
    },
  );

  // What the page asks of the screen

  String _name = '';

  /// Questions only show over the app that asks them. Over another page of Ember they would look like Ember's own.
  BuildContext get _here => mounted && (ModalRoute.of(context)?.isCurrent ?? true)
      ? context
      : throw const MadeRefused('Ember is not showing this app right now.');

  @override
  void toast(String text) {
    if (!mounted || text.trim().isEmpty) return;
    ScaffoldMessenger.of(context).showOnly(SnackBar(persist: false, content: Text(text)));
  }

  @override
  void haptic() => HapticFeedback.lightImpact();

  @override
  Future<void> copy(String text) => Clipboard.setData(ClipboardData(text: text));

  @override
  Future<bool> confirm(String text, {required String yes, required bool danger}) async =>
      await _confirm(_here, text, yes: yes, danger: danger, from: _name);

  @override
  Future<String?> prompt(String text, {required String value, required bool number}) async {
    final context = _here;
    final c = TextEditingController(text: value);
    return showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        scrollable: true,
        title: _From(_name),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(text),
            const SizedBox(height: 12),
            TextField(
              controller: c,
              autofocus: true,
              keyboardType: number ? const TextInputType.numberWithOptions(decimal: true, signed: true) : null,
              textCapitalization: TextCapitalization.sentences,
              onSubmitted: (v) => Navigator.pop(d, v),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('OK')),
        ],
      ),
    );
  }

  @override
  Future<bool> openLink(Uri url) async {
    // The whole address is shown: an app could hide what it knows in a link.
    if (!await confirm('Open this link in your browser?\n\n$url', yes: 'Open', danger: false)) return false;
    return launchUrl(url, mode: LaunchMode.externalApplication);
  }

  @override
  Future<bool> propose(AgentAction action) async {
    final db = _here.db, settings = context.settingsOnce;
    final app = await db.madeApp(widget.uid);
    if (!mounted || app == null) return false;
    final detail = action.detailIn(settings.currency);
    final yes = await showSheet<bool>(
      context: context,
      builder: (ctx) {
        final p = Palette.of(ctx);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('From ${app.name}: ${action.label.toLowerCase()}', style: TextStyle(color: p.muted, fontSize: 13)),
                const SizedBox(height: 4),
                Text(action.summaryIn(settings.currency), style: Theme.of(ctx).textTheme.titleLarge),
                if (detail != null) ...[
                  const SizedBox(height: 4),
                  Text(detail, style: TextStyle(color: p.muted, height: 1.35)),
                ],
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
                    const SizedBox(width: 8),
                    FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action.verb)),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (yes != true) return false;
    try {
      final undo = await action.apply(db, settings: settings);
      unawaited(recordAgentAction(settings, action));
      if (mounted) {
        ScaffoldMessenger.of(context).showOnly(
          SnackBar(
            persist: false,
            content: Text(action.doneMessage),
            action: SnackBarAction(label: 'Undo', onPressed: undo),
          ),
        );
      }
      return true;
    } catch (e, st) {
      Diagnostics.instance.record(e, st, where: 'made app card');
      throw const MadeRefused('That could not be saved.');
    }
  }
}

/// The first build: what is being made, how far it is, and what to do when it failed.
class _Building extends StatelessWidget {
  const _Building({
    required this.job,
    required this.brief,
    required this.onStop,
    required this.onRetry,
    required this.onAiSettings,
  });
  final MadeJob? job;
  final String brief;
  final VoidCallback onStop;
  final VoidCallback onRetry;
  final VoidCallback onAiSettings;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final running = job?.running ?? false;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (running)
                const Breathe(child: Icon(Icons.auto_awesome_rounded, size: 40, color: aiColor))
              else
                Icon(Icons.widgets_outlined, size: 40, color: p.muted),
              const SizedBox(height: 18),
              SwapFade(
                child: Text(
                  running ? job!.stage.label : (job == null ? 'Not finished yet' : 'It could not be built'),
                  key: ValueKey(job?.stage),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                running
                    ? madeGoesOn
                    : job?.error.isNotEmpty ?? false
                    ? job!.error
                    : 'Ember was closed before this app was done.',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.muted, height: 1.4),
              ),
              const SizedBox(height: 18),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(22)),
                child: Text(brief, maxLines: 12, overflow: TextOverflow.ellipsis, style: const TextStyle(height: 1.4)),
              ),
              const SizedBox(height: 18),
              if (running)
                TextButton(onPressed: onStop, child: const Text('Stop'))
              else
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  children: [
                    TextButton(onPressed: onAiSettings, child: const Text('AI settings')),
                    FilledButton(onPressed: onRetry, child: const Text('Build it')),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A line above the app: a change under way, or something that went wrong.
class _Strip extends StatelessWidget {
  const _Strip({required this.text, required this.action, required this.onAction, this.onClose, this.busy = false});
  final String text;
  final String action;
  final VoidCallback onAction;
  final VoidCallback? onClose;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
      decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(18)),
      child: Row(
        children: [
          if (busy)
            const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: aiColor))
          else
            Icon(Icons.error_outline_rounded, size: 18, color: p.danger),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text, maxLines: 4, overflow: TextOverflow.ellipsis, style: const TextStyle(height: 1.3)),
          ),
          TextButton(onPressed: onAction, child: Text(action)),
          if (onClose != null)
            IconButton(tooltip: 'Close', onPressed: onClose, icon: const Icon(Icons.close_rounded, size: 18)),
        ],
      ),
    );
  }
}

/// What the app wants to use, each with a switch. Closing the sheet without an answer allows nothing new.
Future<void> showMadeNeeds(BuildContext context, MadeApp app) async {
  final db = context.db;
  final needs = app.needList;
  final first = app.unasked.isNotEmpty;
  // New ones start switched on: the owner asked for an app that does this, and nothing is allowed until Continue.
  final on = {
    for (final n in needs)
      if (app.grantedIds.contains(n.id) || !app.deniedIds.contains(n.id)) n.id,
  };
  final saved = await showSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final p = Palette.of(ctx);
        final web = on.any((id) => id.startsWith('web:'));
        final personal = on.any((id) => !id.startsWith('web:') && id != 'weather' && id != 'ai');
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('${app.name} would like to use', style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 10),
                for (final n in needs)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(n.title),
                    subtitle: Text(n.why),
                    value: on.contains(n.id),
                    onChanged: (v) => setSheet(() => v ? on.add(n.id) : on.remove(n.id)),
                  ),
                if (web && personal)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'With both your own data and a website switched on, the app could send what it reads to that site.',
                      style: TextStyle(color: p.danger, height: 1.35),
                    ),
                  ),
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(first ? 'Continue' : 'Save'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
  if (saved != true) return;
  await db.changeMadeApp(
    app.uid,
    MadeAppsCompanion(
      granted: Value(joinNeeds(on)),
      denied: Value(
        joinNeeds([
          for (final n in needs)
            if (!on.contains(n.id)) n.id,
        ]),
      ),
    ),
  );
}

/// Every version kept, newest first. Going back keeps the data and the newer versions.
Future<void> showMadeVersions(BuildContext context, MadeApp app) {
  final db = context.db;
  return showSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      builder: (ctx, scroll) => WatchBuilder<List<MadeVersion>>(
        watch: () => db.watchMadeVersions(app.uid),
        builder: (ctx, snap) {
          final p = Palette.of(ctx);
          return ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            children: [
              Text('Earlier versions', style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text('What you saved in the app stays as it is.', style: TextStyle(color: p.muted)),
              const SizedBox(height: 8),
              for (final v in snap.data ?? const <MadeVersion>[])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    v.note.isEmpty ? 'Version ${v.number}' : v.note,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(DateFormat('EEE d MMM, HH:mm').format(v.createdAt)),
                  trailing: v.number == app.version
                      ? Text(
                          'In use',
                          style: TextStyle(color: p.positive, fontWeight: FontWeight.w600),
                        )
                      : TextButton(
                          onPressed: () async {
                            await db.useMadeVersion(v);
                            if (ctx.mounted) Navigator.pop(ctx);
                          },
                          child: const Text('Use'),
                        ),
                ),
            ],
          );
        },
      ),
    ),
  );
}

/// The name, icon and colour.
Future<void> editMadeApp(BuildContext context, MadeApp app) async {
  final db = context.db;
  final name = TextEditingController(text: app.name);
  var icon = app.icon, color = app.color;
  final colors = {app.color, ...mySpaceColors};
  final saved = await showSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final p = Palette.of(ctx);
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(ctx).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Name and icon', style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 14),
              TextField(
                controller: name,
                maxLength: 28,
                buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'Name'),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final e in madeIcons.entries)
                    ChoiceChip(
                      tooltip: '${e.key[0].toUpperCase()}${e.key.substring(1)} icon',
                      label: Icon(e.value, size: 20, color: icon == e.key ? p.background : p.ink),
                      selected: icon == e.key,
                      onSelected: (_) => setSheet(() => icon = e.key),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final (i, c) in colors.indexed)
                    Semantics(
                      button: true,
                      selected: color == c,
                      label: 'Colour ${i + 1}',
                      child: GestureDetector(
                        onTap: () => setSheet(() => color = c),
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: Color(c),
                            shape: BoxShape.circle,
                            border: color == c ? Border.all(color: p.ink, width: 3) : null,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Align(
                alignment: Alignment.centerRight,
                child: ListenableBuilder(
                  listenable: name,
                  builder: (ctx, _) => FilledButton(
                    onPressed: name.text.trim().isEmpty ? null : () => Navigator.pop(ctx, true),
                    child: const Text('Save'),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
  if (saved != true) return;
  await db.changeMadeApp(
    app.uid,
    MadeAppsCompanion(name: Value(name.text.trim()), icon: Value(icon), color: Value(color)),
  );
}

/// The days and hours Home shows the app. It stays in Apps and in the side menu all the time.
Future<void> showMadeSchedule(BuildContext context, MadeApp app) async {
  final db = context.db;
  var s = app.schedule;
  final saved = await showSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final p = Palette.of(ctx);
        Future<void> pick({required bool start}) async {
          final at = start ? s.from : s.to % (24 * 60);
          final t = await showTimePicker(
            context: ctx,
            initialTime: TimeOfDay(hour: at ~/ 60, minute: at % 60),
          );
          if (t == null) return;
          final m = t.hour * 60 + t.minute;
          setSheet(
            () => s = MadeSchedule(days: s.days, from: start ? m : s.from, to: start ? s.to : (m == 0 ? 24 * 60 : m)),
          );
        }

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('When Home shows it', style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 4),
                Text('It is always in Apps and in the side menu.', style: TextStyle(color: p.muted)),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final (i, d) in const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].indexed)
                      FilterChip(
                        label: Text(d),
                        showCheckmark: false,
                        selected: s.days[i] == '1',
                        onSelected: (v) {
                          final days = s.days.replaceRange(i, i + 1, v ? '1' : '0');
                          // At least one day, or it would never show.
                          if (days.contains('1')) {
                            setSheet(() => s = MadeSchedule(days: days, from: s.from, to: s.to));
                          }
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('All day'),
                  value: s.allDay,
                  onChanged: (v) => setSheet(
                    () => s = v ? MadeSchedule(days: s.days) : MadeSchedule(days: s.days, from: 8 * 60, to: 18 * 60),
                  ),
                ),
                if (!s.allDay)
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => pick(start: true),
                          child: Text('From ${MadeSchedule.clock(s.from)}'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => pick(start: false),
                          child: Text('To ${MadeSchedule.clock(s.to)}'),
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: s.from == s.to ? null : () => Navigator.pop(ctx, true),
                    child: const Text('Save'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
  if (saved == true) await db.changeMadeApp(app.uid, MadeAppsCompanion(showWhen: Value('$s')));
}
