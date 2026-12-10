import 'package:flutter/material.dart';

import '../apps/made/made_page.dart';
import '../apps/registry.dart';
import '../apps/spaces/my_spaces.dart';
import '../apps/spaces/space_page.dart';
import '../core/db/database.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/watch_builder.dart';
import '../core/widgets.dart';
import 'me_page.dart';
import 'search_page.dart';

/// Muse-style Apps & Spaces launcher (all Ember mini-apps and spaces in clean monochrome cards).
class AppsPage extends StatelessWidget {
  const AppsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tileFill = dark ? const Color(0xFF23272D) : const Color(0xFFE8EAEE);
    final bottom = MediaQuery.paddingOf(context).bottom;
    final apps = miniApps;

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

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 62,
        automaticallyImplyLeading: false,
        title: const Text('Apps & Spaces'),
        actions: [
          IconButton(
            tooltip: 'Search',
            icon: const Icon(Icons.search_rounded),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SearchPage())),
          ),
          IconButton(
            tooltip: 'Me & settings',
            icon: const Icon(Icons.person_outline_rounded),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MePage())),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 6, 16, 28 + bottom),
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
                              'Search everything',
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
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text(
                    'Apps',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.muted),
                  ),
                ),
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
                MadeAppsBuilder(
                  builder: (context, made) {
                    final canMake = context.settings.aiEnabled;
                    if (made.isEmpty && !canMake) return const SizedBox.shrink();
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 22),
                        Padding(
                          padding: const EdgeInsets.only(left: 4, bottom: 8),
                          child: Text(
                            'Made for you',
                            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.muted),
                          ),
                        ),
                        Material(
                          color: p.raised,
                          borderRadius: BorderRadius.circular(22),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final (i, a) in made.indexed) ...[
                                if (i > 0) div,
                                rowTile(
                                  icon: a.icon,
                                  title: a.title,
                                  subtitle: a.subtitle,
                                  onTap: () => a.open(context),
                                ),
                              ],
                              if (canMake) ...[
                                if (made.isNotEmpty) div,
                                rowTile(
                                  icon: Icons.add_rounded,
                                  title: 'New app',
                                  subtitle: 'Describe it and Ember builds it',
                                  onTap: () => newMadeApp(context),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 22),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text(
                    'Spaces',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.muted),
                  ),
                ),
                WatchBuilder<List<Space>>(
                  watch: context.db.watchSpaces,
                  builder: (context, snap) {
                    final spaces = (snap.data ?? const <Space>[]).where(spaceShown).toList();
                    return Material(
                      color: p.raised,
                      borderRadius: BorderRadius.circular(22),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final s in spaces) ...[
                            rowTile(
                              icon: mySpaceIcon(s.icon),
                              title: s.name,
                              subtitle: builtInSpaces.contains(s.name) ? 'Built-in space' : 'Your space',
                              onTap: () =>
                                  Navigator.of(context)
                                      .push(MaterialPageRoute(builder: (_) => SpacePage(spaceId: s.id))),
                            ),
                            div,
                          ],
                          rowTile(
                            icon: Icons.add_rounded,
                            title: 'New space',
                            subtitle: 'Group notes, plans, dates and links',
                            onTap: () => editSpace(context),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
