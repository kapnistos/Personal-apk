import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../shell/shell.dart' show aboveBar;

import 'package:flutter/services.dart';

import '../../core/db/database.dart';
import '../../core/fold.dart';
import '../../core/format.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../ai/ai_access_page.dart';

import 'package:hub/core/snack.dart';

import '../todo/task_note.dart';
import 'note_find.dart';
import 'note_stats.dart';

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

const _colorNames = ['No colour', 'Amber', 'Green', 'Blue', 'Red', 'Violet'];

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

/// Flips the item [text] on [line] of a note as it is in the database now. The card that was tapped can be behind: a
/// second quick tap, or a sync, must not write back the words it was drawn with.
Future<void> tickNoteLine(AppDatabase db, int id, int line, String text) => db.transaction(() async {
  final now = await (db.select(db.notes)..where((n) => n.id.equals(id))).getSingleOrNull();
  if (now == null) return;
  final lines = now.body.split('\n');
  final at = line < lines.length && lines[line] == text ? line : lines.indexOf(text);
  if (at < 0) return;
  await db.saveNote(id: id, title: now.title, body: toggleChecklistLine(now.body, at));
});

/// Where a cursor at [at] in [old] belongs in [next]: next to the same words, also when lines above it changed.
int movedCursor(String old, String next, int at) {
  final most = math.min(old.length, next.length);
  var start = 0;
  while (start < most && old.codeUnitAt(start) == next.codeUnitAt(start)) {
    start++;
  }
  if (at <= start) return at;
  var end = 0;
  while (end < most - start && old.codeUnitAt(old.length - 1 - end) == next.codeUnitAt(next.length - 1 - end)) {
    end++;
  }
  return math.max(start, next.length - math.min(end, old.length - at));
}

/// Unticks every checklist item. A "[x]" elsewhere in the text is left alone.
String untickAll(String body) => [
  for (final l in body.split('\n'))
    if (_checkLine.firstMatch(l) case final m? when m[2]!.toLowerCase() == 'x') '${m[1]}- [ ] ${m[3]}' else l,
].join('\n');

/// The line numbers of the checklist items in [body], top to bottom.
List<int> checklistLines(String body) => [
  for (final (i, l) in body.split('\n').indexed)
    if (_checkLine.hasMatch(l)) i,
];

/// Moves checklist item [from] to position [to], both counted among the checklist items only. The items trade
/// places among the lines they already sit on, so headings and other text stay where they are.
String moveChecklistItem(String body, int from, int to) {
  final lines = body.split('\n');
  final slots = checklistLines(body);
  if (from == to || from < 0 || to < 0 || from >= slots.length || to >= slots.length) return body;
  final items = [for (final i in slots) lines[i]];
  items.insert(to, items.removeAt(from));
  for (var k = 0; k < slots.length; k++) {
    lines[slots[k]] = items[k];
  }
  return lines.join('\n');
}

/// Adds an open item with [text] below the last checklist item, as deep as that one.
String addChecklistItem(String body, String text) {
  final slots = checklistLines(body);
  if (slots.isEmpty) return '${body.trimRight()}${body.trim().isEmpty ? '' : '\n'}- [ ] $text';
  final lines = body.split('\n');
  final last = lines[slots.last];
  final item = '${_checkLine.firstMatch(last)![1]}- [ ] $text';
  // An empty item waiting for its words gets them.
  if (_checkLine.firstMatch(last)![3]!.trim().isEmpty) {
    lines[slots.last] = item;
  } else {
    lines.insert(slots.last + 1, item);
  }
  return lines.join('\n');
}

final _linePrefix = RegExp(r'^\s*([-*•] \[( |x|X)\] ?|[-*•] )');

/// Gives every line from [start] to [end] in [text] the [prefix] ("- [ ] " or "- "), or takes it off when they all have
/// one of that kind. Empty lines between others are left alone.
({String text, int end}) toggleLines(String text, int start, int end, String prefix) {
  // At the very start the line starts there too. Looking back from 0 would find a new line that sits right after the
  // cursor, and the line would end before it starts.
  final from = start == 0 ? 0 : text.lastIndexOf('\n', start - 1) + 1;
  // A selection that ends right behind a new line does not reach into the next line.
  final last = end > start && text[end - 1] == '\n' ? end - 1 : end;
  final to = text.indexOf('\n', last) < 0 ? text.length : text.indexOf('\n', last);
  final lines = text.substring(from, to).split('\n');
  bool counts(String l) => lines.length == 1 || l.trim().isNotEmpty;
  bool has(String l) => prefix == '- ' ? _linePrefix.hasMatch(l) && !_checkLine.hasMatch(l) : _checkLine.hasMatch(l);
  final off = lines.where(counts).every(has);
  final next = [
    for (final l in lines)
      if (!counts(l)) l else '${off ? '' : prefix}${l.replaceFirst(_linePrefix, '')}',
  ].join('\n');
  return (text: text.replaceRange(from, to, next), end: from + next.length);
}

/// Moves ticked items below the unticked ones in each run of checklist lines, keeping their order otherwise.
String moveTickedToBottom(String body) {
  final lines = body.split('\n');
  bool ticked(String l) => _checkLine.firstMatch(l)![2]!.toLowerCase() == 'x';
  var i = 0;
  while (i < lines.length) {
    if (!_checkLine.hasMatch(lines[i])) {
      i++;
      continue;
    }
    var end = i;
    while (end < lines.length && _checkLine.hasMatch(lines[end])) {
      end++;
    }
    final run = lines.sublist(i, end);
    lines.replaceRange(i, end, [...run.where((l) => !ticked(l)), ...run.where(ticked)]);
    i = end;
  }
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

/// The words of a note as Search compares them ([foldText]): title on the first line, then the body.
String foldNote(Note n) => foldText('${n.title.replaceAll('\n', ' ')}\n${n.body}');

/// Where [words] are in a [folded] note: null when one of them is nowhere, otherwise the body line that has most of
/// them, or 0 when they are in the title.
int? findInNote(String folded, List<String> words) {
  if (!words.every(folded.contains)) return null;
  var best = 0, most = 0;
  for (final (i, l) in folded.split('\n').indexed) {
    final n = words.where(l.contains).length;
    // The first line is the title, so body line 0 is number 1.
    if (n > most) (best, most) = (math.max(0, i - 1), n);
  }
  return best;
}

class NotesPage extends StatefulWidget {
  const NotesPage({super.key, this.title, this.archived = false});

  /// Replaces the plain "Notes" title, as Lists does with its To-do and Notes switch.
  final Widget? title;

  /// The Archive page: only notes put away, no new-note buttons.
  final bool archived;

  @override
  State<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<NotesPage> {
  final _search = TextEditingController();
  NoteSort? _sort;
  bool? _list;

  /// Folding a long note takes a moment, so each version of a note is folded once and not on every letter.
  final _folded = <int, (String, String, String)>{};

  String _foldedNote(Note n) {
    final had = _folded[n.id];
    if (had != null && had.$1 == n.title && had.$2 == n.body) return had.$3;
    final text = foldNote(n);
    _folded[n.id] = (n.title, n.body, text);
    return text;
  }

  NoteSort get sort => _sort ?? NoteSort.values.asNameMap()[context.settings.raw('notes.sort')] ?? NoteSort.edited;
  bool get listView => _list ?? context.settings.raw('notes.view') == 'list';

  /// How many cards the grid holds; more join as the page scrolls towards its end. The columns fill from the top,
  /// so cards added below never move the ones above.
  static const _step = 40;
  int _room = _step;

  bool _more(ScrollMetrics m, int count) {
    if (_room < count && m.axis == Axis.vertical && m.extentAfter < 1500) {
      // The page is being laid out when this comes, so the cards join in the next frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _room += _step);
      });
    }
    return false;
  }

  /// The grid's cards as last built, so a write to one note, or a letter typed, redraws no other. Made anew each
  /// minute, since a card says how long ago it was edited.
  var _cards = <int, NoteCard>{};
  int _cardsAt = 0;

  Map<int, NoteCard> _cardsFor(Iterable<Note> notes, Map<int, int> foundAt) {
    final minute = DateTime.now().millisecondsSinceEpoch ~/ 60000;
    final was = minute == _cardsAt ? _cards : const <int, NoteCard>{};
    _cardsAt = minute;
    return _cards = {
      for (final n in notes)
        n.id: switch (was[n.id]) {
          final card? when card.note == n && card.foundAt == foundAt[n.id] => card,
          _ => NoteCard(note: n, foundAt: foundAt[n.id]),
        },
    };
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: HubBar(
        title: widget.title ?? Text(widget.archived ? 'Archive' : 'Notes'),
        actions: [
          if (!widget.archived)
            IconButton(
              tooltip: 'Archived notes',
              icon: const Icon(Icons.archive_outlined),
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotesPage(archived: true))),
            ),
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
      floatingActionButton: widget.archived
          ? null
          : aboveBar(
              Column(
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
              ),
            ),
      body: Column(
        children: [
          RepaintBoundary(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: ContentWidth(
                maxWidth: 960,
                child: TextField(
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: widget.archived ? 'Search archived notes' : 'Search notes',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _search,
                      builder: (context, val, _) => val.text.isEmpty
                          ? const SizedBox.shrink()
                          : IconButton(
                              tooltip: 'Clear',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: _search.clear,
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: RepaintBoundary(
              child: WatchBuilder<List<Note>>(
                watch: () => context.db.watchNotes(archived: widget.archived),
                builder: (context, snap) {
                  if (!snap.hasData) return const SizedBox.shrink();
                  final allNotes = snap.data!;
                  return ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _search,
                    builder: (context, searchVal, _) {
                      final q = foldText(searchVal.text.trim());
                      // Every word has to be there, in any order. Only signs, such as "€", are looked for as typed.
                      final split = foldWords(q);
                      final words = split.isEmpty ? [q] : split;
                      final at = <int, int>{
                        if (q.isNotEmpty)
                          for (final n in allNotes) n.id: ?findInNote(_foldedNote(n), words),
                      };
                      final filtered = q.isEmpty ? allNotes : allNotes.where((n) => at.containsKey(n.id)).toList();
                      final notes = sortNotes(filtered, sort);
                      if (notes.isEmpty) {
                        return q.isEmpty
                            ? widget.archived
                                  ? const EmptyState(
                                      icon: Icons.archive_outlined,
                                      title: 'No archived notes',
                                      message: 'Archive a note from its menu to put it away without deleting it.',
                                    )
                                  : const EmptyState(
                                      icon: Icons.sticky_note_2_outlined,
                                      title: 'No notes yet',
                                      message: 'Tap the pencil to write a note, or the list button for a checklist.',
                                    )
                            : const EmptyState(
                                icon: Icons.search_off_rounded,
                                title: 'Nothing found',
                                message: 'No note matches that search',
                              );
                      }
                      final pinned = notes.where((n) => n.pinned).toList();
                      final others = notes.where((n) => !n.pinned).toList();
                      return LayoutBuilder(
                        builder: (context, c) {
                          final cols = listView ? 1 : (c.maxWidth.clamp(0, 960) / 290).floor().clamp(2, 3);
                          // As a list, every note is its own row, built only when it scrolls into view. The grid keeps
                          // its columns in one piece so they stay balanced, and grows on the way down.
                          final cards = cols == 1
                              ? const <int, NoteCard>{}
                              : _cardsFor(pinned.followedBy(others).take(_room), at);
                          Widget notesOf(List<Note> list) => cols == 1
                              ? SliverList.builder(
                                  itemCount: list.length,
                                  itemBuilder: (context, i) => ContentWidth(
                                    maxWidth: 960,
                                    child: Padding(
                                      padding: const EdgeInsets.only(bottom: 10),
                                      child: NoteCard(note: list[i], foundAt: at[list[i].id]),
                                    ),
                                  ),
                                )
                              : SliverToBoxAdapter(
                                  child: ContentWidth(
                                    maxWidth: 960,
                                    child: Masonry(
                                      columns: cols,
                                      gap: 10,
                                      // Results change with every letter.
                                      still: q.isNotEmpty,
                                      children: [
                                        for (final n in list)
                                          if (cards[n.id] case final card?)
                                            RepaintBoundary(key: ValueKey(n.id), child: card),
                                      ],
                                    ),
                                  ),
                                );
                          Widget label(Widget child) =>
                              SliverToBoxAdapter(child: ContentWidth(maxWidth: 960, child: child));
                          final page = CustomScrollView(
                            primary: true,
                            slivers: [
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(16, 4, 16, 140),
                                sliver: SliverMainAxisGroup(
                                  slivers: [
                                    if (q.isNotEmpty)
                                      label(
                                        _GroupLabel('${notes.length} ${notes.length == 1 ? 'note' : 'notes'} found'),
                                      ),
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
                          if (cols == 1) return page;
                          return NotificationListener<ScrollMetricsNotification>(
                            onNotification: (n) => _more(n.metrics, notes.length),
                            child: NotificationListener<ScrollUpdateNotification>(
                              onNotification: (n) => _more(n.metrics, notes.length),
                              child: page,
                            ),
                          );
                        },
                      );
                    },
                  );
                },
              ),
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

class NoteCard extends StatefulWidget {
  const NoteCard({super.key, required this.note, this.foundAt});
  final Note note;

  /// The body line a search found. Further down than the card shows, the card starts there instead of at the top.
  final int? foundAt;

  @override
  State<NoteCard> createState() => _NoteCardState();
}

class _NoteCardState extends State<NoteCard> {
  /// Read from the body once per version of the note: a save in the editor redraws every card behind it.
  late List<(int, String)> _lines;
  late (int, int) _checks;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(NoteCard old) {
    super.didUpdateWidget(old);
    if (old.note.body != widget.note.body || old.foundAt != widget.foundAt) _read();
  }

  void _read() {
    const most = 8;
    final all = [
      for (final (i, l) in widget.note.body.split('\n').indexed)
        if (l.trim().isNotEmpty) (i, l),
    ];
    final found = widget.foundAt == null ? -1 : all.indexWhere((l) => l.$1 == widget.foundAt);
    _lines = all.skip(found < most ? 0 : found).take(most).toList();
    _checks = checklistCount(widget.note.body);
  }

  @override
  Widget build(BuildContext context) {
    final note = widget.note;
    final p = Palette.of(context);
    final title = note.title.trim();
    final lines = _lines;
    final (done, total) = _checks;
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
        tickNoteLine(context.db, note.id, index, line);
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

/// Long-press actions on a note card: pin, colour, copy, archive or delete.
Future<void> showNoteActions(BuildContext context, Note note) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.maybeOf(context);
  HapticFeedback.selectionClick();
  final action = await showSheet<String>(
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
                      Semantics(
                        button: true,
                        selected: note.color == i,
                        label: _colorNames[i],
                        child: GestureDetector(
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
                                ? Icon(
                                    Icons.check_rounded,
                                    size: 16,
                                    color: i == 0 ? p.ink : textOn(noteColor(context, i)!),
                                  )
                                : null,
                          ),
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
                  leading: Icon(Icons.check_circle_outline_rounded, color: p.muted),
                  title: const Text('Make it a task'),
                  onTap: () => Navigator.pop(context, 'task'),
                ),
              ),
              Press(
                child: ListTile(
                  leading: Icon(note.archived ? Icons.unarchive_outlined : Icons.archive_outlined, color: p.muted),
                  title: Text(note.archived ? 'Unarchive' : 'Archive'),
                  onTap: () => Navigator.pop(context, 'archive'),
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
    messenger?.showOnly(const SnackBar(persist: false, content: Text('Copied')));
  } else if (action == 'task') {
    await noteToTask(db, messenger, note.id);
  } else if (action == 'archive') {
    await db.setNoteArchived(note.id, !note.archived);
    showArchivedSnack(messenger, db, note.id, archived: !note.archived);
  } else if (action == 'delete') {
    await db.deleteNote(note.id);
    messenger
      ?..removeCurrentSnackBar()
      ..showOnly(
        SnackBar(
          persist: false,
          content: const Text('Note deleted'),
          action: SnackBarAction(label: 'Undo', onPressed: () => db.restoreNote(note)),
        ),
      );
  }
}

/// "Note archived" or "Note moved back to Notes", with Undo.
void showArchivedSnack(ScaffoldMessengerState? messenger, AppDatabase db, int id, {required bool archived}) {
  messenger
    ?..removeCurrentSnackBar()
    ..showOnly(
      SnackBar(
        persist: false,
        content: Text(archived ? 'Note archived' : 'Note moved back to Notes'),
        action: SnackBarAction(label: 'Undo', onPressed: () => db.setNoteArchived(id, !archived)),
      ),
    );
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
  late final _body = NoteText(text: widget.note?.body ?? widget.startWith);
  late int? _id = widget.note?.id;
  late bool _pinned = widget.note?.pinned ?? false;
  late int _color = widget.note?.color ?? 0;
  late bool _archived = widget.note?.archived ?? false;
  // Not final: didChangeDependencies runs again whenever something the page reads changes (the screen's safe
  // area when the phone turns, say), and setting a final field twice throws.
  late AppDatabase _db;
  Timer? _debounce;

  /// Saves at the latest this long after the first unsaved letter, also while typing goes on.
  Timer? _atLatest;
  bool _dirty = false;
  bool _deleted = false;
  String _lastBody = '';

  /// Shows the checklist items as rows that can be ticked and dragged, instead of the raw text.
  bool _checklistView = false;

  /// The words as they are in the database, so moving the cursor or opening a note to read it does not count
  /// as an edit (which would move it to the top as "edited just now").
  late String _savedTitle = _title.text;
  late String _savedBody = widget.note == null ? '' : _body.text;

  @override
  void initState() {
    super.initState();
    _lastBody = _shownBody = _body.text;
    _shownTitle = _title.text;
    _title.addListener(_changed);
    _body.addListener(_bodyChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The phone can close a backgrounded app at any time: save what was just typed right away.
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      // Not on inactive: that also comes when a notification panel is pulled down over someone typing.
      if (state == AppLifecycleState.paused) _addItem();
      _debounce?.cancel();
      _save();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _db = context.db;
    _watchRow();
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
      // Enter right before the words of an item puts a new item above it: those words are not an empty item.
      if (text.substring(sel.start).split('\n').first.trim().isNotEmpty) emptyItem = false;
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

  /// The words the page was last drawn with, so a tap that only moves the cursor doesn't redraw it. Set in
  /// initState: a lazy start would take the words of the first change, so that change (Untick all right after
  /// opening, say) never redrew the page.
  late String _shownTitle;
  late String _shownBody;

  /// Word and checklist counts under the title.
  late final _stats = ValueNotifier(computeNoteStats(_title.text, _body.text));
  Timer? _countSoon;
  late DateTime? _editedAt = widget.note?.updatedAt;

  /// From this length on, counting on every letter is slow enough to feel on a phone.
  static const _longNote = 4000;

  void _count() {
    _countSoon?.cancel();
    final old = _stats.value;
    final now = _stats.value = computeNoteStats(_title.text, _body.text);
    // The buttons for ticking come and go with the first item.
    if ((old.checksTotal > 0) != (now.checksTotal > 0) || (old.checksDone > 0) != (now.checksDone > 0)) {
      setState(() {});
    }
  }

  void _changed() {
    // Words that came in from another device are not typing.
    if (_loading) return;
    // Controllers also report cursor and selection moves; only a change in the words needs a save.
    if (_title.text != _savedTitle || _body.text != _savedBody) {
      _dirty = true;
      _debounce?.cancel();
      // Someone who types on without a pause gets a save every few seconds too, so a crash or an empty battery never
      // takes more than that.
      _debounce = Timer(const Duration(milliseconds: 600), _save);
      _atLatest ??= Timer(const Duration(seconds: 4), _save);
    }
    // Count again only when the words changed: every tap in a note moves the cursor. Only the line with the counts is
    // drawn again, as redrawing the whole page for each letter made long notes feel slow.
    if (_title.text == _shownTitle && _body.text == _shownBody) return;
    _shownTitle = _title.text;
    _shownBody = _body.text;
    if (_checklistView) {
      setState(() {});
      _count();
    } else if (_shownBody.length < _longNote) {
      _count();
    } else {
      _countSoon?.cancel();
      _countSoon = Timer(const Duration(milliseconds: 400), _count);
    }
  }

  Future<void>? _saving;

  /// Saves asked for and not finished. While there are any, the words on screen are ahead of the database.
  int _queued = 0;

  /// Saves run one after another, so a save on close can't insert the note a second time
  /// while the first insert is still running.
  Future<void> _save() {
    _atLatest?.cancel();
    _atLatest = null;
    if (!_dirty || _deleted) return _saving ?? Future.value();
    _dirty = false;
    _queued++;
    final title = _title.text;
    final body = _body.text;
    final pinned = _pinned;
    final color = _color;
    final previous = _saving;
    return _saving = () async {
      try {
        // Whatever went wrong before this one is no reason to leave these words out.
        await previous?.catchError((_) {});
        if (_deleted) return;
        if (_id == null && title.trim().isEmpty && (body.trim().isEmpty || body == widget.startWith)) return;
        if (_id != null && title == _savedTitle && body == _savedBody) return;
        await _store(title, body, pinned: pinned, color: color);
      } finally {
        _queued--;
      }
      if (!mounted) return;
      _watchRow();
      // A change from another device that came in during the save was passed over.
      await _look();
    }();
  }

  Future<void> _store(String title, String body, {required bool pinned, required int color}) async {
    for (var tries = 1; ; tries++) {
      try {
        await _write(title, body, pinned: pinned, color: color);
        return;
      } catch (e) {
        // One failed save must not stop the next ones: the words are still here and are tried again.
        debugPrint('Note: $e');
      }
      if (mounted) {
        _dirty = true;
        _debounce?.cancel();
        _debounce = Timer(const Duration(seconds: 5), _save);
        ScaffoldMessenger.of(context).showOnly(
          const SnackBar(persist: false, content: Text('Could not save this note. Trying again in a moment.')),
        );
        return;
      }
      // The page is closed, so nothing else will try: keep at it here for a while.
      if (tries > 5) return;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  /// Set while the page takes over words from the database.
  bool _loading = false;
  StreamSubscription<Note?>? _row;
  int? _watched;

  Future<Note?> _read(int id) => (_db.select(_db.notes)..where((n) => n.id.equals(id))).getSingleOrNull();

  /// Writes the note. When it was changed elsewhere since this page last read it, that version becomes a note of its
  /// own; when it was deleted elsewhere, what is typed here comes back as a new note.
  Future<void> _write(String title, String body, {required bool pinned, required int color}) async {
    var kept = false;
    final id = await _db.transaction(() async {
      final now = _id == null ? null : await _read(_id!);
      if (now != null &&
          (now.title != _savedTitle || now.body != _savedBody) &&
          (now.title != title || now.body != body)) {
        await _db.saveNote(title: now.title.isEmpty ? 'Other version' : '${now.title} (other version)', body: now.body);
        kept = true;
      }
      final id = await _db.saveNote(id: now?.id, title: title, body: body);
      // Only a new row needs these. Writing them with every save would undo a change made to them on another device.
      if (now == null) {
        if (pinned) await _db.setNotePinned(id, true);
        if (color != 0) await _db.setNoteColor(id, color);
        if (_archived) await _db.setNoteArchived(id, true);
      }
      return id;
    });
    _id = id;
    if (_mineBody == null) {
      _before = _savedBody.split('\n').toSet();
      _beforeTitle = _savedTitle;
    }
    _savedTitle = _mineTitle = title;
    _savedBody = _mineBody = body;
    if (_editedAt != null) _editedAt = DateTime.now();
    if (kept && mounted) {
      ScaffoldMessenger.of(context).showOnly(
        const SnackBar(
          persist: false,
          content: Text('This note was also changed on another device. That version is now a note of its own.'),
        ),
      );
    }
  }

  void _watchRow() {
    final id = _id;
    if (id == null || id == _watched) return;
    _watched = id;
    _row?.cancel();
    _row = (_db.select(_db.notes)..where((n) => n.id.equals(id))).watchSingleOrNull().listen((_) => _look());
  }

  /// Shows a change made on another device, unless something is being typed here: then the save sorts it out.
  Future<void> _look() async {
    final id = _id;
    if (id == null || _queued > 0 || _dirty || _deleted) return;
    final now = await _read(id);
    if (!mounted || now == null || id != _id || _queued > 0 || _dirty || _deleted) return;
    if (!_marking && (now.pinned != _pinned || now.color != _color || now.archived != _archived)) {
      setState(() {
        _pinned = now.pinned;
        _color = now.color;
        _archived = now.archived;
      });
    }
    if (now.title == _savedTitle && now.body == _savedBody) return;
    _offerMine(now);
    _savedTitle = now.title;
    _savedBody = now.body;
    TextEditingValue moved(TextEditingController c, String text) => TextEditingValue(
      text: text,
      selection: c.selection.isValid
          ? TextSelection.collapsed(offset: movedCursor(c.text, text, c.selection.extentOffset))
          : const TextSelection.collapsed(offset: -1),
    );
    _loading = true;
    _lastBody = now.body;
    if (_title.text != now.title) _title.value = moved(_title, now.title);
    if (_body.text != now.body) _body.value = moved(_body, now.body);
    _loading = false;
    _changed();
  }

  /// The words this page saved last, and what the note held before they were typed.
  String? _mineTitle, _mineBody;
  Set<String> _before = const {};
  String _beforeTitle = '';

  /// Words typed here that another device replaced, until the owner says what to do with them. Not a message that goes
  /// away by itself: they are nowhere else.
  (String, String)? _replaced;

  /// Whether something typed here is missing from [now]. The newest edit wins when the same note changes on two
  /// devices, and the other device may never have seen what was typed here.
  bool _lostIn(Note now) {
    final title = _mineTitle, body = _mineBody;
    if (title == null || body == null) return false;
    if (title.trim().isNotEmpty && title != now.title && title != _beforeTitle) return true;
    final theirs = now.body.split('\n').toSet();
    return body.split('\n').any((l) => l.trim().isNotEmpty && !theirs.contains(l) && !_before.contains(l));
  }

  void _offerMine(Note now) {
    if (_lostIn(now)) {
      // Asked before and not answered yet: those words are kept, so that this question has only one answer.
      if (_replaced != null) unawaited(_keepReplaced());
      setState(() => _replaced = (_mineTitle!, _mineBody!));
    }
    _mineTitle = _mineBody = null;
  }

  static Future<void> _keep(AppDatabase db, (String, String) words) async {
    final (title, body) = words;
    try {
      await db.saveNote(title: title.trim().isEmpty ? 'My version' : '$title (my version)', body: body);
    } catch (e) {
      debugPrint('Note: $e');
    }
  }

  Future<void> _keepReplaced() {
    final words = _replaced;
    if (words == null) return Future.value();
    _replaced = null;
    return _keep(_db, words);
  }

  /// The page is closing: a question nobody answered means keep, and a change that came in just now, too late to be
  /// asked about, is looked at once more.
  Future<void> _keepOnClose() async {
    if (_deleted) return;
    await _keepReplaced();
    try {
      await _saving;
      final id = _id;
      if (id == null || _mineBody == null) return;
      final now = await _read(id);
      if (now != null && _lostIn(now)) await _keep(_db, (_mineTitle!, _mineBody!));
    } catch (e) {
      debugPrint('Note: $e');
    }
  }

  Widget _replacedNotice(Palette p) => ContentWidth(
    child: Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 4),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Another device changed this note and replaced what you typed here.'),
          Wrap(
            alignment: WrapAlignment.end,
            children: [
              TextButton(onPressed: () => setState(() => _replaced = null), child: const Text('Use theirs')),
              TextButton(
                onPressed: () {
                  _keepReplaced();
                  setState(() {});
                },
                child: const Text('Keep mine too'),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _row?.cancel();
    _debounce?.cancel();
    _countSoon?.cancel();
    _title.removeListener(_changed);
    _body.removeListener(_bodyChanged);
    if (_newItem.text.trim().isNotEmpty) {
      _addItem();
      _dirty = true;
    }
    _save();
    unawaited(_keepOnClose());
    _newItem.dispose();
    _newItemFocus.dispose();
    _stats.dispose();
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  /// Set while a pin or colour chosen here is on its way to the database, which still has the old one.
  bool _marking = false;

  Future<void> _togglePin() {
    final pinned = !_pinned;
    setState(() => _pinned = pinned);
    return _mark((id) => _db.setNotePinned(id, pinned));
  }

  Future<void> _setColor(int c) {
    setState(() => _color = c);
    return _mark((id) => _db.setNoteColor(id, c));
  }

  Future<void> _mark(Future<void> Function(int id) write) async {
    _marking = true;
    try {
      _dirty = true;
      await _save();
      if (_id case final id?) await write(id);
    } finally {
      _marking = false;
    }
  }

  /// Turns the current line, or every selected one, into checklist or bullet items, or back to text.
  void _toggleLinePrefix(String prefix) {
    final sel = _body.selection;
    final len = _body.text.length;
    final next = toggleLines(_body.text, sel.isValid ? sel.start : len, sel.isValid ? sel.end : len, prefix);
    _lastBody = next.text;
    _body.value = TextEditingValue(
      text: next.text,
      selection: TextSelection.collapsed(offset: next.end),
    );
  }

  final _newItem = TextEditingController();
  final _newItemFocus = FocusNode();

  /// Adds what is in the box below the checklist. Also called when the box goes away, so words left in it are kept.
  void _addItem() {
    final text = _newItem.text.trim();
    _newItem.clear();
    if (text.isNotEmpty) _setBody(addChecklistItem(_body.text, text));
  }

  /// A change to many items at once, with a way back as long as nothing else was typed.
  void _bulk(String next, String message) {
    final before = _body.text;
    if (next == before) return;
    _setBody(next);
    showUndo(context, message, () {
      if (mounted && _body.text == next) _setBody(before);
    });
  }

  /// Replaces the whole body, as the checklist view and the menu do. The cursor goes to the end.
  void _setBody(String next) {
    if (next == _body.text) return;
    _lastBody = next;
    _body.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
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

  /// Whether something is being looked for in this note. Offered from the length on where scrolling for it is work.
  bool _finding = false;
  static const _findFrom = 600;
  final _bodyField = GlobalKey();

  void _startFinding() => setState(() {
    // The places are marked in the text, which the checklist view does not show.
    _addItem();
    _checklistView = false;
    _finding = true;
  });

  void _stopFinding() {
    final found = _body.matches;
    // The cursor waits where the search ended.
    if (found.isNotEmpty) _body.selection = TextSelection.collapsed(offset: found[_body.current].start);
    _body.find('');
    setState(() => _finding = false);
  }

  void _showFound() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || _body.matches.isEmpty) return;
    final field = _bodyField.currentState;
    if (field is! TextSelectionGestureDetectorBuilderDelegate) return;
    final text = (field as TextSelectionGestureDetectorBuilderDelegate).editableTextKey.currentState?.renderEditable;
    if (text == null) return;
    final at = text.getLocalRectForCaret(TextPosition(offset: _body.matches[_body.current].start));
    text.showOnScreen(
      rect: at.inflate(60),
      duration: Motion.reduced(context) ? Duration.zero : Motion.swap,
      curve: Motion.out,
    );
  });

  Future<void> _copyNote() async {
    final text = [_title.text.trim(), _body.text.trim()].where((s) => s.isNotEmpty).join('\n\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showOnly(const SnackBar(persist: false, content: Text('Note copied')));
  }

  Future<void> _delete() async {
    _debounce?.cancel();
    // Undo has to bring this back too.
    _addItem();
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
        archived: _archived,
        createdAt: widget.note?.createdAt ?? DateTime.now(),
        updatedAt: DateTime.now(),
      );
      await _db.deleteNote(id);
      messenger
        ..removeCurrentSnackBar()
        ..showOnly(
          SnackBar(
            persist: false,
            content: const Text('Note deleted'),
            action: SnackBarAction(label: 'Undo', onPressed: () => _db.restoreNote(snapshot)),
          ),
        );
    }
    // Someone who went back meanwhile is on another page already, which has to stay.
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) navigator.pop();
  }

  /// Saves what was typed, then puts the note away (or back) and closes it.
  Future<void> _toggleArchived() async {
    _debounce?.cancel();
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    // A new note gets its id from this save, and the words typed last are kept.
    await _save();
    final id = _id;
    if (id != null) {
      await _db.setNoteArchived(id, !_archived);
      showArchivedSnack(messenger, _db, id, archived: !_archived);
    }
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) navigator.pop();
  }

  /// The box for a new item. It stays in view under the list, also when the list is long or the keyboard is open.
  Widget _addBox(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
      child: Row(
        children: [
          Icon(Icons.add_rounded, size: 22, color: p.muted),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _newItem,
              focusNode: _newItemFocus,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              style: const TextStyle(fontSize: 16, height: 1.35),
              decoration: InputDecoration(
                hintText: 'Add an item',
                hintStyle: TextStyle(color: p.muted),
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onSubmitted: (_) {
                _addItem();
                // Ready for the next one.
                _newItemFocus.requestFocus();
              },
            ),
          ),
        ],
      ),
    );
  }

  /// The note's checklist items as rows: tap one to tick it, drag its handle to move it. The body text is
  /// rewritten on each change, so switching back to text shows the new order.
  Widget _checklist(BuildContext context, List<Widget> head) {
    final p = Palette.of(context);
    final lines = _body.text.split('\n');
    final slots = checklistLines(_body.text);
    final others = lines.length - slots.length - lines.where((l) => l.trim().isEmpty).length;
    // Keys follow the words, so a row keeps its place in the animation after a drop. Repeated items are counted.
    final seen = <String, int>{};
    final keys = [for (final i in slots) '${lines[i]}#${seen[lines[i]] = (seen[lines[i]] ?? 0) + 1}'];
    return ReorderableListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 4, 8, 48),
      buildDefaultDragHandles: false,
      header: Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...head,
            if (others > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Other lines stay where they are. Switch to text to edit them.',
                  style: TextStyle(color: p.muted, fontSize: 13),
                ),
              ),
          ],
        ),
      ),
      proxyDecorator: (child, _, _) => Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: p.line),
          borderRadius: BorderRadius.circular(8),
        ),
        child: child,
      ),
      // The new position already allows for the dragged row having left its old place.
      onReorderItem: (from, to) {
        HapticFeedback.selectionClick();
        _setBody(moveChecklistItem(_body.text, from, to));
      },
      itemCount: slots.length,
      itemBuilder: (context, k) {
        final line = lines[slots[k]];
        final m = _checkLine.firstMatch(line)!;
        final ticked = m[2]!.toLowerCase() == 'x';
        return Row(
          key: ValueKey(keys[k]),
          children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  HapticFeedback.selectionClick();
                  _setBody(toggleChecklistLine(_body.text, slots[k]));
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        checked: ticked,
                        child: Icon(
                          ticked ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                          size: 22,
                          color: ticked ? TileColors.notes : p.muted,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          m[3]!,
                          style: TextStyle(
                            fontSize: 16,
                            height: 1.35,
                            color: ticked ? p.muted : p.ink,
                            decoration: ticked ? TextDecoration.lineThrough : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            ReorderableDragStartListener(
              index: k,
              child: Semantics(
                label: 'Drag to move',
                child: SizedBox(width: 44, height: 44, child: Icon(Icons.drag_indicator_rounded, color: p.muted)),
              ),
            ),
          ],
        );
      },
    );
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
    final done = _stats.value.checksDone;
    final total = _stats.value.checksTotal;
    final checklist = _checklistView && total > 0;
    final head = <Widget>[
      TextField(
        controller: _title,
        autofocus: widget.note == null && widget.startWith.isEmpty,
        textCapitalization: TextCapitalization.sentences,
        style: Theme.of(context).textTheme.headlineSmall,
        decoration: plain.copyWith(hintText: 'Title'),
      ),
      ValueListenableBuilder(
        valueListenable: _stats,
        builder: (context, stats, _) {
          final counts = formatNoteStats(stats);
          final meta = [
            if (_editedAt case final at?) 'Edited ${relativeTime(at)}',
            if (counts.isNotEmpty) counts,
          ].join(' · ');
          return Visibility(
            visible: meta.isNotEmpty,
            child: Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 4),
              child: Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.muted, fontSize: 13),
              ),
            ),
          );
        },
      ),
      const SizedBox(height: 12),
    ];
    return Scaffold(
      appBar: HubBar(
        actions: [
          if (total > 0)
            IconButton(
              tooltip: checklist ? 'Edit as text' : 'Tick and reorder items',
              icon: Icon(checklist ? Icons.notes_rounded : Icons.checklist_rtl_rounded),
              onPressed: () {
                FocusScope.of(context).unfocus();
                _addItem();
                _count();
                if (_finding) _stopFinding();
                setState(() => _checklistView = !checklist);
              },
            ),
          IconButton(tooltip: 'Copy note', icon: const Icon(Icons.copy_outlined), onPressed: _copyNote),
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
            onPressed: () =>
                handOver(context, 'notes', 'this note', 'Help me with this note.\n\n# ${_title.text}\n\n${_body.text}'),
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'find') _startFinding();
              if (v == 'delete') _delete();
              if (v == 'archive') _toggleArchived();
              if (v == 'copy') {
                await Clipboard.setData(ClipboardData(text: '${_title.text}\n\n${_body.text}'.trim()));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showOnly(const SnackBar(persist: false, content: Text('Copied')));
                }
              }
              if (v == 'untick') _bulk(untickAll(_body.text), 'All items unticked');
              if (v == 'ticked') _bulk(moveTickedToBottom(_body.text), 'Ticked items moved to the bottom');
            },
            itemBuilder: (_) => [
              if (_body.text.length >= _findFrom && !_finding)
                const PopupMenuItem(value: 'find', child: Text('Find in this note')),
              const PopupMenuItem(value: 'copy', child: Text('Copy text')),
              if (done > 0) const PopupMenuItem(value: 'ticked', child: Text('Move ticked items to the bottom')),
              if (total > 0) const PopupMenuItem(value: 'untick', child: Text('Untick all items')),
              PopupMenuItem(
                value: 'archive',
                child: Row(
                  children: [
                    Icon(_archived ? Icons.unarchive_outlined : Icons.archive_outlined, color: p.muted),
                    const SizedBox(width: 12),
                    Text(_archived ? 'Unarchive' : 'Archive'),
                  ],
                ),
              ),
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
          if (_replaced != null) _replacedNotice(p),
          if (_finding)
            CallbackShortcuts(
              bindings: {const SingleActivator(LogicalKeyboardKey.escape): _stopFinding},
              child: ContentWidth(
                child: NoteFindBar(text: _body, onShow: _showFound, onClose: _stopFinding),
              ),
            ),
          Expanded(
            child: ContentWidth(
              child: checklist
                  ? Column(
                      children: [
                        Expanded(child: _checklist(context, head)),
                        _addBox(context),
                      ],
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 48),
                      children: [
                        ...head,
                        TextField(
                          key: _bodyField,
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
                // These work on the line under the cursor, which the checklist view doesn't show.
                if (!checklist) ...[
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
                ],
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
                            label: _colorNames[i],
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
