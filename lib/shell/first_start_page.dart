import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

import '../apps/weather/weather_service.dart';
import '../core/brand.dart';
import '../core/diagnostics.dart';
import '../core/ember_mascot.dart';
import '../core/first_start.dart';
import '../core/motion.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import 'automations_page.dart' show BackupPage;
import 'settings_page.dart' show SyncPage;

/// The device's time zone, as in "Europe/Amsterdam". Tests swap it.
@visibleForTesting
Future<String?> Function() deviceZone = () async {
  try {
    return (await FlutterTimezone.getLocalTimezone()).identifier;
  } catch (_) {
    return null;
  }
};

/// Finds a town by name. Tests swap it.
@visibleForTesting
Future<List<Place>> Function(String name) findPlaces = (name) => WeatherService.instance.search(name);

/// What a new install opens on: a welcome and four short pages, each of which can be skipped. It asks for no permission
/// and saves nothing until the end, so leaving halfway starts it again. [then] takes over once it is finished.
class FirstStart extends StatefulWidget {
  const FirstStart({super.key, required this.then});
  final Widget then;

  @override
  State<FirstStart> createState() => _FirstStartState();
}

enum _Page { welcome, name, uses, place, privacy }

class _FirstStartState extends State<FirstStart> {
  final _choices = StartChoices();
  final _name = TextEditingController();
  Region _region = const Region();
  _Page _page = _Page.welcome;
  bool _finished = false;
  bool _saving = false;

  // The place page, before "Continue" makes it a choice.
  late String _currency = _region.currency;
  late TempUnit _unit = _region.unit;
  Place? _place;
  bool _looking = false;
  bool _looked = false;
  bool _ai = true;

  @override
  void initState() {
    super.initState();
    final locale = WidgetsBinding.instance.platformDispatcher.locale.countryCode;
    _region = Region.of(locale: locale);
    unawaited(
      deviceZone().then((zone) {
        if (!mounted || _page.index >= _Page.place.index) return;
        setState(() {
          _region = Region.of(zone: zone, locale: locale);
          _currency = _region.currency;
          _unit = _region.unit;
        });
      }),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _go(_Page page) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _page = page);
    if (page == _Page.place) unawaited(_guessPlace());
  }

  void _back() {
    if (_saving || _page == _Page.welcome) return;
    _go(_Page.values[_page.index - 1]);
  }

  /// Takes what is on the page and goes on. Skipping forgets what was filled in on it.
  void _next({required bool keep}) {
    switch (_page) {
      case _Page.welcome:
        break;
      case _Page.name:
        _choices.name = keep ? _name.text : '';
        if (!keep) _name.clear();
      case _Page.uses:
        if (!keep) setState(() => _choices.uses = {});
      case _Page.place:
        _choices
          ..currency = keep ? _currency : null
          ..unit = keep ? _unit : null
          ..place = keep ? _place : null;
      case _Page.privacy:
        _choices.ai = keep ? _ai : null;
        unawaited(_finish());
        return;
    }
    _go(_Page.values[_page.index + 1]);
  }

  /// The town of the device's time zone, so the weather works without typing. Without a connection it is just asked.
  Future<void> _guessPlace() async {
    final city = _region.city;
    if (_looked || _place != null || city == null) return;
    _looked = true;
    setState(() => _looking = true);
    Place? found;
    try {
      found = _region.pick(await findPlaces(city));
    } catch (_) {
      _looked = false; // Tried again when the page is opened again.
    }
    if (!mounted) return;
    setState(() {
      _looking = false;
      _place ??= found;
    });
  }

  Future<void> _finish() async {
    if (_saving) return;
    setState(() => _saving = true);
    final db = context.db;
    final settings = context.settingsOnce;
    try {
      await finishFirstStart(db, settings, _choices, _region);
    } catch (e, s) {
      // Whatever could not be saved can be set later; nobody may be kept out of the app by it.
      Diagnostics.instance.record(e, s, where: 'first start');
      await endFirstStartWithOwnData(settings).catchError((_) {});
    }
    if (mounted) setState(() => _finished = true);
  }

  Future<void> _alreadyUser() async {
    final done = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const AlreadyUserPage()));
    if (done != true || !mounted) return;
    await endFirstStartWithOwnData(context.settingsOnce);
    if (mounted) setState(() => _finished = true);
  }

  @override
  Widget build(BuildContext context) => SwapFade(
    scale: 1,
    child: _finished
        ? KeyedSubtree(key: const ValueKey('app'), child: widget.then)
        : PopScope(
            key: const ValueKey('first-start'),
            canPop: _page == _Page.welcome,
            onPopInvokedWithResult: (popped, _) {
              if (!popped) _back();
            },
            child: _scaffold(context),
          ),
  );

  Widget _scaffold(BuildContext context) {
    final welcome = _page == _Page.welcome;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _TopRow(
              step: _page.index,
              steps: _Page.values.length - 1,
              onBack: welcome ? null : _back,
              onSkip: welcome || _saving ? null : () => _next(keep: false),
            ),
            Expanded(
              child: SwapFade(
                scale: 1,
                alignment: Alignment.topCenter,
                child: _Scroll(
                  key: ValueKey(_page),
                  middle: welcome,
                  child: switch (_page) {
                    _Page.welcome => const _Welcome(),
                    _Page.name => _namePage(context),
                    _Page.uses => _usesPage(context),
                    _Page.place => _placePage(context),
                    _Page.privacy => _privacyPage(context),
                  },
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _width),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton(
                      onPressed: _saving ? null : () => _next(keep: true),
                      child: Text(switch (_page) {
                        _Page.welcome => 'Get started',
                        _Page.privacy => 'Open $appName',
                        _ => 'Continue',
                      }, textAlign: TextAlign.center),
                    ),
                    if (welcome) ...[
                      const SizedBox(height: 4),
                      TextButton(
                        onPressed: _alreadyUser,
                        child: const Text('I already use $appName', textAlign: TextAlign.center),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _namePage(BuildContext context) => _Titled(
    title: 'What should $appName call you?',
    line: 'Only used to greet you. You can leave it empty.',
    child: TextField(
      controller: _name,
      textCapitalization: TextCapitalization.words,
      textInputAction: TextInputAction.done,
      autofillHints: const [AutofillHints.givenName],
      onSubmitted: (_) => _next(keep: true),
      decoration: const InputDecoration(hintText: 'Your name'),
    ),
  );

  Widget _usesPage(BuildContext context) {
    final p = Palette.of(context);
    return _Titled(
      title: 'What do you want to use it for?',
      line: 'Pick a few. They go on the bar and in the menu; everything else stays under Apps & Spaces.',
      child: GroupCard(
        children: [
          for (final u in StartUse.values)
            CheckboxListTile(
              title: Text(u.title),
              subtitle: Text(u.subtitle, style: TextStyle(color: p.muted)),
              value: _choices.uses.contains(u),
              onChanged: (on) {
                HapticFeedback.selectionClick();
                setState(() => on == true ? _choices.uses.add(u) : _choices.uses.remove(u));
              },
            ),
        ],
      ),
    );
  }

  Widget _placePage(BuildContext context) {
    final p = Palette.of(context);
    final place = _place;
    return _Titled(
      title: 'Money and weather',
      line: "Taken from your device's time zone and language. Change what is not right.",
      child: GroupCard(
        children: [
          Press(
            child: ListTile(
              title: const Text('Currency'),
              subtitle: Text(_currency, style: TextStyle(color: p.muted)),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: _pickCurrency,
            ),
          ),
          Press(
            child: ListTile(
              title: const Text('Weather for'),
              subtitle: Text(
                place != null
                    ? [place.name, place.region].where((s) => s.isNotEmpty).join(', ')
                    : _looking
                    ? 'Looking up ${_region.city}…'
                    : 'No city yet. Tap to choose one.',
                style: TextStyle(color: p.muted),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: _pickPlace,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                const Text('Temperature', style: TextStyle(fontSize: 16)),
                PillToggle<TempUnit>(
                  dense: true,
                  options: const [(TempUnit.celsius, '°C'), (TempUnit.fahrenheit, '°F')],
                  value: _unit,
                  onChanged: (v) => setState(() => _unit = v),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickCurrency() async {
    final v = await showSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final c in {_region.currency, ...startCurrencies})
              Builder(
                builder: (sheet) => ListTile(
                  title: Text(c),
                  trailing: c == _currency ? Icon(Icons.check_rounded, color: Palette.of(sheet).accent) : null,
                  selected: c == _currency,
                  onTap: () => Navigator.pop(sheet, c),
                ),
              ),
          ],
        ),
      ),
    );
    if (v != null && mounted) setState(() => _currency = v);
  }

  Future<void> _pickPlace() async {
    final v = await showSheet<Place>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const _PlaceSearch(),
    );
    if (v != null && mounted) setState(() => _place = v);
  }

  Widget _privacyPage(BuildContext context) => _Titled(
    title: 'Your data stays with you',
    line: 'What you add is kept on this device. There is no account, no ads and no tracking.',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Point(
          Icons.cloud_off_outlined,
          'No server of ours. The weather page asks a weather service about your city, and Mail talks to your own '
          'provider.',
        ),
        const _Point(
          Icons.notifications_none_rounded,
          '$appName asks before it shows notifications or uses your location, at the moment you need it.',
        ),
        const SizedBox(height: 8),
        GroupCard(
          children: [
            SwitchListTile(
              title: const Text('Use AI'),
              subtitle: Text(
                _ai
                    ? 'Optional. When you ask something in the chat, your question and what it needs to answer go to the '
                          'AI you pick.'
                    : 'Off. You can turn it on later under Settings, Privacy.',
                style: TextStyle(color: Palette.of(context).muted),
              ),
              value: _ai,
              onChanged: (v) {
                HapticFeedback.selectionClick();
                setState(() => _ai = v);
              },
            ),
          ],
        ),
      ],
    ),
  );
}

const _width = 480.0;

/// Back, how far you are, and Skip.
class _TopRow extends StatelessWidget {
  const _TopRow({required this.step, required this.steps, this.onBack, this.onSkip});
  final int step;
  final int steps;
  final VoidCallback? onBack;
  final VoidCallback? onSkip;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            if (onBack != null)
              IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_rounded), onPressed: onBack)
            else
              const SizedBox(width: 48),
            Expanded(
              child: step == 0
                  ? const SizedBox()
                  : Semantics(
                      label: 'Step $step of $steps',
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (var i = 1; i <= steps; i++)
                            Container(
                              width: 8,
                              height: 8,
                              margin: const EdgeInsets.symmetric(horizontal: 4),
                              decoration: BoxDecoration(shape: BoxShape.circle, color: i <= step ? p.accent : p.line),
                            ),
                        ],
                      ),
                    ),
            ),
            if (onSkip != null) TextButton(onPressed: onSkip, child: const Text('Skip')) else const SizedBox(width: 48),
          ],
        ),
      ),
    );
  }
}

/// The page itself: it scrolls when the screen is small or the text large.
class _Scroll extends StatelessWidget {
  const _Scroll({super.key, required this.child, this.middle = false});
  final Widget child;
  final bool middle;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: box.maxHeight, minWidth: box.maxWidth),
        child: Align(
          alignment: middle ? Alignment.center : Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _width),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

class _Welcome extends StatelessWidget {
  const _Welcome();

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const ExcludeSemantics(child: EmberMascot(size: 104)),
      const SizedBox(height: 20),
      Semantics(
        header: true,
        child: Text(
          'Welcome to $appName',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineLarge,
        ),
      ),
      const SizedBox(height: 10),
      Text(
        'Your calendar, lists, money and notes in one app, kept on your own device.',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 16, height: 1.45, color: Palette.of(context).muted),
      ),
    ],
  );
}

class _Titled extends StatelessWidget {
  const _Titled({required this.title, required this.line, required this.child});
  final String title;
  final String line;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.headlineLarge)),
      const SizedBox(height: 8),
      Text(line, style: TextStyle(fontSize: 16, height: 1.45, color: Palette.of(context).muted)),
      const SizedBox(height: 20),
      child,
    ],
  );
}

class _Point extends StatelessWidget {
  const _Point(this.icon, this.text);
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 22, color: Palette.of(context).muted),
        const SizedBox(width: 14),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 15.5, height: 1.45))),
      ],
    ),
  );
}

class _PlaceSearch extends StatefulWidget {
  const _PlaceSearch();

  @override
  State<_PlaceSearch> createState() => _PlaceSearchState();
}

class _PlaceSearchState extends State<_PlaceSearch> {
  final _text = TextEditingController();
  Timer? _wait;
  List<Place> _found = const [];
  String _said = '';

  @override
  void dispose() {
    _wait?.cancel();
    _text.dispose();
    super.dispose();
  }

  void _show(List<Place> found, String said) => setState(() {
    _found = found;
    _said = said;
  });

  Future<void> _search(String text) async {
    if (text.trim().length < 2) return _show(const [], '');
    var found = const <Place>[], said = '';
    try {
      found = await findPlaces(text);
      if (found.isEmpty) said = 'No place by that name';
    } on WeatherException catch (e) {
      said = e.message;
    } catch (_) {
      said = 'Search is not working right now. You can add a city later, in Weather.';
    }
    // An answer to older text says nothing about what is typed now.
    if (mounted && _text.text == text) _show(found, said);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            TextField(
              controller: _text,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(hintText: 'City or town'),
              onChanged: (v) {
                _wait?.cancel();
                _wait = Timer(const Duration(milliseconds: 350), () => _search(v));
              },
              onSubmitted: _search,
            ),
            const SizedBox(height: 8),
            if (_said.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(_said, style: TextStyle(color: p.muted)),
              ),
            for (final f in _found)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                title: Text(f.name),
                subtitle: f.region.isEmpty ? null : Text(f.region, style: TextStyle(color: p.muted)),
                onTap: () => Navigator.pop(context, f),
              ),
          ],
        ),
      ),
    );
  }
}

/// "I already use Ember": brings back a backup, or connects to the computer that has everything. Closes with true once
/// data came in.
class AlreadyUserPage extends StatefulWidget {
  const AlreadyUserPage({super.key});

  @override
  State<AlreadyUserPage> createState() => _AlreadyUserPageState();
}

class _AlreadyUserPageState extends State<AlreadyUserPage> {
  bool _nothing = false;

  Future<void> _open(Widget page) async {
    final nav = Navigator.of(context);
    final db = context.db;
    final settings = context.settingsOnce;
    await nav.push(MaterialPageRoute<void>(builder: (_) => page));
    final came = settings.syncMode == 'client' || !await isUntouched(db);
    if (!mounted) return;
    came ? nav.pop(true) : setState(() => _nothing = true);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      appBar: HubBar(title: const Text('Bring your data')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          ContentWidth(
            maxWidth: _width,
            child: GroupCard(
              indent: 68,
              children: [
                Press(
                  child: ListTile(
                    leading: const RowIcon(Icons.settings_backup_restore_rounded),
                    title: const Text('Restore a backup'),
                    subtitle: Text(
                      'Choose "Import a file", then "Replace everything"',
                      style: TextStyle(color: p.muted),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _open(const BackupPage()),
                  ),
                ),
                Press(
                  child: ListTile(
                    leading: const RowIcon(Icons.sync_rounded),
                    title: const Text('Connect to your computer'),
                    subtitle: Text(
                      'Choose "Connect" and enter the address and sync key it shows',
                      style: TextStyle(color: p.muted),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _open(const SyncPage()),
                  ),
                ),
              ],
            ),
          ),
          if (_nothing)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: ContentWidth(
                maxWidth: _width,
                child: Text(
                  'Nothing came in yet. Try again, or go back and start fresh.',
                  style: TextStyle(color: p.muted, height: 1.4),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
