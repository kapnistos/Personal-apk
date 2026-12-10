import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../apps/ai/ai_chat_page.dart' show HomeChat;
import '../apps/ai/chat_memory.dart';
import '../apps/registry.dart';
import '../apps/spaces/my_spaces.dart';
import '../core/astryx.dart';
import '../core/db/database.dart';
import '../core/diagnostics.dart';
import '../core/ember_mascot.dart';
import '../core/mini_app.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/watch_builder.dart';
import '../core/widgets.dart';
import 'connectors_page.dart';
import 'customize.dart';
import 'me_page.dart';
import 'search_page.dart';
import 'shell.dart';

/// Collapsible Astryx-inspired sidebar for wide screens (>= 720px).
class AstryxSideNav extends StatelessWidget {
  const AstryxSideNav({
    super.key,
    required this.order,
    required this.activeTab,
    required this.onSelect,
    required this.onCustomize,
  });

  final List<int> order;
  final int activeTab;
  final ValueChanged<int> onSelect;
  final VoidCallback onCustomize;

  /// Position of [activeTab] in [order], matching NavigationRail's contract for shortcuts and tests.
  int get selectedIndex => order.indexOf(activeTab);

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final p = Palette.of(context);
    final collapsed = isSidebarCollapsed(s);

    return GestureDetector(
      onLongPress: () {
        HapticFeedback.mediumImpact();
        showNavMenuSheet(context);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        width: collapsed ? 76 : 264,
        color: p.surface,
        child: SafeArea(
          right: false,
          child: LayoutBuilder(
            builder: (context, constraints) => _NavMenuBody(
              order: order,
              activeTab: activeTab,
              collapsed: constraints.maxWidth < 180,
              isDrawer: false,
              hostContext: context,
              onSelect: onSelect,
              onToggleCollapse: () => setSidebarCollapsed(s, !collapsed),
            ),
          ),
        ),
      ),
    );
  }
}

/// Slide-out Astryx/Muse-inspired navigation drawer for phones and narrow windows (< 720px).
class AstryxMobileDrawer extends StatelessWidget {
  const AstryxMobileDrawer({
    super.key,
    required this.order,
    required this.activeTab,
    required this.onSelect,
    required this.onCustomize,
    required this.hostContext,
  });

  final List<int> order;
  final int activeTab;
  final ValueChanged<int> onSelect;
  final VoidCallback onCustomize;
  final BuildContext hostContext;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final width = math.min(300.0, MediaQuery.sizeOf(context).width * 0.84);
    return Drawer(
      width: width,
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.horizontal(right: Radius.circular(18)),
        side: BorderSide(color: p.line),
      ),
      child: SafeArea(
        child: GestureDetector(
          // Holding the menu edits it: what is pinned here, and the bar.
          onLongPress: () {
            HapticFeedback.mediumImpact();
            Navigator.of(context).pop();
            showNavMenuSheet(hostContext);
          },
          child: _NavMenuBody(
            order: order,
            activeTab: activeTab,
            collapsed: false,
            isDrawer: true,
            hostContext: hostContext,
            onSelect: onSelect,
          ),
        ),
      ),
    );
  }
}

class _NavMenuBody extends StatelessWidget {
  const _NavMenuBody({
    required this.order,
    required this.activeTab,
    required this.collapsed,
    required this.isDrawer,
    required this.hostContext,
    required this.onSelect,
    this.onToggleCollapse,
  });

  final List<int> order;
  final int activeTab;
  final bool collapsed;
  final bool isDrawer;
  final BuildContext hostContext;
  final ValueChanged<int> onSelect;
  final VoidCallback? onToggleCollapse;

  void _closeIfDrawer(BuildContext context) {
    if (isDrawer) Navigator.of(context).pop();
  }

  void _openPage(BuildContext context, Widget page) {
    _closeIfDrawer(context);
    Navigator.of(hostContext).push(MaterialPageRoute(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final tabs = order.map(tabSpec).toList();

    final homePos = order.indexOf(ShellTab.home);
    void toHomeThen(VoidCallback? Function() action) {
      _closeIfDrawer(context);
      if (homePos >= 0) onSelect(homePos);
      // The Home chat may be built only now; act on it once it is there.
      WidgetsBinding.instance.addPostFrameCallback((_) => action()?.call());
    }

    final chats = context.settings.aiEnabled ? ChatMemory(context.settings).list().take(8).toList() : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(context, p),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              if (collapsed) ...[_searchIcon(context, p), const SizedBox(height: 8)] else _section(p, 'Tabs'),
              for (final (i, t) in tabs.indexed)
                AstryxNavItem(
                  icon: t.icon,
                  selectedIcon: t.selectedIcon,
                  label: t.label,
                  selected: t.tab == activeTab,
                  collapsed: collapsed,
                  onTap: () {
                    _closeIfDrawer(context);
                    onSelect(i);
                  },
                ),
              _PinnedItems(order: order, collapsed: collapsed, open: (page) => _openPage(context, page)),
              _divider(p),
              if (!collapsed) _section(p, 'More'),
              AstryxNavItem(
                icon: Icons.power_outlined,
                label: 'Connectors',
                collapsed: collapsed,
                onTap: () => _openPage(context, const ConnectorsPage()),
              ),
              AstryxNavItem(
                icon: Icons.add_box_outlined,
                label: 'Create a space',
                collapsed: collapsed,
                onTap: () {
                  _closeIfDrawer(context);
                  editSpace(hostContext);
                },
              ),
              AstryxNavItem(
                icon: Icons.tune_rounded,
                label: 'Edit menu and bar',
                collapsed: collapsed,
                onTap: () {
                  _closeIfDrawer(context);
                  showNavMenuSheet(hostContext);
                },
              ),
              if (!collapsed)
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 6, 22, 4),
                  child: Text(
                    'Make Ember yours. Pin any app here or on the bar, reorder them, or add a space for anything '
                    'you care about.',
                    style: TextStyle(fontSize: 13.5, height: 1.35, color: p.muted),
                  ),
                ),
              if (chats != null && !collapsed) ...[
                _divider(p),
                _section(p, 'Chats'),
                if (chats.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 2, 22, 4),
                    child: Text(
                      'Will appear here once you start one',
                      style: TextStyle(fontSize: 13.5, color: p.muted),
                    ),
                  )
                else
                  for (final c in chats)
                    AstryxNavItem(
                      icon: Icons.chat_bubble_outline_rounded,
                      label: c.name,
                      collapsed: false,
                      onTap: () => toHomeThen(() {
                        final open = HomeChat.open;
                        return open == null ? null : () => open(c.id);
                      }),
                    ),
              ],
            ],
          ),
        ),
        _bottomRow(context, p, aiOn: context.settings.aiEnabled, newChat: () => toHomeThen(() => HomeChat.newChat)),
      ],
    );
  }

  Widget _divider(Palette p) => Padding(
    padding: EdgeInsets.symmetric(horizontal: collapsed ? 16 : 20, vertical: 10),
    child: Divider(height: 1, color: p.line),
  );

  Widget _section(Palette p, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(22, 6, 20, 6),
    child: Text(
      title.toUpperCase(),
      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 0.7, color: p.muted),
    ),
  );

  Widget _header(BuildContext context, Palette p) {
    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
        child: Column(
          children: [
            const EmberMascot(size: 34),
            const SizedBox(height: 8),
            IconButton(
              tooltip: 'Expand menu',
              onPressed: onToggleCollapse,
              icon: Icon(Icons.chevron_right_rounded, color: p.muted),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 8, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Ember',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: display,
                fontSize: 30,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.6,
                color: p.ink,
              ),
            ),
          ),
          if (!isDrawer && onToggleCollapse != null)
            IconButton(
              tooltip: 'Collapse menu',
              onPressed: onToggleCollapse,
              icon: Icon(Icons.chevron_left_rounded, size: 20, color: p.muted),
            ),
        ],
      ),
    );
  }

  Widget _searchIcon(BuildContext context, Palette p) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
    child: Tooltip(
      message: 'Search (Ctrl+K)',
      child: Material(
        color: p.surface,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () => _openPage(context, const SearchPage()),
          child: Container(
            height: 40,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: p.line),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.search_rounded, size: 20, color: p.muted),
          ),
        ),
      ),
    ),
  );

  /// Settings, Search and New chat along the bottom, in reach of a thumb.
  Widget _bottomRow(BuildContext context, Palette p, {required bool aiOn, required VoidCallback newChat}) {
    final settings = _RoundButton(
      icon: Icons.settings_outlined,
      tooltip: 'Settings',
      onTap: () => _openPage(context, const MePage()),
    );
    final chat = _RoundButton(icon: Icons.edit_square, tooltip: 'New chat', onTap: newChat);
    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (aiOn) ...[chat, const SizedBox(height: 8)],
            settings,
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
      child: Row(
        children: [
          settings,
          const SizedBox(width: 8),
          Expanded(
            child: Press(
              child: Material(
                color: p.raised,
                shape: StadiumBorder(side: BorderSide(color: p.line)),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: () => _openPage(context, const SearchPage()),
                  child: Container(
                    height: 46,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Search',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: p.muted),
                          ),
                        ),
                        if (!isDrawer)
                          Text(
                            'Ctrl K',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.muted),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (aiOn) ...[const SizedBox(width: 8), chat],
        ],
      ),
    );
  }
}

/// The apps and spaces pinned to the menu, under the tabs. Ones already on the bar are left out.
class _PinnedItems extends StatelessWidget {
  const _PinnedItems({required this.order, required this.collapsed, required this.open});
  final List<int> order;
  final bool collapsed;
  final ValueChanged<Widget> open;

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final pins = pinnedMenuIds(s);
    if (pins.isEmpty) return const SizedBox.shrink();
    final onBar = {for (final t in order) tabSpec(t).id};
    Widget list(List<Space> spaces) {
      final byId = {for (final a in miniApps) 'app:${a.id}': a, for (final a in customSpaceApps(spaces)) a.id: a};
      final apps = [
        for (final id in pins)
          if (byId[id] case final app? when !onBar.contains(id) && !onBar.contains(app.id)) app,
      ];
      if (apps.isEmpty) return const SizedBox.shrink();
      final p = Palette.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: collapsed ? 16 : 20, vertical: 10),
            child: Divider(height: 1, color: p.line),
          ),
          if (!collapsed)
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 6, 20, 6),
              child: Text(
                'PINNED',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 0.7, color: p.muted),
              ),
            ),
          for (final a in apps)
            AstryxNavItem(
              icon: a.icon,
              label: a.title,
              collapsed: collapsed,
              onTap: () {
                Diagnostics.instance.opened('app:${a.id}');
                open(Builder(builder: a.builder));
              },
            ),
        ],
      );
    }

    // Spaces only need reading when one of your own is pinned.
    if (!pins.any((id) => id.startsWith('space:'))) return list(const []);
    return WatchBuilder<List<Space>>(
      watch: context.db.watchSpaces,
      builder: (context, snap) => list(snap.data ?? const []),
    );
  }
}

/// Bottom sheet to pin, unpin, and reorder Spaces and mini-apps in the sidebar/drawer,
/// or jump to bottom tab customization.
Future<void> showNavMenuSheet(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  builder: (_) => const SafeArea(child: _NavMenuSheet()),
);

class _NavMenuSheet extends StatefulWidget {
  const _NavMenuSheet();

  @override
  State<_NavMenuSheet> createState() => _NavMenuSheetState();
}

class _NavMenuSheetState extends State<_NavMenuSheet> {
  late final AppSettings _s = context.getInheritedWidgetOfExactType<Hub>()!.settings;
  late List<String> _pinned = List.of(pinnedMenuIds(_s));

  void _toggle(String pinId, bool add) {
    HapticFeedback.selectionClick();
    setState(() {
      if (add) {
        if (!_pinned.contains(pinId)) _pinned.add(pinId);
      } else {
        _pinned.remove(pinId);
      }
    });
    setPinnedMenuIds(_s, _pinned);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      builder: (context, controller) => WatchBuilder<List<Space>>(
        watch: context.db.watchSpaces,
        builder: (context, snap) {
          final all = <(String, MiniApp)>[
            for (final a in miniApps) ('app:${a.id}', a),
            for (final s in customSpaceApps(snap.data ?? const <Space>[])) (s.id, s),
          ];
          final byId = {for (final e in all) e.$1: e.$2};
          final pinnedItems = [
            for (final id in _pinned)
              if (byId[id] case final app?) (id, app),
          ];
          final unpinnedItems = [
            for (final e in all)
              if (!_pinned.contains(e.$1)) e,
          ];

          return ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Pinned menu',
                      style: TextStyle(
                        fontFamily: display,
                        fontSize: 20,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.4,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Pin any app or space to the menu, or drag to reorder. To put one on the bar, use Bottom tabs.',
                      style: TextStyle(color: p.muted, height: 1.35),
                    ),
                  ],
                ),
              ),
              Card(
                child: ListTile(
                  leading: const RowIcon(Icons.view_carousel_outlined),
                  title: const Text('Bottom tabs'),
                  subtitle: Text(tabsSummary(_s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.pop(context);
                    showTabsSheet(context);
                  },
                ),
              ),
              if (pinnedItems.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Padding(padding: EdgeInsets.only(left: 4, bottom: 6), child: SectionLabel('Pinned')),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: ReorderableListView(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    buildDefaultDragHandles: false,
                    onReorderItem: (from, to) {
                      HapticFeedback.selectionClick();
                      setState(() {
                        final moved = pinnedItems.removeAt(from);
                        pinnedItems.insert(to, moved);
                        _pinned = [for (final e in pinnedItems) e.$1];
                      });
                      setPinnedMenuIds(_s, _pinned);
                    },
                    children: [
                      for (final (i, (id, app)) in pinnedItems.indexed)
                        ListTile(
                          key: ValueKey('pin-$id'),
                          leading: Icon(app.icon, color: dark ? Color.lerp(app.color, Colors.white, 0.35)! : app.color),
                          title: Text(app.title),
                          subtitle: Text(app.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Unpin',
                                icon: Icon(Icons.remove_circle_outline_rounded, color: p.muted),
                                onPressed: () => _toggle(id, false),
                              ),
                              ReorderableDragStartListener(
                                index: i,
                                child: Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Icon(Icons.drag_handle_rounded, color: p.muted),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (unpinnedItems.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Padding(padding: EdgeInsets.only(left: 4, bottom: 6), child: SectionLabel('Available')),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final (i, (id, app)) in unpinnedItems.indexed) ...[
                        if (i > 0) Divider(height: 1, color: p.line),
                        ListTile(
                          leading: Icon(app.icon, color: dark ? Color.lerp(app.color, Colors.white, 0.35)! : app.color),
                          title: Text(app.title),
                          subtitle: Text(app.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: IconButton(
                            tooltip: 'Pin',
                            icon: Icon(Icons.add_circle_outline_rounded, color: p.accent),
                            onPressed: () => _toggle(id, true),
                          ),
                          onTap: () => _toggle(id, true),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// A round chip for the menu's bottom row: Settings and New chat.
class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        excludeSemantics: true,
        child: Press(
          child: Material(
            color: p.raised,
            shape: CircleBorder(side: BorderSide(color: p.line)),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () {
                HapticFeedback.selectionClick();
                onTap();
              },
              child: SizedBox(width: 46, height: 46, child: Icon(icon, size: 20, color: p.ink)),
            ),
          ),
        ),
      ),
    );
  }
}
