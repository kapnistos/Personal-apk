import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../apps/ai/ai_page.dart';
import '../apps/calendar/calendar_page.dart';
import '../apps/lists/lists_page.dart';
import '../apps/research/research_page.dart';
import '../apps/wallet/wallet_page.dart';
import '../core/diagnostics.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import 'customize.dart';
import 'home_page.dart';
import 'nav_menu.dart';
import 'search_page.dart';

/// The bottom tabs, by a fixed id that does not change when the owner reorders them (Me → Bottom tabs).
/// Home's shortcuts open them through [HomePage.onOpenTab]; a tab that is not on the bar opens as a page.
abstract final class ShellTab {
  static const home = 0;
  static const calendar = 1;
  static const wallet = 2;

  /// Lists: To-do and Notes together.
  static const todo = 3;
  static const ai = 4;

  /// Research, ported from Research Organizer. Off the bar until chosen in Bottom tabs.
  static const research = 5;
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

/// Every tab, Home first, then the rest in their starting order.
final tabSpecs = <TabSpec>[
  TabSpec(ShellTab.home, 'home', Icons.grid_view_outlined, Icons.grid_view_rounded, 'Home', () => const SizedBox()),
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
  TabSpec(ShellTab.ai, 'ai', Icons.chat_bubble_outline_rounded, Icons.chat_bubble_rounded, 'AI', () => const AiPage()),
  TabSpec(
    ShellTab.research,
    'research',
    Icons.biotech_outlined,
    Icons.biotech_rounded,
    'Research',
    () => const ResearchPage(),
  ),
];

TabSpec tabSpec(int tab) => tabSpecs.firstWhere((t) => t.tab == tab);

/// Which tabs follow Home on the bar, in order, and which one opens on start.
const tabsKey = 'shell.tabs';
const startTabKey = 'shell.startTab';

/// The bar holds Home and at most this many more, so labels stay readable on a phone.
const maxExtraTabs = 4;
const defaultTabs = [ShellTab.calendar, ShellTab.wallet, ShellTab.todo, ShellTab.ai];

/// The tabs after Home, in the owner's order. Unknown names are skipped, and an empty or broken value falls
/// back to the starting four, so the bar always has at least two tabs.
List<int> barTabs(AppSettings s) {
  final raw = s.raw(tabsKey);
  if (raw == null) return defaultTabs;
  // Notes had a tab of its own before it joined To-do in Lists.
  final byId = {for (final t in tabSpecs.skip(1)) t.id: t.tab, 'notes': ShellTab.todo};
  final out = <int>[];
  for (final id in raw.split(',')) {
    final t = byId[id];
    if (t != null && !out.contains(t) && out.length < maxExtraTabs) out.add(t);
  }
  return out.isEmpty ? defaultTabs : out;
}

/// The tabs the bar shows after Home. With AI help switched off (Me → AI assistance) the AI tab leaves the
/// bar but stays in [barTabs], so it comes back in its place when AI is switched on again.
List<int> shownTabs(AppSettings s) {
  final tabs = barTabs(s);
  return s.aiEnabled
      ? tabs
      : [
          for (final t in tabs)
            if (t != ShellTab.ai) t,
        ];
}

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

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellScope extends InheritedWidget {
  const _ShellScope({required this.openMenu, required super.child});
  final VoidCallback openMenu;

  @override
  bool updateShouldNotify(_ShellScope old) => false;
}

class _ShellState extends State<Shell> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// The open tab, by [ShellTab] id.
  int _tab = ShellTab.home;
  List<int> _order = [ShellTab.home, ...defaultTabs];
  AppSettings? _settings;

  // Tabs are built the first time they are opened, then kept alive, so start-up only pays for Home.
  final _visited = <int>{ShellTab.home};

  // Made once, so a redraw of the shell (a tab added, say) does not rebuild the pages under it.
  late final Map<int, Widget> _pages = {
    for (final t in tabSpecs)
      t.tab: KeyedSubtree(
        key: ValueKey(t.id),
        child: switch (t.tab) {
          ShellTab.home => HomePage(onOpenTab: openTab),
          _ => t.page(),
        },
      ),
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Listened to directly, not through Hub, so the shell only redraws when the tabs change.
    final s = context.getInheritedWidgetOfExactType<Hub>()?.settings;
    if (s == null || s == _settings) return;
    _settings?.removeListener(_settingsChanged);
    _settings = s..addListener(_settingsChanged);
    _order = [ShellTab.home, ...shownTabs(s)];
    _tab = startTab(s);
    _visited.add(_tab);
  }

  @override
  void dispose() {
    _settings?.removeListener(_settingsChanged);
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
  void select(int position) {
    if (position < 0 || position >= _order.length) return;
    _show(_order[position]);
  }

  void _show(int tab) {
    if (tab != _tab) Diagnostics.instance.opened('tab:${tabSpec(tab).id}');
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
    final body = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SearchPage())),
        // Ctrl+1, Ctrl+2 and on jump to the tabs in their order on the bar.
        for (var i = 0; i < _order.length; i++)
          SingleActivator(LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i), control: true): () => select(i),
      },
      child: Focus(
        autofocus: true,
        child: IndexedStack(
          index: _order.indexOf(_tab),
          children: [
            for (final t in _order)
              _visited.contains(t) ? _pages[t]! : KeyedSubtree(key: ValueKey('empty-$t'), child: const SizedBox()),
          ],
        ),
      ),
    );
    final wide = MediaQuery.sizeOf(context).width >= 720;

    // Back on any other tab goes to Home first; only back on Home leaves the app.
    return PopScope(
      canPop: _tab == ShellTab.home,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _tab != ShellTab.home) _show(ShellTab.home);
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
      // Pages run on under the bar: it floats as a pill of frosted glass, and the page fades out around it.
      extendBody: true,
      body: body,
      // Holding the bar opens the tab picker.
      bottomNavigationBar: _FloatingBar(
        onLongPress: _customize,
        tabs: _order.length,
        child: NavigationBar(
          selectedIndex: _order.indexOf(_tab),
          onDestinationSelected: select,
          backgroundColor: Colors.transparent,
          height: floatingBarHeight,
          // Icons only, as in the pill: each label is still there for screen readers.
          labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
          indicatorColor: Color.alphaBlend(
            Palette.of(context).accent.withValues(alpha: 0.16),
            Palette.of(context).background,
          ),
          indicatorShape: const StadiumBorder(),
          destinations: [
            for (final t in _order.map(tabSpec))
              NavigationDestination(
                // No tooltip: holding the bar opens the tab picker instead.
                tooltip: '',
                icon: Icon(t.icon),
                selectedIcon: Icon(t.selectedIcon, color: Palette.of(context).accent),
                label: t.label,
              ),
          ],
        ),
      ),
    ),
  );
}

/// How far the fog above the bottom bar reaches up into the page.
const navFogHeight = 18.0;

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

/// How tall the floating tab pill is, and how much room each tab gets in it.
const floatingBarHeight = 60.0;
const floatingTabWidth = 64.0;

/// The gap between the pill and the bottom of the screen (above the system bar).
const floatingBarGap = 12.0;

/// The tab bar as a floating pill of frosted glass, centred above the bottom edge. A soft fog above and around
/// it lets scrolling content fade out instead of being cut off; taps beside the pill reach the page.
class _FloatingBar extends StatelessWidget {
  const _FloatingBar({required this.child, required this.tabs, required this.onLongPress});
  final Widget child;
  final int tabs;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final glass = frostedGlass(context);
    final safe = MediaQuery.paddingOf(context).bottom;
    final width = tabs * floatingTabWidth + 12;
    final radius = BorderRadius.circular(floatingBarHeight / 2);
    return SizedBox(
      height: navFogHeight + floatingBarHeight + floatingBarGap + safe,
      child: Stack(
        children: [
          // Taps pass straight through the fog to the page.
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [p.background.withValues(alpha: 0), p.background.withValues(alpha: 0.86)],
                    stops: const [0, 0.55],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: floatingBarGap + safe,
            child: Center(
              child: GestureDetector(
                onLongPress: onLongPress,
                child: ClipRRect(
                  borderRadius: radius,
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: frostedBlur, sigmaY: frostedBlur),
                    child: Container(
                      key: const ValueKey('floating-tab-bar'),
                      width: width,
                      height: floatingBarHeight,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      decoration: BoxDecoration(
                        color: glass,
                        borderRadius: radius,
                        border: Border.fromBorderSide(frostedEdge(context)),
                      ),
                      // The bar reads the safe area itself; the pill already sits above it.
                      child: MediaQuery.removePadding(context: context, removeBottom: true, child: child),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
