import 'dart:async' show Timer;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/services.dart';

import '../apps/ai/ai_chat_page.dart';
import '../apps/calendar/calendar_page.dart';
import '../apps/lists/lists_page.dart';
import '../apps/research/research_page.dart';
import '../apps/wallet/wallet_page.dart';
import '../apps/registry.dart';
import '../core/diagnostics.dart';
import '../core/mini_app.dart';
import '../core/last_place.dart';
import '../core/motion.dart';
import '../core/settings.dart';
import '../core/glass.dart';
import '../core/theme.dart';
import 'apps_page.dart';
import 'customize.dart';
import 'menu_layout.dart';
import 'nav_menu.dart';

/// The bottom tabs, by a fixed id that does not change when the owner reorders them (Settings → Menu and bar).
/// Home's shortcuts open them through [HomePage.onOpenTab]; a tab that is not on the bar opens as a page.
abstract final class ShellTab {
  static const home = 0;
  static const calendar = 1;
  static const wallet = 2;

  /// Lists: To-do and Notes together.
  static const todo = 3;

  /// Research, ported from Research Organizer.
  static const research = 5;

  /// Muse Apps & Spaces launcher.
  static const apps = 6;
}

/// One tab the bar can hold.
class TabSpec {
  const TabSpec(this.tab, this.id, this.icon, this.selectedIcon, this.label, this.page);
  final int tab;

  /// The name kept in settings.
  final String id;
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final Widget Function() page;
}

/// Every tab, Ember (agentic chat home) first, then the rest in Muse order.
final tabSpecs = <TabSpec>[
  TabSpec(
    ShellTab.home,
    'home',
    Icons.chat_bubble_outline_rounded,
    Icons.chat_bubble_rounded,
    'Ember',
    () => const SizedBox(),
  ),
  TabSpec(
    ShellTab.calendar,
    'calendar',
    Icons.calendar_today_outlined,
    Icons.calendar_today_rounded,
    'Calendar',
    () => const CalendarPage(),
  ),
  TabSpec(
    ShellTab.wallet,
    'wallet',
    Icons.account_balance_wallet_outlined,
    Icons.account_balance_wallet_rounded,
    'Wallet',
    () => const WalletPage(),
  ),
  TabSpec(
    ShellTab.todo,
    'todo',
    Icons.check_circle_outline_rounded,
    Icons.check_circle_rounded,
    'Lists',
    () => const ListsPage(),
  ),
  TabSpec(
    ShellTab.research,
    'research',
    Icons.lightbulb_outline_rounded,
    Icons.lightbulb_rounded,
    'Research',
    () => const ResearchPage(),
  ),
  TabSpec(
    ShellTab.apps,
    'apps',
    Icons.grid_view_outlined,
    Icons.grid_view_rounded,
    'Apps & Spaces',
    () => const AppsPage(),
  ),
];

/// Mini-apps on the bar get ids from here up, handed out as they are first seen this session; settings keep
/// them by name ('app:weather'), so the numbers never need to stay the same between runs.
const appTabBase = 1000;
final _appTabIds = <String, int>{};
final _appTabApps = <int, String>{};

/// The bar id for the mini-app [appId].
int appTab(String appId) => _appTabIds.putIfAbsent(appId, () {
  final n = appTabBase + _appTabIds.length;
  _appTabApps[n] = appId;
  return n;
});

/// Mini-apps that can sit on the bar: every app except the ones that already are tabs of their own.
List<MiniApp> barApps() {
  final tabIds = {for (final t in tabSpecs) t.id};
  return [
    for (final a in miniApps)
      if (!tabIds.contains(a.id)) a,
  ];
}

MiniApp? _barApp(String id) {
  for (final a in barApps()) {
    if (a.id == id) return a;
  }
  return null;
}

final _appSpecs = <int, TabSpec>{};

/// The tab with this id: a built-in tab, or a mini-app pinned to the bar.
TabSpec tabSpec(int tab) {
  if (tab < appTabBase) return tabSpecs.firstWhere((t) => t.tab == tab);
  return _appSpecs.putIfAbsent(tab, () {
    final id = _appTabApps[tab] ?? '';
    final app = _barApp(id);
    if (app == null) return TabSpec(tab, 'app:$id', Icons.apps_rounded, Icons.apps_rounded, id, () => const SizedBox());
    return TabSpec(tab, 'app:$id', app.icon, app.icon, app.title, () => Builder(builder: app.builder));
  });
}

/// Which tabs follow Ember on the bar, in order, and which one opens on start.
const tabsKey = 'shell.tabs';
const startTabKey = 'shell.startTab';

/// The bar holds Ember and at most this many more (5 total in the Muse floating pill dock).
const maxExtraTabs = 4;
const defaultTabs = [ShellTab.calendar, ShellTab.research, ShellTab.wallet, ShellTab.apps];

/// The tabs after Home, in the owner's order. Unknown names are skipped, and an empty or broken value falls
/// back to the starting four, so the bar always has at least two tabs.
List<int> barTabs(AppSettings s) {
  final raw = s.raw(tabsKey);
  if (raw == null) return defaultTabs;
  // Notes had a tab of its own before it joined To-do in Lists.
  final byId = {for (final t in tabSpecs.skip(1)) t.id: t.tab, 'notes': ShellTab.todo};
  final out = <int>[];
  for (final id in raw.split(',')) {
    final t = id.startsWith('app:') ? (_barApp(id.substring(4)) == null ? null : appTab(id.substring(4))) : byId[id];
    if (t != null && !out.contains(t) && out.length < maxExtraTabs) out.add(t);
  }
  return out.isEmpty ? defaultTabs : out;
}

/// The tabs the bar shows after Home.
List<int> shownTabs(AppSettings s) => barTabs(s);

Future<void> setBarTabs(AppSettings s, List<int> tabs) =>
    s.setRaw(tabsKey, [for (final t in tabs) tabSpec(t).id].join(','));

/// The tab Hub opens on, if it is still on the bar; Home otherwise.
int startTab(AppSettings s) {
  final raw = s.raw(startTabKey);
  final id = raw == 'notes' ? 'todo' : raw;
  final tabs = shownTabs(s);
  for (final t in tabs) {
    if (tabSpec(t).id == id) return t;
  }
  return ShellTab.home;
}

/// Top-level navigation: bottom bar + slide-out drawer on phones, collapsible Astryx sidebar on wide windows.
class Shell extends StatefulWidget {
  const Shell({super.key});

  /// Whether a mobile drawer menu is attached in this ancestor scope.
  static bool hasMenu(BuildContext context) => context.getInheritedWidgetOfExactType<_ShellScope>() != null;

  /// Opens the mobile navigation drawer when present.
  static void openMenu(BuildContext context) => context.getInheritedWidgetOfExactType<_ShellScope>()?.openMenu();

  static _ShellState? _open;

  /// Opens a tab by its place on the bar, from the keyboard (see app_keys.dart).
  static void selectByKey(int position) => _open?.select(position, byKey: true);

  /// Opens the Ember tab.
  static void openHome() => _open?._show(ShellTab.home);

  /// The open tab, by its [ShellTab] id.
  static int? get openTab => _open?._tab;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellScope extends InheritedWidget {
  const _ShellScope({required this.openMenu, required super.child});
  final VoidCallback openMenu;

  @override
  bool updateShouldNotify(_ShellScope old) => false;
}

class _ShellState extends State<Shell> with SingleTickerProviderStateMixin {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// The open tab, by [ShellTab] id.
  int _tab = ShellTab.home;
  List<int> _order = [ShellTab.home, ...defaultTabs];
  AppSettings? _settings;
  Timer? _barHold;
  Offset? _barDown;
  bool _barHeld = false;

  /// Fades a tab in when it is picked, so the change of page is seen and not a jump.
  late final _fade = AnimationController(vsync: this, duration: Motion.press, value: 1);
  late final _fadeIn = Tween(begin: 0.15, end: 1.0).animate(CurvedAnimation(parent: _fade, curve: Motion.out));

  /// A list position per tab, so picking the open tab again can take that page back to its top.
  final _scrolls = <int, ScrollController>{};

  /// The open tab was picked from the keyboard, so the bar shows it without moving.
  bool _byKey = false;

  // Tabs are built the first time they are opened, then kept alive, so start-up only pays for Home.
  final _visited = <int>{ShellTab.home};

  // Made once, so a redraw of the shell (a tab added, say) does not rebuild the pages under it.
  final _pages = <int, Widget>{};

  Widget _page(int tab) => _pages.putIfAbsent(tab, () {
    final t = tabSpec(tab);
    return KeyedSubtree(
      key: ValueKey(t.id),
      child: switch (t.tab) {
        ShellTab.home => AiChatPage(agent: true, inTab: true, museHome: true, onOpenTab: openTab),
        _ => t.page(),
      },
    );
  });

  @override
  void initState() {
    super.initState();
    Shell._open = this;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Listened to directly, not through Hub, so the shell only redraws when the tabs change.
    final s = context.getInheritedWidgetOfExactType<Hub>()?.settings;
    if (s == null || s == _settings) return;
    _settings?.removeListener(_settingsChanged);
    _settings = s..addListener(_settingsChanged);
    // The side menu starts as a copy of the bar, then lives on its own: saved once, so changing the bar
    // later never changes the menu.
    if (s.raw(sideMenuKey) == null) s.setRaw(sideMenuKey, sideMenuIds(s).join(','), quiet: true);
    _order = [ShellTab.home, ...shownTabs(s)];
    // The phone may have closed Ember a moment ago: then it opens where it was.
    final last = lastTab(s);
    _tab = _order.where((t) => tabSpec(t).id == last).firstOrNull ?? startTab(s);
    _visited.add(_tab);
  }

  @override
  void dispose() {
    if (Shell._open == this) Shell._open = null;
    _barHold?.cancel();
    _settings?.removeListener(_settingsChanged);
    _fade.dispose();
    for (final c in _scrolls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _settingsChanged() {
    final next = [ShellTab.home, ...shownTabs(_settings!)];
    if (listEquals(next, _order)) return;
    setState(() {
      _order = next;
      if (!_order.contains(_tab)) _tab = ShellTab.home;
    });
  }

  /// Opens a tab by position on the bar (taps, Ctrl+1 to Ctrl+N).
  void select(int position, {bool byKey = false}) {
    if (position < 0 || position >= _order.length) return;
    final tab = _order[position];
    if (tab == _tab) return _toTop(tab);
    _show(tab, byKey: byKey);
  }

  /// The open tab was picked again: its page scrolls back to the top, as in other phone apps.
  void _toTop(int tab) {
    for (final p in [...?_scrolls[tab]?.positions]) {
      if (!p.hasContentDimensions || p.pixels <= p.minScrollExtent) continue;
      Motion.reduced(context)
          ? p.jumpTo(p.minScrollExtent)
          : p.animateTo(p.minScrollExtent, duration: Motion.page, curve: Motion.out);
    }
  }

  void _show(int tab, {bool byKey = false}) {
    _byKey = byKey;
    if (tab != _tab) {
      Diagnostics.instance.opened('tab:${tabSpec(tab).id}');
      byKey || Motion.reduced(context) ? _fade.value = 1 : _fade.forward(from: 0);
    }
    setState(() {
      _tab = tab;
      _visited.add(tab);
    });
  }

  /// Opens a tab by [ShellTab] id. One the owner took off the bar opens as an ordinary page instead.
  void openTab(int tab) {
    if (_order.contains(tab)) {
      _show(tab);
    } else {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => tabSpec(tab).page()));
    }
  }

  void _customize() {
    HapticFeedback.mediumImpact();
    showTabsSheet(context);
  }

  @override
  Widget build(BuildContext context) {
    final body = Focus(
      autofocus: true,
      child: FadeTransition(
        opacity: _fadeIn,
        child: IndexedStack(
          index: _order.indexOf(_tab),
          children: [
            for (final t in _order)
              _visited.contains(t)
                  ? RepaintBoundary(
                      key: ValueKey('tab-$t'),
                      child: PrimaryScrollController(
                        controller: _scrolls.putIfAbsent(t, ScrollController.new),
                        child: TickerMode(
                          enabled: t == _tab,
                          child: HubWhenShown(shown: t == _tab, child: _page(t)),
                        ),
                      ),
                    )
                  : KeyedSubtree(key: ValueKey('empty-$t'), child: const SizedBox()),
          ],
        ),
      ),
    );
    final wide = MediaQuery.sizeOf(context).width >= 720;

    // Back on any other tab goes to Home first; only back on Home leaves the app.
    return PopScope(
      canPop: _tab == ShellTab.home,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        // The open side menu goes first. The route asks this before it closes the menu by itself.
        final scaffold = _scaffoldKey.currentState;
        if (scaffold != null && scaffold.isDrawerOpen) return scaffold.closeDrawer();
        if (_tab != ShellTab.home) _show(ShellTab.home);
      },
      child: wide ? _rail(context, body) : _bar(context, body),
    );
  }

  Widget _rail(BuildContext context, Widget body) => Scaffold(
    body: Row(
      children: [
        AstryxSideNav(order: _order, activeTab: _tab, onSelect: select, onCustomize: _customize),
        VerticalDivider(width: 1, color: Palette.of(context).line),
        Expanded(child: body),
      ],
    ),
  );

  Widget _bar(BuildContext context, Widget body) => _ShellScope(
    openMenu: () => _scaffoldKey.currentState?.openDrawer(),
    child: Scaffold(
      key: _scaffoldKey,
      drawer: AstryxMobileDrawer(
        order: _order,
        activeTab: _tab,
        onSelect: select,
        onCustomize: _customize,
        hostContext: context,
      ),
      // Pages run on under the bar; it blurs what passes beneath and fades it out above its top edge.
      extendBody: true,
      body: body,
      // Holding the bar opens the tab picker.
      bottomNavigationBar: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) {
          _barHeld = false;
          _barDown = e.position;
          _barHold?.cancel();
          _barHold = Timer(kLongPressTimeout, () {
            _barHeld = true;
            if (mounted) _customize();
          });
        },
        onPointerMove: (e) {
          final down = _barDown;
          if (down != null && (e.position - down).distance > 18) {
            _barHold?.cancel();
            _barHold = null;
          }
        },
        onPointerUp: (_) {
          _barHold?.cancel();
          _barHold = null;
          _barDown = null;
        },
        onPointerCancel: (_) {
          _barHold?.cancel();
          _barHold = null;
          _barDown = null;
          _barHeld = false;
        },
        child: _FloatingBar(
          tabs: _order.length,
          selected: _order.indexOf(_tab),
          jump: _byKey,
          onSlide: () {
            if (_barHeld) return false;
            _barHold?.cancel();
            _barHold = null;
            return true;
          },
          onSelect: select,
          builder: (lit) => NavigationBar(
            height: navBarHeight - 2,
            selectedIndex: lit,
            onDestinationSelected: (i) {
              if (_barHeld) {
                _barHeld = false;
                return;
              }
              HapticFeedback.selectionClick();
              select(i);
            },
            backgroundColor: Colors.transparent,
            // The bar draws its own, which slides.
            indicatorColor: Colors.transparent,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
            destinations: [
              for (final t in _order.map(tabSpec))
                NavigationDestination(
                  tooltip: t.label,
                  icon: Icon(t.icon),
                  selectedIcon: Icon(t.selectedIcon),
                  label: t.label,
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// How tall the floating tab bar is, and how far its pill sits off the bottom edge.
const navBarHeight = 62.0;
const navBarMargin = 10.0;

/// How wide each tab in it is at most: the bar is as wide as its tabs, not as the screen.
const navBarTab = 82.0;

/// How far up a page's own floating button lifts, so it clears the bar the page runs under.
const navBarLift = navBarHeight + navBarMargin + 6;

/// Lifts a page's floating button clear of the floating bar. A page of its own has no bar under it, and neither has a
/// wide window: there the button stays in the corner. Null stays null.
Widget? aboveBar(Widget? button) => button == null
    ? null
    : Builder(
        builder: (context) {
          final bar = MediaQuery.sizeOf(context).width < 720 && ModalRoute.of(context)?.canPop != true;
          return Padding(
            padding: EdgeInsets.only(bottom: bar ? navBarLift : 0),
            child: button,
          );
        },
      );

/// The see-through glass the bottom bar is made of, and Home's ask bar with it.
Color frostedGlass(BuildContext context) {
  final p = Palette.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  return p.background.withValues(alpha: dark ? 0.72 : 0.78);
}

/// How much the glass blurs what passes beneath it.
const frostedBlur = 22.0;

/// The hairline along the glass's edge.
BorderSide frostedEdge(BuildContext context) =>
    BorderSide(color: Palette.of(context).line.withValues(alpha: 0.6), width: 0.5);

/// The bottom bar as a rounded pane of frosted glass that floats above the page: the page runs on
/// beneath it, blurred, and the pill's own edge is the only boundary.
///
/// A finger that slides along it takes the mark with it, as on an iPhone; the page changes when the finger lets go.
class _FloatingBar extends StatefulWidget {
  const _FloatingBar({
    required this.tabs,
    required this.selected,
    required this.jump,
    required this.onSlide,
    required this.onSelect,
    required this.builder,
  });
  final int tabs;
  final int selected;

  /// The tab was picked from the keyboard: the mark is there at once.
  final bool jump;

  /// A finger starts to slide. False when the bar is already being held.
  final bool Function() onSlide;
  final ValueChanged<int> onSelect;

  /// Builds the tabs, with the one at this position lit.
  final Widget Function(int lit) builder;

  @override
  State<_FloatingBar> createState() => _FloatingBarState();
}

class _FloatingBarState extends State<_FloatingBar> with SingleTickerProviderStateMixin {
  /// How far the mark is from where it belongs, in tabs. It only ever springs to nothing, so a move can be caught,
  /// turned round or let go at any point and goes on from there at the speed it has.
  late final _off = AnimationController.unbounded(vsync: this, value: 0);

  /// Where the mark belongs while no finger has it.
  late int _home = widget.selected;

  /// Where the finger is, in tabs, while it slides.
  double? _finger;
  int? _lit;
  bool _lost = false;

  double get _at => _resist((_finger ?? _home) + _off.value);

  /// Past the ends the mark gives a little and no more.
  double _resist(double x) {
    final end = widget.tabs - 1.0;
    final over = x < 0 ? -x : math.max(0.0, x - end);
    final give = 0.1 * over / (over + 0.4);
    return x < 0 ? -give : math.min(x, end) + give;
  }

  /// Where a finger at [dx] is, with a tab [tab] wide.
  double _tabAt(double dx, double tab) {
    final x = dx / tab - 0.5;
    return Directionality.of(context) == TextDirection.rtl ? widget.tabs - 1 - x : x;
  }

  /// The mark now belongs at [to] and goes there from [from], starting at [speed] tabs a second.
  void _settle(double from, double to, double speed, {bool jump = false}) {
    if (jump || Motion.reduced(context)) {
      _off.value = 0;
    } else {
      _off.animateWith(SpringSimulation(Motion.spring, from - to, 0, speed, snapToEnd: true));
    }
  }

  @override
  void didUpdateWidget(_FloatingBar old) {
    super.didUpdateWidget(old);
    if (_finger != null || widget.selected == _home) return;
    final from = _at, speed = _off.velocity;
    _home = widget.selected;
    _settle(from, _home.toDouble(), speed, jump: widget.jump);
  }

  @override
  void dispose() {
    _off.dispose();
    super.dispose();
  }

  void _start(DragStartDetails d, double tab) {
    if (!widget.onSlide()) return;
    final from = _at, speed = _off.velocity;
    _lost = false;
    setState(() => _finger = _tabAt(d.localPosition.dx, tab));
    // It catches up with a finger that came down on another tab.
    _settle(from, _finger!, speed);
    _light();
  }

  void _move(DragUpdateDetails d, double tab) {
    if (_finger == null) return;
    setState(() => _finger = _tabAt(d.localPosition.dx, tab));
    _light();
  }

  void _light() {
    final lit = _finger!.round().clamp(0, widget.tabs - 1);
    if (lit == (_lit ?? widget.selected)) return;
    HapticFeedback.selectionClick();
    setState(() => _lit = lit);
  }

  void _end(DragEndDetails d, double tab) {
    if (_finger == null) return;
    final from = _at;
    var speed = (d.primaryVelocity ?? 0) / tab;
    if (Directionality.of(context) == TextDirection.rtl) speed = -speed;
    // The tab it would come to rest on. A swipe the phone took for itself (back, home) picks nothing.
    final to = _lost ? widget.selected : (from + speed * 0.08).round().clamp(0, widget.tabs - 1);
    if (!_lost && to != (_lit ?? widget.selected)) HapticFeedback.selectionClick();
    setState(() {
      _home = to;
      _finger = _lit = null;
    });
    _settle(from, to.toDouble(), _lost ? 0 : speed);
    if (to != widget.selected) widget.onSelect(to);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final fill = Theme.of(context).navigationBarTheme.indicatorColor ?? p.raised;
    final way = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: navBarMargin),
      child: Align(
        heightFactor: 1,
        // See-through glass, like Home's top buttons and message bar: the page runs on beneath it.
        child: LayoutBuilder(
          builder: (context, box) {
            const inset = 4.0;
            final tab = math.min(navBarTab, (box.maxWidth - 2 * 16 - 2 * inset) / widget.tabs);
            return RepaintBoundary(
              child: Glass(
                blur: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: inset),
                  child: SizedBox(
                    width: tab * widget.tabs,
                    child: Listener(
                      onPointerCancel: (_) => _lost = true,
                      child: GestureDetector(
                        excludeFromSemantics: true,
                        onHorizontalDragStart: (d) => _start(d, tab),
                        onHorizontalDragUpdate: (d) => _move(d, tab),
                        onHorizontalDragEnd: (d) => _end(d, tab),
                        child: Stack(
                          children: [
                            PositionedDirectional(
                              start: 0,
                              width: tab,
                              top: inset,
                              bottom: inset,
                              child: AnimatedBuilder(
                                animation: _off,
                                builder: (context, mark) =>
                                    Transform.translate(offset: Offset(_at * tab * way, 0), child: mark),
                                // Lifted off the glass while a finger has it.
                                child: TweenAnimationBuilder<double>(
                                  tween: Tween(end: _finger == null ? 0 : 1),
                                  duration: Motion.press,
                                  curve: Motion.out,
                                  builder: (context, up, _) => Transform.scale(
                                    scale: Motion.reduced(context) ? 1 : 1 + 0.06 * up,
                                    child: RepaintBoundary(
                                      child: DecoratedBox(
                                        key: const ValueKey('bar-mark'),
                                        decoration: ShapeDecoration(
                                          color: Color.lerp(
                                            fill,
                                            Color.alphaBlend(p.ink.withValues(alpha: 0.1), fill),
                                            up,
                                          ),
                                          shape: const StadiumBorder(),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            RepaintBoundary(child: widget.builder(_lit ?? widget.selected)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
