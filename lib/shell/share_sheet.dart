import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';

import '../apps/shopping/shopping_model.dart';
import '../apps/spaces/my_spaces.dart' show mySpaceIcon;
import '../core/db/database.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/share/shared_text.dart';
import '../core/sheet.dart';
import '../core/snack.dart';

/// Opens "Save to Ember as…" for something shared from another app, and says where it went.
Future<void> showSaveShared(BuildContext context, AppDatabase db, AppSettings settings, SharedText shared) async {
  final spaces = await db.allSpaces().get();
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final saved = await showSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => SaveSharedSheet(db: db, settings: settings, shared: shared, spaces: spaces),
  );
  if (saved != null) messenger?.showOnly(SnackBar(persist: false, content: Text(saved)));
}

/// The sheet: the title to keep (editable), the link, and where to save it. Closes with a short message saying
/// where it went, or with nothing when swiped away.
class SaveSharedSheet extends StatefulWidget {
  const SaveSharedSheet({
    super.key,
    required this.db,
    required this.settings,
    required this.shared,
    this.spaces = const [],
  });

  final AppDatabase db;
  final AppSettings settings;
  final SharedText shared;
  final List<Space> spaces;

  @override
  State<SaveSharedSheet> createState() => _SaveSharedSheetState();
}

class _SaveSharedSheetState extends State<SaveSharedSheet> {
  late final _title = TextEditingController(text: widget.shared.title);
  bool _pickingSpace = false;
  bool _saving = false;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  SharedText get _s => widget.shared;

  /// What was typed, or something that still says what it is when the title was cleared.
  String get _name {
    final t = _title.text.trim();
    if (t.isNotEmpty) return t;
    return _s.isLink ? titleFromLink(_s.url) : 'Shared text';
  }

  Future<void> _save(Future<void> Function(String name) write, String message) async {
    if (_saving) return;
    setState(() => _saving = true);
    await write(_name);
    if (mounted) Navigator.pop(context, message);
  }

  void _note() => _save((name) => widget.db.saveNote(title: name, body: _s.details), 'Saved to Notes');

  void _task() => _save((name) => widget.db.addTodo(name, details: _s.details), 'Saved to To-do');

  void _shopping() => _save(
    (name) => widget.db.addShoppingItem(
      name,
      category: categorize(name),
      store: suggestStore(name, cheapestMap(widget.settings), rememberedStores(widget.settings)),
    ),
    'Added to Shopping',
  );

  void _space(Space space) => _save(
    (name) => widget.db.saveSpaceItem(
      SpaceItemsCompanion.insert(
        spaceId: space.id,
        kind: _s.isLink ? 'link' : 'note',
        title: Value(name),
        body: Value(_s.body),
        url: Value(_s.url),
      ),
    ),
    'Saved to ${space.name}',
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    Widget option(IconData icon, String label, VoidCallback onTap, {String? hint, bool more = false}) => Press(
      enabled: !_saving,
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon),
        title: Text(label),
        subtitle: hint == null ? null : Text(hint),
        trailing: more ? const Icon(Icons.chevron_right_rounded) : null,
        enabled: !_saving,
        onTap: onTap,
      ),
    );

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 12 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(_pickingSpace ? 'Save to which space?' : 'Save to Ember as…', style: theme.textTheme.titleLarge),
              const SizedBox(height: 12),
              TextField(
                controller: _title,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Title'),
              ),
              if (_s.isLink) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(Icons.link_rounded, size: 18, color: theme.colorScheme.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_s.url, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted),
                    ),
                  ],
                ),
              ],
              if (_s.body.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(_s.body, maxLines: 2, overflow: TextOverflow.ellipsis, style: muted),
              ],
              const SizedBox(height: 8),
              if (!_pickingSpace) ...[
                option(Icons.notes_rounded, 'Note', _note),
                option(Icons.check_circle_outline_rounded, 'Task', _task),
                if (widget.spaces.isNotEmpty)
                  option(
                    Icons.folder_outlined,
                    'Space item',
                    () => setState(() => _pickingSpace = true),
                    hint: _s.isLink ? 'Saved as a link' : 'Saved as a note',
                    more: true,
                  ),
                option(Icons.shopping_basket_outlined, 'Shopping item', _shopping),
              ] else ...[
                for (final s in widget.spaces) option(mySpaceIcon(s.icon), s.name, () => _space(s)),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _saving ? null : () => setState(() => _pickingSpace = false),
                    child: const Text('Back'),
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
