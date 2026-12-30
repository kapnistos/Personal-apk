import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'press.dart';
import 'settings.dart';
import 'theme.dart';

/// Preference keys for the Astryx/Muse-inspired navigation shell.
const pinnedNavKey = 'shell.pinnedMenu';
const sidebarCollapsedKey = 'shell.sidebarCollapsed';

/// Starting pinned items shown in the sidebar and mobile drawer until the owner changes them.
const defaultPinnedMenu = <String>['app:weather', 'app:clock', 'app:mail', 'app:spaces'];

/// Ordered ids (`app:<id>` or `space:<id>`) pinned to the navigation menu.
/// An empty saved value means the owner deliberately unpinned everything.
List<String> pinnedMenuIds(AppSettings s) {
  final raw = s.raw(pinnedNavKey);
  if (raw == null) return defaultPinnedMenu;
  if (raw.trim().isEmpty) return const [];
  final out = <String>[];
  for (final id in raw.split(',')) {
    final trimmed = id.trim();
    if (trimmed.isNotEmpty && !out.contains(trimmed)) out.add(trimmed);
  }
  return out;
}

Future<void> setPinnedMenuIds(AppSettings s, List<String> ids) => s.setRaw(pinnedNavKey, ids.join(','));

bool isSidebarCollapsed(AppSettings s) => s.raw(sidebarCollapsedKey) == 'true';

Future<void> setSidebarCollapsed(AppSettings s, bool collapsed) =>
    s.setRaw(sidebarCollapsedKey, collapsed ? 'true' : 'false');

/// Astryx-style uppercase tracked section header (`NavHeadingMenu` pattern) with an optional inline action.
class AstryxNavSection extends StatelessWidget {
  const AstryxNavSection({super.key, required this.title, this.actionLabel, this.onAction, this.collapsed = false});

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Divider(height: 1, color: p.line),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.7, color: p.muted),
            ),
          ),
          if (actionLabel != null && onAction != null)
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: onAction,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Text(
                  actionLabel!,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: p.accentText),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Astryx `ListItem` navigation row: 10px rounded surface, quiet raised fill + accent bar when selected,
/// and a centered tooltip icon button when the sidebar is collapsed.
class AstryxNavItem extends StatelessWidget {
  const AstryxNavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.selectedIcon,
    this.iconColor,
    this.selected = false,
    this.collapsed = false,
    this.trailing,
    this.onLongPress,
  });

  final IconData icon;
  final IconData? selectedIcon;
  final Color? iconColor;
  final String label;
  final VoidCallback onTap;
  final bool selected;
  final bool collapsed;
  final String? trailing;

  /// Optional; a chat row uses it for pin, rename, export and delete.
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final activeIcon = selected ? (selectedIcon ?? icon) : icon;
    final resolvedIconColor = selected ? (iconColor ?? p.ink) : (iconColor ?? p.muted);

    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Tooltip(
          message: label,
          child: Press(
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  HapticFeedback.selectionClick();
                  onTap();
                },
                child: Container(
                  height: 48,
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Ink(
                    decoration: BoxDecoration(
                      color: selected ? p.fill : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Center(child: Icon(activeIcon, size: 22, color: resolvedIconColor)),
                  ),
                ),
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
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            onLongPress: onLongPress,
            // The pill is 44 high; the taps just above and below it count too.
            child: Container(
              height: 48,
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Ink(
                decoration: BoxDecoration(
                  color: selected ? p.fill : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Icon(activeIcon, size: 20, color: resolvedIconColor),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                          color: selected ? p.ink : p.muted,
                        ),
                      ),
                    ),
                    if (trailing != null)
                      Text(
                        trailing!,
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: p.muted),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact Astryx-style status badge (border + dot + quiet label), used for sync status in the nav footer.
class AstryxStatusPill extends StatelessWidget {
  const AstryxStatusPill({super.key, required this.label, required this.dotColor, this.onTap, this.collapsed = false});

  final String label;
  final Color dotColor;
  final VoidCallback? onTap;
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dot = Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
    );

    if (collapsed) {
      return Tooltip(
        message: label,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: p.surface,
              shape: BoxShape.circle,
              border: Border.all(color: p.line),
            ),
            alignment: Alignment.center,
            child: dot,
          ),
        ),
      );
    }

    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: p.line),
        ),
        child: Row(
          children: [
            dot,
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: p.muted),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
