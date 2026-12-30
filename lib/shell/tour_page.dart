import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/brand.dart';
import '../core/build_switches.dart';
import '../core/ember_mascot.dart';
import '../core/launch_actions.dart';
import '../core/motion.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/widgets.dart';

/// Whether the tour was shown on this device. A device setting ("shell."), so no backup or other device changes it.
const tourSeenKey = 'shell.tourSeen';

/// Whether Ember opens on the tour: once on every device, also where it was in use before there was a tour.
bool needsTour(AppSettings s) => s.raw(tourSeenKey) == null;

/// Shows the tour before [then], once.
class TourFirst extends StatefulWidget {
  const TourFirst({super.key, required this.then});
  final Widget then;

  @override
  State<TourFirst> createState() => _TourFirstState();
}

class _TourFirstState extends State<TourFirst> {
  bool _done = false;

  void _finish() {
    // Not waited for: should it not be saved, the tour only comes once more.
    unawaited(context.settingsOnce.setRaw(tourSeenKey, 'yes', quiet: true).catchError((_) {}));
    setState(() => _done = true);
  }

  @override
  Widget build(BuildContext context) => SwapFade(
    scale: 1,
    child: _done
        ? KeyedSubtree(key: const ValueKey('app'), child: widget.then)
        : TourPage(key: const ValueKey('tour'), onDone: _finish),
  );
}

/// One thing Ember can do.
class _Can {
  const _Can(this.icon, this.title, this.text);
  final IconData icon;
  final String title;
  final String text;
}

class _Part {
  const _Part(this.title, this.line, this.cans, {this.volume = false});
  final String title;
  final String line;
  final List<_Can> cans;

  /// Whether the volume buttons can be set up from here.
  final bool volume;
}

/// What Ember can do, in a few short pages to swipe through. Opens by itself once, and from Settings, Help.
class TourPage extends StatefulWidget {
  const TourPage({super.key, required this.onDone});
  final VoidCallback onDone;

  @override
  State<TourPage> createState() => _TourPageState();
}

class _TourPageState extends State<TourPage> {
  final _pages = PageController();
  int _at = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _go(int to) {
    if (Motion.reduced(context)) return _pages.jumpToPage(to);
    unawaited(_pages.animateToPage(to, duration: Motion.sheetOut, curve: Motion.sheet));
  }

  List<_Part> _parts(bool ai) {
    final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final windows = !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
    return [
      const _Part('What $appName does', 'Your whole day in one app. This takes a minute.', [
        _Can(Icons.home_outlined, 'Home', 'What is coming up today. Hold a widget to move, resize or remove it.'),
        _Can(Icons.calendar_today_outlined, 'Calendar', 'Events and tasks by day, week or month, with reminders.'),
        _Can(Icons.check_circle_outline_rounded, 'To-do', 'Type "dentist friday 9am" and the day and time are set.'),
        _Can(Icons.sticky_note_2_outlined, 'Notes', 'Quick notes and checklists you can search.'),
        _Can(Icons.shopping_basket_outlined, 'Shopping', 'Type everything in one line and tick it off in the shop.'),
      ]),
      if (ai && android)
        const _Part(
          'Hold both volume buttons',
          'From any app, for a quick note or a question. A small panel opens over what you are doing.',
          [
            _Can(Icons.keyboard_outlined, 'Type or speak', 'Type right away, or tap the mic and talk.'),
            _Can(
              Icons.bolt_rounded,
              'Say what you want',
              '"Note: the door code is 4512", "Remind me to call Sam at 6" or "What do I have tomorrow?"',
            ),
            _Can(
              Icons.undo_rounded,
              'You stay in charge',
              'Notes, tasks, events and shopping are added at once, with Undo. Money, changes and deleting wait for '
                  'your tap.',
            ),
            _Can(
              Icons.touch_app_outlined,
              'Turn it on once',
              'In Accessibility, open Talk to $appName, switch the shortcut on and pick the volume keys.',
            ),
          ],
          volume: true,
        ),
      if (ai)
        const _Part('Ask $appName', 'The chat knows its way around your own things.', [
          _Can(Icons.chat_bubble_outline_rounded, 'Ask', '"How much did I spend on food?" or "When am I free?"'),
          _Can(
            Icons.add_task_rounded,
            'Let it do things',
            'It can add and change things. You see it before it is saved.',
          ),
          _Can(Icons.key_rounded, 'Bring your own AI', 'Connect the one you use under Settings, AI.'),
          _Can(
            Icons.visibility_off_outlined,
            'You decide what it sees',
            'Choose for each part whether it may read it.',
          ),
        ]),
      const _Part('Money', 'See whether you are on track this month.', [
        _Can(
          Icons.account_balance_wallet_outlined,
          'What is left',
          'Set an amount for the month and see what you can spend.',
        ),
        _Can(
          Icons.receipt_long_outlined,
          'What you spend',
          hasBankLinks ? 'Add it by hand, from a bank file, or link your bank.' : 'Add it by hand or from a bank file.',
        ),
        _Can(
          Icons.event_repeat_rounded,
          'Bills and subscriptions',
          'Counted before they are paid, so nothing surprises you.',
        ),
        _Can(Icons.savings_outlined, 'Savings', 'Put money aside for a goal and see how far you are.'),
      ]),
      _Part('And there is more', 'A few more things worth knowing.', [
        const _Can(
          Icons.apps_rounded,
          'More apps',
          'Habits, alarms, weather, news, mail and a space for work or study, all under Apps & Spaces.',
        ),
        if (android) ...const [
          _Can(
            Icons.widgets_outlined,
            'On your home screen',
            'Widgets for today, shopping and habits, to tick things off.',
          ),
          _Can(
            Icons.add_circle_outline_rounded,
            'Even quicker',
            'Hold the $appName icon for a new task, note or expense.',
          ),
        ],
        if (windows)
          const _Can(Icons.search_rounded, 'Find anything', 'Press Ctrl+K to search everything or jump to a page.')
        else
          const _Can(Icons.search_rounded, 'Find anything', 'Search all your things at once from Home.'),
        const _Can(
          Icons.sync_rounded,
          'Phone and computer',
          'They stay the same through your own computer. No account.',
        ),
        const _Can(
          Icons.lock_outline_rounded,
          'Private',
          'Your things stay on your devices. Add a PIN under Settings.',
        ),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final parts = _parts(context.settings.aiEnabled);
    final at = _at.clamp(0, parts.length - 1);
    final last = at == parts.length - 1;
    return PopScope(
      canPop: at == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _go(at - 1);
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      if (at > 0)
                        IconButton(
                          tooltip: 'Back',
                          icon: const Icon(Icons.arrow_back_rounded),
                          onPressed: () => _go(at - 1),
                        )
                      else
                        const SizedBox(width: 48),
                      Expanded(
                        child: Semantics(
                          label: 'Page ${at + 1} of ${parts.length}',
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              for (var i = 0; i < parts.length; i++)
                                Container(
                                  width: 8,
                                  height: 8,
                                  margin: const EdgeInsets.symmetric(horizontal: 4),
                                  decoration: BoxDecoration(shape: BoxShape.circle, color: i == at ? p.accent : p.line),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (last)
                        const SizedBox(width: 48)
                      else
                        TextButton(onPressed: widget.onDone, child: const Text('Skip')),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: PageView(
                  controller: _pages,
                  onPageChanged: (i) => setState(() => _at = i),
                  children: [for (final (i, part) in parts.indexed) _PartView(part, mascot: i == 0)],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _width),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: last ? widget.onDone : () => _go(at + 1),
                      child: Text(last ? 'Start' : 'Next', textAlign: TextAlign.center),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const _width = 480.0;

class _PartView extends StatelessWidget {
  const _PartView(this.part, {this.mascot = false});
  final _Part part;
  final bool mascot;

  @override
  Widget build(BuildContext context) {
    final muted = Palette.of(context).muted;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      child: ContentWidth(
        maxWidth: _width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (mascot)
              const Padding(
                padding: EdgeInsets.only(bottom: 16),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ExcludeSemantics(child: EmberMascot(size: 72)),
                ),
              ),
            Semantics(header: true, child: Text(part.title, style: Theme.of(context).textTheme.headlineLarge)),
            const SizedBox(height: 8),
            Text(part.line, style: TextStyle(fontSize: 16, height: 1.45, color: muted)),
            const SizedBox(height: 20),
            for (final c in part.cans)
              Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: MergeSemantics(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      RowIcon(c.icon),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(c.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 2),
                            Text(c.text, style: TextStyle(fontSize: 15, height: 1.4, color: muted)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (part.volume)
              const OutlinedButton(
                onPressed: AndroidLaunchActionSource.shortcutSettings,
                child: Text('Open Accessibility', textAlign: TextAlign.center),
              ),
          ],
        ),
      ),
    );
  }
}
