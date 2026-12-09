import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../apps/registry.dart';
import '../apps/spaces/my_spaces.dart';
import '../core/astryx.dart';
import '../core/db/database.dart';
import '../core/mini_app.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/sync/sync_service.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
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
      onLongPress: onCustomize,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        width: collapsed ? 76 : 248,
        color: p.background,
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
      backgroundColor: p.background,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.horizontal(right: Radius.circular(18)),
        side: BorderSide(color: p.line),
      ),
      child: SafeArea(
        child: GestureDetector(
          onLongPress: onCustomize,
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
    final s = context.settings;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final pinnedIds = pinnedMenuIds(s);
    final tabs = order.map(tabSpec).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(context, p),
        _searchButton(context, p),
        const SizedBox(height: 6),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              AstryxNavSection(
                title: 'Navigation',
                actionLabel: 'Tabs',
                onAction: () {
                  _closeIfDrawer(context);
                  showTabsSheet(hostContext);
                },
                collapsed: collapsed,
              ),
              for (final (i, t) in tabs.indexed)
                AstryxNavItem(
                  icon: t.icon,
                  selectedIcon: t.selectedIcon,
                  label: t.label,
                  selected: t.tab == activeTab,
                  collapsed: collapsed,
                  trailing: !isDrawer && !collapsed ? 'Ctrl+${i + 1}' : null,
                  onTap: () {
                    _closeIfDrawer(context);
                    onSelect(i);
                  },
                ),
              AstryxNavSection(
                title: 'Pinned',
                actionLabel: 'Edit',
                onAction: () {
                  _closeIfDrawer(context);
                  showNavMenuSheet(hostContext);
                },
                collapsed: collapsed,
              ),
              StreamBuilder<List<Space>>(
                stream: context.db.watchSpaces(),
                builder: (context, snap) {
                  final items = _resolvePinned(pinnedIds, snap.data ?? const <Space>[]);
                  if (items.isEmpty) {
                    if (collapsed) {
                      return AstryxNavItem(
                        icon: Icons.push_pin_outlined,
                        label: 'Pin apps & spaces',
                        collapsed: true,
                        onTap: () => showNavMenuSheet(hostContext),
                      );
                    }
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      child: OutlinedButton.icon(
                        onPressed: () {
                          _closeIfDrawer(context);
                          showNavMenuSheet(hostContext);
                        },
                        icon: const Icon(Icons.push_pin_outlined, size: 17),
                        label: const Text('Pin apps or spaces'),
                      ),
                    );
                  }
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final app in items)
                        AstryxNavItem(
                          icon: app.icon,
                          iconColor: dark ? Color.lerp(app.color, Colors.white, 0.35)! : app.color,
                          label: app.title,
                          collapsed: collapsed,
                          onTap: () {
                            _closeIfDrawer(context);
                            app.open(hostContext);
                          },
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
        Divider(height: 1, color: p.line),
        _footer(context, p),
      ],
    );
  }

  Widget _header(BuildContext context, Palette p) {
    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
        child: Column(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.asset('assets/icon/mark.png', width: 32, height: 32),
            ),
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
      padding: const EdgeInsets.fromLTRB(14, 14, 8, 10),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.asset('assets/icon/mark.png', width: 28, height: 28),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Ember',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: display,
                fontSize: 20,
                fontWeight: FontWeight.w500,
                letterSpacing: -0.3,
                color: p.ink,
              ),
            ),
          ),
          if (isDrawer)
            IconButton(
              tooltip: 'Close menu',
              onPressed: () => Navigator.of(context).pop(),
              icon: Icon(Icons.close_rounded, size: 20, color: p.muted),
            )
          else if (onToggleCollapse != null)
            IconButton(
              tooltip: 'Collapse menu',
              onPressed: onToggleCollapse,
              icon: Icon(Icons.chevron_left_rounded, size: 20, color: p.muted),
            ),
        ],
      ),
    );
  }

  Widget _searchButton(BuildContext context, Palette p) {
    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        child: Tooltip(
          message: 'Search (Ctrl+K)',
          child: Material(
            color: p.surface,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _openPage(context, const SearchPage()),
              child: Container(
                height: 40,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: p.line),
                ),
                alignment: Alignment.center,
                child: Icon(Icons.search_rounded, size: 20, color: p.muted),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Press(
        child: Material(
          color: p.surface,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _openPage(context, const SearchPage()),
            child: Container(
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.line),
              ),
              child: Row(
                children: [
                  Icon(Icons.search_rounded, size: 18, color: p.muted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Search',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, color: p.muted),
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
    );
  }

  Widget _footer(BuildContext context, Palette p) {
    final s = context.settings;
    final hidden = s.hideAmounts;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: collapsed ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 4, vertical: 2),
            child: ValueListenableBuilder<String>(
              valueListenable: SyncService.instance.status,
              builder: (context, syncStatus, _) => ValueListenableBuilder<int>(
                valueListenable: SyncService.instance.failures,
                builder: (context, failures, _) {
                  final (dotColor, label) = _syncBadge(p, syncStatus, failures);
                  return AstryxStatusPill(
                    label: label,
                    dotColor: dotColor,
                    collapsed: collapsed,
                    onTap: () => _openPage(context, const MePage()),
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 4),
          AstryxNavItem(
            icon: hidden ? Icons.visibility_off_rounded : Icons.visibility_outlined,
            selectedIcon: Icons.visibility_off_rounded,
            label: hidden ? 'Amounts hidden' : 'Hide amounts',
            selected: hidden,
            collapsed: collapsed,
            iconColor: hidden ? p.accent : null,
            onTap: () {
              HapticFeedback.selectionClick();
              s.setHideAmounts(!hidden);
            },
          ),
          AstryxNavItem(
            icon: Icons.person_outline_rounded,
            label: 'Me & settings',
            collapsed: collapsed,
            onTap: () => _openPage(context, const MePage()),
          ),
        ],
      ),
    );
  }

  static (Color, String) _syncBadge(Palette p, String status, int failures) {
    if (failures >= SyncService.failuresToShow) return (p.danger, 'Sync failing');
    if (status == 'Off') return (p.muted, 'Local only');
    if (status.startsWith('Serving')) return (p.positive, 'Server active');
    if (status.toLowerCase().contains('fail') || status.toLowerCase().contains('error')) {
      return (p.danger, status);
    }
    return (p.positive, status);
  }

  static List<MiniApp> _resolvePinned(List<String> ids, List<Space> spaces) {
    final byId = <String, MiniApp>{
      for (final a in miniApps) 'app:${a.id}': a,
      for (final s in customSpaceApps(spaces)) s.id: s,
    };
    return [
      for (final id in ids) ?byId[id],
    ];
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
      builder: (context, controller) => StreamBuilder<List<Space>>(
        stream: context.db.watchSpaces(),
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
                      style: TextStyle(fontFamily: display, fontSize: 20, fontWeight: FontWeight.w500, letterSpacing: -0.4),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Pin spaces and mini-apps to the sidebar and drawer, or drag to reorder.',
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
                const Padding(
                  padding: EdgeInsets.only(left: 4, bottom: 6),
                  child: SectionLabel('Pinned'),
                ),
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
                          leading: Icon(
                            app.icon,
                            color: dark ? Color.lerp(app.color, Colors.white, 0.35)! : app.color,
                          ),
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
                const Padding(
                  padding: EdgeInsets.only(left: 4, bottom: 6),
                  child: SectionLabel('Available'),
                ),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final (i, (id, app)) in unpinnedItems.indexed) ...[
                        if (i > 0) Divider(height: 1, color: p.line),
                        ListTile(
                          leading: Icon(
                            app.icon,
                            color: dark ? Color.lerp(app.color, Colors.white, 0.35)! : app.color,
                          ),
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
