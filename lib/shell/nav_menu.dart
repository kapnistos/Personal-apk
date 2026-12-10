import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../apps/ai/ai_chat_page.dart' show HomeChat;
import '../apps/ai/chat_actions.dart';
import '../apps/ai/chat_memory.dart';
import '../apps/made/made_page.dart' show MadeAppsBuilder;
import '../apps/spaces/my_spaces.dart';
import '../core/astryx.dart';
import '../core/db/database.dart';
import '../core/diagnostics.dart';
import '../core/ember_mascot.dart';
import '../core/mini_app.dart';
import '../core/motion.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/watch_builder.dart';
import 'connectors_page.dart';
import 'me_page.dart';
import 'menu_editor_page.dart';
import 'menu_layout.dart';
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

    return RepaintBoundary(
      child: AnimatedContainer(
        duration: Motion.reduced(context) ? Duration.zero : Motion.swap,
        curve: Motion.out,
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
        child: KeyedSubtree(
          // Holding a chat opens its options; the menu itself is edited from the pencil by TABS.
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

    final memory = ChatMemory(context.settings);
    final chats = context.settings.aiEnabled ? memory.listPinnedFirst().take(8).toList() : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(context, p),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              if (collapsed) ...[
                _searchIcon(context, p),
                const SizedBox(height: 8),
              ] else
                _section(
                  p,
                  'Tabs',
                  action: IconButton(
                    tooltip: 'Edit menu and bar',
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    color: p.muted,
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () {
                      _closeIfDrawer(context);
                      openMenuEditor(hostContext);
                    },
                  ),
                ),
              // Ember first, then exactly what the owner chose for the menu (independent of the bar).
              AstryxNavItem(
                icon: tabs.first.icon,
                selectedIcon: tabs.first.selectedIcon,
                label: tabs.first.label,
                selected: activeTab == ShellTab.home,
                collapsed: collapsed,
                onTap: () {
                  _closeIfDrawer(context);
                  if (homePos >= 0) onSelect(homePos);
                },
              ),
              _SideMenuItems(
                order: order,
                activeTab: activeTab,
                collapsed: collapsed,
                onSelect: (i) {
                  _closeIfDrawer(context);
                  onSelect(i);
                },
                open: (page) => _openPage(context, page),
              ),
              _divider(p),
              if (!collapsed) _section(p, 'More'),
              AstryxNavItem(
                icon: Icons.power_outlined,
                label: 'Connections',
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
                  openMenuEditor(hostContext);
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
                      icon: memory.isPinned(c.id) ? Icons.push_pin_outlined : Icons.chat_bubble_outline_rounded,
                      label: c.name,
                      collapsed: false,
                      onLongPress: () => showChatActions(context, c),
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

  Widget _section(Palette p, String title, {Widget? action}) {
    final text = Text(
      title.toUpperCase(),
      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 0.7, color: p.muted),
    );
    if (action == null) return Padding(padding: const EdgeInsets.fromLTRB(22, 6, 20, 6), child: text);
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 10, 0),
      child: Row(
        children: [
          Expanded(child: text),
          action,
        ],
      ),
    );
  }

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

/// The side menu's own entries ([sideMenuIds]): a tab that is on the bar switches to it, anything else opens
/// as a page. Choosing them never touches the bar.
class _SideMenuItems extends StatelessWidget {
  const _SideMenuItems({
    required this.order,
    required this.activeTab,
    required this.collapsed,
    required this.onSelect,
    required this.open,
  });
  final List<int> order;
  final int activeTab;
  final bool collapsed;
  final ValueChanged<int> onSelect;
  final ValueChanged<Widget> open;

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final ids = sideMenuIds(s);
    if (ids.isEmpty) return const SizedBox.shrink();
    Widget list(List<Space> spaces, List<MiniApp> made) {
      final byId = {for (final c in menuChoices(s, spaces, made: made)) c.id: c};
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final id in ids)
            if (byId[id] case final c?)
              AstryxNavItem(
                icon: c.icon,
                label: c.title,
                selected: c.tab != null && c.tab == activeTab,
                collapsed: collapsed,
                onTap: () {
                  final pos = c.tab == null ? -1 : order.indexOf(c.tab!);
                  if (pos >= 0) {
                    onSelect(pos);
                  } else if (c.page != null) {
                    Diagnostics.instance.opened(id.startsWith('app:') ? id : 'menu:$id');
                    open(Builder(builder: c.page!));
                  }
                },
              ),
        ],
      );
    }

    // Spaces and made apps only need reading when one of them is in the menu.
    Widget withSpaces(List<MiniApp> made) => ids.any((id) => id.startsWith('space:'))
        ? WatchBuilder<List<Space>>(
            watch: context.db.watchSpaces,
            builder: (context, snap) => list(snap.data ?? const [], made),
          )
        : list(const [], made);
    return ids.any((id) => id.startsWith('made:'))
        ? MadeAppsBuilder(builder: (context, made) => withSpaces(made))
        : withSpaces(const []);
  }
}

/// Opens the menu and bar editor on the side menu (kept for older callers).
Future<void> showNavMenuSheet(BuildContext context) => openMenuEditor(context);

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
