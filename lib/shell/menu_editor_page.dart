import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../apps/made/made_page.dart' show MadeAppsBuilder;
import '../core/db/database.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/watch_builder.dart';
import '../core/widgets.dart';
import 'menu_layout.dart';
import 'shell.dart';

enum MenuPlace { side, bar }

/// Opens the editor for the side menu and the bottom bar.
Future<void> openMenuEditor(BuildContext context, {MenuPlace initial = MenuPlace.side}) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => MenuEditorPage(initial: initial)));

/// Choose what the side menu lists and what the bottom bar holds, each on its own. Every change is saved at
/// once and read back from settings, so what you see is always what is stored.
class MenuEditorPage extends StatefulWidget {
  const MenuEditorPage({super.key, this.initial = MenuPlace.side});
  final MenuPlace initial;

  @override
  State<MenuEditorPage> createState() => _MenuEditorPageState();
}

class _MenuEditorPageState extends State<MenuEditorPage> {
  late MenuPlace _place = widget.initial;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: HubBar(title: const Text('Menu and bar')),
      body: MadeAppsBuilder(
        builder: (context, made) => WatchBuilder<List<Space>>(
          watch: context.db.watchSpaces,
          builder: (context, snap) {
            final s = context.settings;
            final choices = menuChoices(s, snap.data ?? const [], made: made);
            return ContentWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PillTabs<MenuPlace>(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    options: const [(MenuPlace.side, 'Side menu'), (MenuPlace.bar, 'Bottom bar')],
                    value: _place,
                    onChanged: (v) => setState(() => _place = v),
                  ),
                  Expanded(
                    child: _PlaceEditor(
                      key: ValueKey(_place),
                      place: _place,
                      choices: choices,
                      // Spaces load a moment later; until then a saved space is kept, not dropped.
                      loaded: snap.hasData,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PlaceEditor extends StatelessWidget {
  const _PlaceEditor({super.key, required this.place, required this.choices, required this.loaded});
  final MenuPlace place;
  final List<MenuChoice> choices;
  final bool loaded;

  bool get _bar => place == MenuPlace.bar;

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final p = Palette.of(context);
    final byId = {for (final c in choices) c.id: c};
    final saved = _bar ? barIds(s) : sideMenuIds(s);
    // Ids this build doesn't offer (an app from a newer version, a space still loading) are kept when saving.
    final shown = [
      for (final id in saved)
        if (byId[id] != null) id,
    ];
    final kept = [
      for (final id in saved)
        if (byId[id] == null && (!loaded || !id.startsWith('space:'))) id,
    ];
    final available = [
      for (final c in choices)
        if (!shown.contains(c.id)) c,
    ];
    final full = _bar && shown.length >= maxExtraTabs;

    Future<void> save(List<String> ids) =>
        _bar ? setBarIds(s, [...ids, ...kept]) : setSideMenuIds(s, [...ids, ...kept]);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 48),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
          child: Text(
            _bar
                ? 'Ember is always first. Up to $maxExtraTabs more fit on the bar. This does not change the side menu.'
                : 'Ember is always at the top. Add anything you like, in any order. This does not change the bar.',
            style: TextStyle(color: p.muted, height: 1.4),
          ),
        ),
        GroupLabel(_bar ? 'On the bar' : 'In the menu', padding: const EdgeInsets.fromLTRB(4, 4, 4, 8)),
        GroupCard(
          indent: 68,
          children: [
            ListTile(
              leading: RowIcon(tabSpec(ShellTab.home).icon),
              title: const Text('Ember'),
              trailing: Icon(Icons.lock_outline_rounded, size: 20, color: p.muted),
            ),
            if (shown.isNotEmpty)
              ReorderableListView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                onReorderItem: (from, to) {
                  HapticFeedback.selectionClick();
                  // onReorderItem already counts [to] with the moved item taken out.
                  final next = [...shown];
                  next.insert(to, next.removeAt(from));
                  save(next);
                },
                children: [
                  for (final (i, id) in shown.indexed)
                    Material(
                      key: ValueKey('on-$id'),
                      color: Colors.transparent,
                      child: ListTile(
                        leading: RowIcon(byId[id]!.icon),
                        title: Text(byId[id]!.title),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Remove ${byId[id]!.title}',
                              // The bar needs Ember and one more.
                              onPressed: _bar && shown.length == 1
                                  ? null
                                  : () {
                                      HapticFeedback.selectionClick();
                                      save([...shown]..remove(id));
                                    },
                              icon: Icon(Icons.remove_circle_outline_rounded, color: p.muted),
                            ),
                            ReorderableDragStartListener(
                              index: i,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(4, 8, 0, 8),
                                child: Icon(
                                  Icons.drag_handle_rounded,
                                  color: p.muted,
                                  semanticLabel: 'Drag to reorder',
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
        if (full)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
            child: Text(
              'The bar is full. Remove one to add another.',
              style: TextStyle(color: p.muted, fontSize: 13.5),
            ),
          ),
        if (_bar) _StartTab(shown: shown, byId: byId),
        if (available.isNotEmpty) ...[
          const GroupLabel('Add', padding: EdgeInsets.fromLTRB(4, 22, 4, 8)),
          GroupCard(
            indent: 68,
            children: [
              for (final c in available)
                Press(
                  enabled: !full,
                  child: ListTile(
                    enabled: !full,
                    leading: RowIcon(c.icon),
                    title: Text(c.title),
                    trailing: Icon(Icons.add_circle_outline_rounded, color: full ? p.muted : p.accent),
                    onTap: full
                        ? null
                        : () {
                            HapticFeedback.selectionClick();
                            save([...shown, c.id]);
                          },
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _StartTab extends StatelessWidget {
  const _StartTab({required this.shown, required this.byId});
  final List<String> shown;
  final Map<String, MenuChoice> byId;

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final start = tabSpec(startTab(s)).id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const GroupLabel('Open on start', padding: EdgeInsets.fromLTRB(4, 22, 4, 8)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final id in ['home', ...shown])
              ChoiceChip(
                label: Text(id == 'home' ? 'Ember' : byId[id]!.title),
                selected: start == id,
                onSelected: (_) {
                  HapticFeedback.selectionClick();
                  s.setRaw(startTabKey, id);
                },
              ),
          ],
        ),
      ],
    );
  }
}
