import 'package:flutter/material.dart';

import '../apps/registry.dart';
import '../apps/spaces/spaces_grid.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import 'settings_page.dart';
import 'search_page.dart';
import 'shell.dart' show Shell, aboveBar;

const _viewKey = 'apps.view';

/// What Ember made and the owner's spaces as a grid of cards, and behind the second tab every built-in app.
class AppsPage extends StatelessWidget {
  const AppsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tileFill = dark ? const Color(0xFF23272D) : const Color(0xFFE8EAEE);
    final bottom = MediaQuery.paddingOf(context).bottom;
    final apps = miniApps;
    final settings = context.settings;
    final all = settings.raw(_viewKey) == 'apps';

    Widget rowTile({
      required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback onTap,
    }) => InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: tileFill, borderRadius: BorderRadius.circular(14)),
              alignment: Alignment.center,
              child: Icon(icon, size: 20, color: p.ink),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: p.ink),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, color: p.muted),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 18, color: p.muted.withValues(alpha: 0.7)),
          ],
        ),
      ),
    );

    final div = Divider(height: 1, indent: 66, endIndent: 14, color: p.line.withValues(alpha: dark ? 0.65 : 0.9));

    final canPop = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
    final hasMenu = !canPop && Shell.hasMenu(context);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 62,
        automaticallyImplyLeading: false,
        leading: canPop
            ? const BackButton()
            : hasMenu
            ? IconButton(
                tooltip: 'Menu',
                icon: const Icon(Icons.drag_handle_rounded),
                onPressed: () => Shell.openMenu(context),
              )
            : null,
        title: const Text('Apps & Spaces'),
        actions: [
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsPage())),
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: all
          ? null
          : aboveBar(
              FloatingActionButton(
                // Another tab has one too, and only one may fly along to a new page.
                heroTag: null,
                tooltip: 'New app or space',
                onPressed: () => addToSpaces(context),
                child: const Icon(Icons.add_rounded),
              ),
            ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 6, 16, (all ? 28 : 96) + bottom),
        children: [
          ContentWidth(
            maxWidth: 720,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Material(
                  color: p.raised,
                  borderRadius: BorderRadius.circular(999),
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SearchPage())),
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: p.line),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.search_rounded, size: 19, color: p.muted),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Search',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 15, color: p.muted),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                PillTabs<bool>(
                  options: const [(false, 'Spaces'), (true, 'Apps')],
                  value: all,
                  onChanged: (v) => settings.setRaw(_viewKey, v ? 'apps' : 'spaces'),
                ),
                const SizedBox(height: 14),
                if (!all)
                  const SpacesGrid()
                else
                  Material(
                    color: p.raised,
                    borderRadius: BorderRadius.circular(22),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < apps.length; i++) ...[
                          if (i > 0) div,
                          rowTile(
                            icon: apps[i].icon,
                            title: apps[i].title,
                            subtitle: apps[i].subtitle,
                            onTap: () => apps[i].open(context),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
