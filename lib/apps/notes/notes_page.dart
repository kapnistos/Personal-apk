import 'dart:async';

import 'package:flutter/material.dart';
import '../../shell/shell.dart' show aboveBar;
import 'package:flutter/services.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../ai/ask_agent.dart';
import '../claude/claude_bridge.dart';

/// Soft card colours for notes, light and dark. Index 0 is the normal card.
const noteColors = <(Color, Color)>[
  (Color(0x00000000), Color(0x00000000)),
  (Color(0xFFFBEFD0), Color(0xFF3A3220)),
  (Color(0xFFE2F0E4), Color(0xFF22332A)),
  (Color(0xFFDDEBF7), Color(0xFF1F2C3A)),
  (Color(0xFFF6E0DA), Color(0xFF3A2622)),
  (Color(0xFFE9E2F5), Color(0xFF2C2638)),
];

/// The colour circle for each note colour (none, amber, green, blue, red, violet).
const _noteDots = <Color>[
  Color(0x00000000),
  Color(0xFFCF9418),
  Color(0xFF2E9E6A),
  Color(0xFF3A78C9),
  Color(0xFFD0533F),
  Color(0xFF7B61D1),
];

/// A note's colour as a flat circle colour, or null for none. Cards and the editor stay neutral.
Color? noteColor(BuildContext context, int i) {
  if (i <= 0 || i >= _noteDots.length) return null;
  return _noteDots[i];
}

/// A line like "- [ ] milk" or "- [x] milk".
final _checkLine = RegExp(r'^(\s*)[-*] \[( |x|X)\] ?(.*)$');

/// Ticked and total checklist items in a note body.
(int, int) checklistCount(String body) {
  var done = 0, total = 0;
  for (final l in body.split('\n')) {
    final m = _checkLine.firstMatch(l);
    if (m == null) continue;
    total++;
    if (m[2]!.toLowerCase() == 'x') done++;
  }
  return (done, total);
}

/// Flips the checklist item on [line] of [body].
String toggleChecklistLine(String body, int line) {
  final lines = body.split('\n');
  final m = _checkLine.firstMatch(lines[line]);
  if (m == null) return body;
  final ticked = m[2]!.toLowerCase() == 'x';
  lines[line] = '${m[1]}- [${ticked ? ' ' : 'x'}] ${m[3]}';
  return lines.join('\n');
}

/// How the notes list is ordered. Pinned notes always come first.
enum NoteSort { edited, created, title }

const noteSortLabels = {NoteSort.edited: 'Last edited', NoteSort.created: 'Date created', NoteSort.title: 'Title'};

List<Note> sortNotes(List<Note> notes, NoteSort sort) {
  final out = List.of(notes);
  String name(Note n) => (n.title.trim().isEmpty ? n.body.trim() : n.title.trim()).toLowerCase();
  out.sort(
    (a, b) => switch (sort) {
      NoteSort.edited => b.updatedAt.compareTo(a.updatedAt),
      NoteSort.created => b.createdAt.compareTo(a.createdAt),
      NoteSort.title => name(a).compareTo(name(b)),
    },
  );
  return out;
}

class NotesPage extends StatefulWidget {
  const NotesPage({super.key, this.title});

  /// Replaces the plain "Notes" title, as Lists does with its To-do and Notes switch.
  final Widget? title;

  @override
  State<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<NotesPage> {
  String _query = '';
  // Made once, and again only when the search changes. Not in didChangeDependencies: that runs on every settings
  // write (this page reads its sort and view from settings), which would query the notes again each time.
  late Stream<List<Note>> _stream = context.db.watchNotes(query: _query);
  final _search = TextEditingController();
  NoteSort? _sort;
  bool? _list;

  NoteSort get sort => _sort ?? NoteSort.values.asNameMap()[context.settings.raw('notes.sort')] ?? NoteSort.edited;
  bool get listView => _list ?? context.settings.raw('notes.view') == 'list';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _setQuery(String q) => setState(() {
    _query = q;
    _stream = context.db.watchNotes(query: q);
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: HubBar(
        title: widget.title ?? const Text('Notes'),
        actions: [
          const AskAgentButton(label: 'Summarise', prompt: AgentPrompts.summariseNotes),
          IconButton(
            tooltip: listView ? 'Show as grid' : 'Show as list',
            icon: Icon(listView ? Icons.grid_view_rounded : Icons.view_agenda_outlined),
            onPressed: () {
              final v = !listView;
              setState(() => _list = v);
              context.settings.setRaw('notes.view', v ? 'list' : 'grid', quiet: true);
            },
          ),
          PopupMenuButton<NoteSort>(
            tooltip: 'Sort',
            icon: const Icon(Icons.sort_rounded),
            onSelected: (v) {
              setState(() => _sort = v);
              context.settings.setRaw('notes.sort', v.name, quiet: true);
            },
            itemBuilder: (_) => [
              for (final v in NoteSort.values)
                CheckedPopupMenuItem(value: v, checked: v == sort, child: Text(noteSortLabels[v]!)),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: aboveBar(Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FloatingActionButton.small(
            heroTag: 'checklist',
            tooltip: 'New checklist',
            onPressed: () => openNote(context, startWith: '- [ ] '),
            child: const Icon(Icons.checklist_rounded),
          ),
          const SizedBox(height: 10),
          FloatingActionButton(
            heroTag: 'note',
            tooltip: 'New note',
            onPressed: () => openNote(context),
            child: const Icon(Icons.edit_rounded),
          ),
        ],
      )),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: ContentWidth(
              maxWidth: 960,
              child: TextField(
                controller: _search,
                onChanged: _setQuery,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Search notes',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear',
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            _search.clear();
                            _setQuery('');
                          },
                        ),
                ),
              ),
            ),
          ),
          Expanded(
            child: StreamBuilder<List<Note>>(
              stream: _stream,
              builder: (context, snap) {
                if (!snap.hasData) return const SizedBox.shrink();
                final notes = sortNotes(snap.data!, sort);
                if (notes.isEmpty) {
                  return _query.isEmpty
                      ? const EmptyState(
                          icon: Icons.sticky_note_2_outlined,
                          title: 'No notes yet',
                          message: 'Tap the pencil to write a note, or the list button for a checklist.',
                        )
                      : const EmptyState(
                          icon: Icons.search_off_rounded,
                          title: 'Nothing found',
                          message: 'No note matches that search.',
                        );
                }
                final pinned = notes.where((n) => n.pinned).toList();
                final others = notes.where((n) => !n.pinned).toList();
                return LayoutBuilder(
                  builder: (context, c) {
                    final cols = listView ? 1 : (c.maxWidth.clamp(0, 960) / 290).floor().clamp(2, 3);
                    // As a list, every note is its own row, built only when it scrolls into view. The grid keeps
                    // its columns in one piece so they stay balanced.
                    Widget notesOf(List<Note> list) => cols == 1
                        ? SliverList.builder(
                            itemCount: list.length,
                            itemBuilder: (context, i) => ContentWidth(
                              maxWidth: 960,
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: NoteCard(note: list[i]),
                              ),
                            ),
                          )
                        : SliverToBoxAdapter(
                            child: ContentWidth(
                              maxWidth: 960,
                              child: _Masonry(columns: cols, notes: list),
                            ),
                          );
                    Widget label(Widget child) => SliverToBoxAdapter(child: ContentWidth(maxWidth: 960, child: child));
                    return CustomScrollView(
                      slivers: [
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 140),
                          sliver: SliverMainAxisGroup(
                            slivers: [
                              if (_query.isNotEmpty)
                                label(_GroupLabel('${notes.length} ${notes.length == 1 ? 'note' : 'notes'} found')),
                              if (pinned.isNotEmpty) ...[
                                label(_GroupLabel('Pinned', count: pinned.length)),
                                notesOf(pinned),
                                if (others.isNotEmpty) label(_GroupLabel('Others', count: others.length)),
                              ],
                              notesOf(others),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupLabel extends StatelessWidget {
  const _GroupLabel(this.text, {this.count});
  final String text;

  /// Shown after the label in the quieter style To-do uses for its groups.
  final int? count;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 8),
      child: Row(
        children: [
          SectionLabel(text),
          if (count != null) ...[
            const SizedBox(width: 6),
            Text('$count', style: TextStyle(fontSize: 13, color: Palette.of(context).muted)),
          ],
        ],
      ),
    ),
  );
}

/// Cards in columns of different heights, filled left to right by shortest column.
class _Masonry extends StatelessWidget {
  const _Masonry({required this.columns, required this.notes});
  final int columns;
  final List<Note> notes;

  static double _estimate(Note n) {
    final lines = n.body.trim().isEmpty ? 0 : n.body.trim().split('\n').length.clamp(1, 8);
    return 70.0 + lines * 20;
  }

  @override
  Widget build(BuildContext context) {
    final cols = List.generate(columns, (_) => <Note>[]);
    final heights = List.filled(columns, 0.0);
    for (final n in notes) {
      var i = 0;
      for (var c = 1; c < columns; c++) {
        if (heights[c] < heights[i]) i = c;
      }
      cols[i].add(n);
      heights[i] += _estimate(n);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var c = 0; c < columns; c++) ...[
          if (c > 0) const SizedBox(width: 10),
          Expanded(
            child: Column(
              children: [
                for (final n in cols[c])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: NoteCard(note: n),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class NoteCard extends StatelessWidget {
  const NoteCard({super.key, required this.note});
  final Note note;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final title = note.title.trim();
    final lines = [
      for (final (i, l) in note.body.split('\n').indexed)
        if (l.trim().isNotEmpty) (i, l),
    ].take(8).toList();
    final (done, total) = checklistCount(note.body);
    // Cards stay neutral; a note's colour shows as a small circle.
    return Press(
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => openNote(context, note: note),
          onLongPress: () => showNoteActions(context, note),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title.isNotEmpty || note.pinned)
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title.isEmpty ? 'Untitled' : title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (note.pinned) const Icon(Icons.push_pin_rounded, size: 15, color: TileColors.notes),
                    ],
                  ),
                if (lines.isNotEmpty) const SizedBox(height: 4),
                for (final (i, l) in lines) _PreviewLine(line: l, index: i, note: note),
                const SizedBox(height: 6),
                Row(
                  children: [
                    if (note.color > 0) ...[
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(color: noteColor(context, note.color), shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Text(relativeTime(note.updatedAt), style: TextStyle(color: p.muted, fontSize: 12.5)),
                    ),
                    if (total > 0)
                      Text(
                        '$done/$total',
                        style: TextStyle(color: p.muted, fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PreviewLine extends StatelessWidget {
  const _PreviewLine({required this.line, required this.index, required this.note});
  final String line;

  /// The line's position in the note body, so repeated items tick the right one.
  final int index;
  final Note note;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final m = _checkLine.firstMatch(line);
    final style = TextStyle(color: p.muted, height: 1.35, fontSize: 13.5);
    if (m == null) {
      return Text(line.trim(), maxLines: 2, overflow: TextOverflow.ellipsis, style: style);
    }
    final ticked = m[2]!.toLowerCase() == 'x';
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        context.db.saveNote(id: note.id, title: note.title, body: toggleChecklistLine(note.body, index));
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Row(
          children: [
            Icon(
              ticked ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
              size: 17,
              color: ticked ? TileColors.notes : p.muted,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                m[3]!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style.copyWith(decoration: ticked ? TextDecoration.lineThrough : null),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Long-press actions on a note card: pin, colour, copy or delete.
Future<void> showNoteActions(BuildContext context, Note note) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.maybeOf(context);
  HapticFeedback.selectionClick();
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (context) {
      final p = Palette.of(context);
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (var i = 0; i < noteColors.length; i++)
                      GestureDetector(
                        onTap: () => Navigator.pop(context, 'color$i'),
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: noteColor(context, i) ?? p.raised,
                            border: Border.all(color: note.color == i ? p.ink : Colors.transparent, width: 2),
                          ),
                          child: note.color == i
                              ? Icon(Icons.check_rounded, size: 16, color: i == 0 ? p.ink : Colors.white)
                              : null,
                        ),
                      ),
                  ],
                ),
              ),
              Press(
                child: ListTile(
                  leading: Icon(note.pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded, color: p.muted),
                  title: Text(note.pinned ? 'Unpin' : 'Pin to the top'),
                  onTap: () => Navigator.pop(context, 'pin'),
                ),
              ),
              Press(
                child: ListTile(
                  leading: Icon(Icons.copy_rounded, color: p.muted),
                  title: const Text('Copy text'),
                  onTap: () => Navigator.pop(context, 'copy'),
                ),
              ),
              Press(
                child: ListTile(
                  leading: Icon(Icons.delete_outline_rounded, color: p.danger),
                  title: Text('Delete', style: TextStyle(color: p.danger)),
                  onTap: () => Navigator.pop(context, 'delete'),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
  if (action == null) return;
  if (action.startsWith('color')) {
    await db.setNoteColor(note.id, int.parse(action.substring(5)));
  } else if (action == 'pin') {
    await db.setNotePinned(note.id, !note.pinned);
  } else if (action == 'copy') {
    final text = [note.title.trim(), note.body.trim()].where((s) => s.isNotEmpty).join('\n\n');
    await Clipboard.setData(ClipboardData(text: text));
    messenger?.showSnackBar(const SnackBar(content: Text('Copied')));
  } else if (action == 'delete') {
    await db.deleteNote(note.id);
    messenger
      ?..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Note deleted'),
          action: SnackBarAction(label: 'Undo', onPressed: () => db.restoreNote(note)),
        ),
      );
  }
}

void openNote(BuildContext context, {Note? note, String startWith = ''}) {
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => NoteEditor(note: note, startWith: startWith),
    ),
  );
}

class NoteEditor extends StatefulWidget {
  const NoteEditor({super.key, this.note, this.startWith = ''});
  final Note? note;
  final String startWith;

  @override
  State<NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<NoteEditor> with WidgetsBindingObserver {
  late final _title = TextEditingController(text: widget.note?.title ?? '');
  late final _body = TextEditingController(text: widget.note?.body ?? widget.startWith);
  late int? _id = widget.note?.id;
  late bool _pinned = widget.note?.pinned ?? false;
  late int _color = widget.note?.color ?? 0;
  late final AppDatabase _db;
  Timer? _debounce;
  bool _dirty = false;
  bool _deleted = false;
  String _lastBody = '';

  /// The words as they are in the database, so moving the cursor or opening a note to read it does not count
  /// as an edit (which would move it to the top as "edited just now").
  late String _savedTitle = _title.text;
  late String _savedBody = widget.note == null ? '' : _body.text;

  @override
  void initState() {
    super.initState();
    _lastBody = _body.text;
    _title.addListener(_changed);
    _body.addListener(_bodyChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The phone can close a backgrounded app at any time: save what was just typed right away.
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _debounce?.cancel();
      _save();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _db = context.db;
  }

  /// Pressing Enter on a list line starts the next item; on an empty item it ends the list.
  void _bodyChanged() {
    final text = _body.text;
    final sel = _body.selection;
    if (text.length == _lastBody.length + 1 && sel.isCollapsed && sel.start > 0 && text[sel.start - 1] == '\n') {
      final before = text.substring(0, sel.start - 1);
      final prevLine = before.substring(before.lastIndexOf('\n') + 1);
      final check = _checkLine.firstMatch(prevLine);
      final bullet = RegExp(r'^(\s*)([-*•]) (.*)$').firstMatch(prevLine);
      String? prefix;
      var emptyItem = false;
      if (check != null) {
        prefix = '${check[1]}- [ ] ';
        emptyItem = check[3]!.trim().isEmpty;
      } else if (bullet != null) {
        prefix = '${bullet[1]}${bullet[2]} ';
        emptyItem = bullet[3]!.trim().isEmpty;
      }
      if (prefix != null) {
        if (emptyItem) {
          // Remove the empty item and the new line.
          final start = before.length - prevLine.length;
          final next = text.substring(0, start) + text.substring(sel.start);
          _lastBody = next;
          _body.value = TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: start),
          );
        } else {
          final next = text.substring(0, sel.start) + prefix + text.substring(sel.start);
          _lastBody = next;
          _body.value = TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: sel.start + prefix.length),
          );
        }
        _changed();
        return;
      }
    }
    _lastBody = text;
    _changed();
  }

  /// The words the page was last drawn with, so a tap that only moves the cursor doesn't redraw it.
  late String _shownTitle = _title.text;
  late String _shownBody = _body.text;

  void _changed() {
    // Controllers also report cursor and selection moves; only a change in the words needs a save.
    if (_title.text != _savedTitle || _body.text != _savedBody) {
      _dirty = true;
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 600), _save);
    }
    // Redraw (word and checklist counts) only when the words changed. Every tap in a note moves the cursor, and
    // redrawing the whole page for each one made long notes feel slow.
    if (_title.text == _shownTitle && _body.text == _shownBody) return;
    _shownTitle = _title.text;
    _shownBody = _body.text;
    setState(() {});
  }

  Future<void>? _saving;

  /// Saves run one after another, so a save on close can't insert the note a second time
  /// while the first insert is still running.
  Future<void> _save() {
    if (!_dirty || _deleted) return _saving ?? Future.value();
    _dirty = false;
    final title = _title.text;
    final body = _body.text;
    final pinned = _pinned;
    final color = _color;
    final previous = _saving;
    return _saving = () async {
      await previous;
      if (_deleted) return;
      if (_id == null && title.trim().isEmpty && (body.trim().isEmpty || body == widget.startWith)) return;
      if (_id != null && title == _savedTitle && body == _savedBody) return;
      _id = await _db.saveNote(id: _id, title: title, body: body);
      _savedTitle = title;
      _savedBody = body;
      if (pinned) await _db.setNotePinned(_id!, true);
      if (color != 0) await _db.setNoteColor(_id!, color);
    }();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    _save();
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _togglePin() async {
    setState(() => _pinned = !_pinned);
    _dirty = true;
    await _save();
    if (_id != null) await _db.setNotePinned(_id!, _pinned);
  }

  Future<void> _setColor(int c) async {
    setState(() => _color = c);
    _dirty = true;
    await _save();
    if (_id != null) await _db.setNoteColor(_id!, c);
  }

  /// Turns the current line into a checklist or bullet item, or back to text.
  void _toggleLinePrefix(String prefix) {
    final text = _body.text;
    final at = _body.selection.isValid ? _body.selection.start : text.length;
    final lineStart = text.lastIndexOf('\n', at - 1 < 0 ? 0 : at - 1) + 1;
    final lineEnd = text.indexOf('\n', at) < 0 ? text.length : text.indexOf('\n', at);
    final line = text.substring(lineStart, lineEnd);
    final stripped = line.replaceFirst(RegExp(r'^\s*([-*•] \[( |x|X)\] |[-*•] )'), '');
    final next = line.startsWith(prefix) ? stripped : prefix + stripped;
    final updated = text.substring(0, lineStart) + next + text.substring(lineEnd);
    _lastBody = updated;
    _body.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: lineStart + next.length),
    );
    _changed();
  }

  void _insert(String s) {
    final text = _body.text;
    final at = _body.selection.isValid ? _body.selection.start : text.length;
    final updated = text.substring(0, at) + s + text.substring(_body.selection.isValid ? _body.selection.end : at);
    _lastBody = updated;
    _body.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: at + s.length),
    );
    _changed();
  }

  Future<void> _delete() async {
    _debounce?.cancel();
    _deleted = true;
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    // A save still running would otherwise bring the note back after it is deleted.
    await _saving;
    final id = _id;
    if (id != null) {
      final snapshot = Note(
        id: id,
        title: _title.text,
        body: _body.text,
        pinned: _pinned,
        color: _color,
        createdAt: widget.note?.createdAt ?? DateTime.now(),
        updatedAt: DateTime.now(),
      );
      await _db.deleteNote(id);
      messenger
        ..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text('Note deleted'),
            action: SnackBarAction(label: 'Undo', onPressed: () => _db.restoreNote(snapshot)),
          ),
        );
    }
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final plain = InputDecoration(
      filled: false,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      contentPadding: EdgeInsets.zero,
      hintStyle: TextStyle(color: p.muted),
    );
    final words = RegExp(r'\S+').allMatches(_body.text).length;
    final (done, total) = checklistCount(_body.text);
    return Scaffold(
      appBar: HubBar(
        actions: [
          IconButton(
            tooltip: _pinned ? 'Unpin' : 'Pin',
            icon: Icon(
              _pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
              color: _pinned ? TileColors.notes : null,
            ),
            onPressed: _togglePin,
          ),
          IconButton(
            tooltip: 'Ask Claude about this note',
            icon: const Icon(Icons.chat_bubble_outline_rounded),
            onPressed: () => ClaudeBridge.ask(context, 'Help me with this note.\n\n# ${_title.text}\n\n${_body.text}'),
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'delete') _delete();
              if (v == 'copy') {
                await Clipboard.setData(ClipboardData(text: '${_title.text}\n\n${_body.text}'.trim()));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
                }
              }
              if (v == 'untick') {
                _lastBody = _body.text.replaceAll(RegExp(r'\[(x|X)\]'), '[ ]');
                _body.text = _lastBody;
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'copy', child: Text('Copy text')),
              if (total > 0) const PopupMenuItem(value: 'untick', child: Text('Untick all items')),
              PopupMenuItem(
                value: 'delete',
                child: Row(
                  children: [
                    Icon(Icons.delete_outline_rounded, color: p.danger),
                    const SizedBox(width: 12),
                    Text('Delete', style: TextStyle(color: p.danger)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ContentWidth(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 48),
                children: [
                  TextField(
                    controller: _title,
                    autofocus: widget.note == null && widget.startWith.isEmpty,
                    textCapitalization: TextCapitalization.sentences,
                    style: Theme.of(context).textTheme.headlineSmall,
                    decoration: plain.copyWith(hintText: 'Title'),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 4),
                    child: Text(
                      [
                        if (widget.note != null) 'Edited ${relativeTime(widget.note!.updatedAt)}',
                        '$words ${words == 1 ? 'word' : 'words'}',
                        if (total > 0) '$done of $total done',
                      ].join(' · '),
                      style: TextStyle(color: p.muted, fontSize: 13),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _body,
                    autofocus: widget.startWith.isNotEmpty,
                    maxLines: null,
                    minLines: 12,
                    keyboardType: TextInputType.multiline,
                    textCapitalization: TextCapitalization.sentences,
                    style: const TextStyle(fontSize: 16, height: 1.5),
                    decoration: plain.copyWith(hintText: 'Start writing'),
                  ),
                ],
              ),
            ),
          ),
          Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: p.line)),
            ),
            padding: EdgeInsets.fromLTRB(8, 4, 8, 4 + MediaQuery.paddingOf(context).bottom),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Checklist item',
                  icon: const Icon(Icons.check_box_outlined),
                  onPressed: () => _toggleLinePrefix('- [ ] '),
                ),
                IconButton(
                  tooltip: 'Bullet',
                  icon: const Icon(Icons.format_list_bulleted_rounded),
                  onPressed: () => _toggleLinePrefix('- '),
                ),
                IconButton(
                  tooltip: 'Insert date and time',
                  icon: const Icon(Icons.schedule_rounded),
                  onPressed: () {
                    final now = DateTime.now();
                    _insert(
                      '${friendlyDay(now)} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')} ',
                    );
                  },
                ),
                // On narrow phones the colours scroll instead of spilling off the edge.
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    reverse: true,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < noteColors.length; i++)
                          Semantics(
                            button: true,
                            selected: _color == i,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => _setColor(i),
                              child: SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                  child: Container(
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      color: noteColor(context, i) ?? p.raised,
                                      shape: BoxShape.circle,
                                      border: Border.all(color: _color == i ? p.ink : Colors.transparent, width: 2),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
