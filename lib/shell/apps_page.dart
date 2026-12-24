import 'package:flutter/material.dart';

import '../apps/registry.dart';
import '../apps/spaces/spaces_grid.dart';
import '../apps/todo/todo_page.dart' show isTodayTask;
import '../core/db/database.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/watch_builder.dart';
import '../core/widgets.dart';
import 'home_page.dart' show groupApps, orderedApps;
import 'settings_page.dart';
import 'search_page.dart';
import 'shell.dart' show aboveBar;
import 'today_model.dart' show watchOpenTodos;

const _viewKey = 'apps.view';

/// What Ember made and the owner's spaces as a grid of cards, and behind the second tab every built-in app.
class AppsPage extends StatelessWidget {
  const AppsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    final settings = context.settings;
    final all = settings.raw(_viewKey) == 'apps';
    return Scaffold(
      appBar: HubBar(
        title: const Text('Apps & Spaces'),
        actions: [
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsPage())),
          ),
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
            maxWidth: 960,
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
                if (!all) const SpacesGrid() else const _Launcher(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Every built-in app as an icon with its name, in groups, like the app drawer of a phone.
class _Launcher extends StatelessWidget {
  const _Launcher();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      // Names stay whole: four in a row on a phone, fewer with large text, more on a wide window.
      final cell = 80 * MediaQuery.textScalerOf(context).scale(10) / 10;
      final perRow = (box.maxWidth / cell).floor().clamp(2, box.maxWidth < 600 ? 4 : 8);
      final w = box.maxWidth / perRow;
      return WatchBuilder<List<Todo>>(
        watch: () => watchOpenTodos(context.db),
        builder: (context, snap) {
          final now = DateTime.now();
          final due = (snap.data ?? const <Todo>[]).where((t) => isTodayTask(t, now: now)).length;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, (title, apps)) in groupApps(orderedApps(context.settings, miniApps)).indexed) ...[
                GroupLabel(title, padding: EdgeInsets.fromLTRB(4, i == 0 ? 4 : 18, 4, 4)),
                Wrap(
                  children: [
                    for (final app in apps)
                      SizedBox(
                        width: w,
                        child: AppCircle(
                          icon: app.icon,
                          color: app.color,
                          label: app.title,
                          size: 60,
                          dimmed: !app.available,
                          badge: app.id == 'todo' ? due : 0,
                          onTap: () => app.open(context),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          );
        },
      );
    },
  );
}
