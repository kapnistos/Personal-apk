import 'package:flutter/material.dart';

import '../core/sheet.dart';
import '../core/theme.dart';

/// Shows a calm guide sheet listing Ember's desktop keyboard shortcuts.
Future<void> showShortcutsSheet(BuildContext context) => showSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => const _ShortcutsSheet(),
);

class _ShortcutGroup {
  const _ShortcutGroup(this.title, this.items);
  final String title;
  final List<(String, String)> items;
}

const _groups = [
  _ShortcutGroup('Navigation', [
    ('Search & quick calculator', 'Ctrl+K'),
    ('Switch tabs', 'Ctrl+1–5'),
    ('Close sheet or page', 'Esc'),
    ('Keyboard shortcuts', 'Ctrl+/'),
  ]),
  _ShortcutGroup('Quick capture', [
    ('New task', 'Ctrl+Shift+T'),
    ('New note', 'Ctrl+Shift+N'),
    ('Add expense', 'Ctrl+Shift+E'),
  ]),
];

class _ShortcutsSheet extends StatelessWidget {
  const _ShortcutsSheet();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = Palette.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Keyboard shortcuts', style: theme.textTheme.titleLarge),
              for (final group in _groups) ...[
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.only(left: 2, bottom: 8),
                  child: Text(
                    group.title,
                    style: TextStyle(color: p.muted, fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
                Container(
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: p.line),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < group.items.length; i++) ...[
                        if (i > 0) Divider(height: 1, thickness: 1, color: p.line),
                        _ShortcutRow(label: group.items[i].$1, keys: group.items[i].$2),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ShortcutRow extends StatelessWidget {
  const _ShortcutRow({required this.label, required this.keys});
  final String label;
  final String keys;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: TextStyle(color: p.ink, fontSize: 14.5)),
          ),
          const SizedBox(width: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: p.raised,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: p.line),
            ),
            child: Text(
              keys,
              style: TextStyle(color: p.muted, fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
