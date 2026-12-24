import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/db/database.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../ai/ai_chat_page.dart';
import 'research_files.dart';
import 'research_store.dart';

import 'package:hub/core/snack.dart';

const pdfCategories = ['Paper', 'Thesis', 'Standard', 'Datasheet', 'Manual', 'Slides', 'Report', 'Notes', 'Other'];

String guessPdfCategory(String fileName) {
  final n = fileName.toLowerCase();
  if (RegExp(r'thesis|dissertation').hasMatch(n)) return 'Thesis';
  if (RegExp(r'astm|iso[ _-]?\d|din[ _-]?\d|standard').hasMatch(n)) return 'Standard';
  if (RegExp(r'datasheet|data[ _-]sheet|tds').hasMatch(n)) return 'Datasheet';
  if (RegExp(r'manual|guide').hasMatch(n)) return 'Manual';
  if (RegExp(r'slides|presentation|\.pptx?$').hasMatch(n)) return 'Slides';
  if (RegExp(r'report').hasMatch(n)) return 'Report';
  return 'Paper';
}

/// Builds a prompt containing ONLY the user's Papers list (titles, authors, year,
/// status, notes, abstracts) — never raw test records or other research sections.
String buildPapersContextPrompt(List<ResearchItem> items, {String? question}) {
  final papers = items.where((r) => r.section == 'papers').toList();
  final buf = StringBuffer();
  const maxContextChars = 60000;

  for (var i = 0; i < papers.length; i++) {
    final p = papers[i];
    final m = researchFields(p);
    final lines = <String>[
      '[${i + 1}] ${p.title.isEmpty ? 'Untitled paper' : p.title}',
      if ('${m['authors'] ?? ''}'.trim().isNotEmpty) 'Authors: ${m['authors']}',
      if ('${m['year'] ?? ''}'.trim().isNotEmpty) 'Year: ${m['year']}',
      if ('${m['venue'] ?? ''}'.trim().isNotEmpty) 'Venue: ${m['venue']}',
      if ('${m['importance'] ?? ''}'.trim().isNotEmpty) 'Importance: ${m['importance']}',
      if ('${m['status'] ?? ''}'.trim().isNotEmpty) 'Status: ${m['status']}',
      if ('${m['tags'] ?? ''}'.trim().isNotEmpty) 'Tags: ${m['tags']}',
      if ('${m['notes'] ?? ''}'.trim().isNotEmpty) 'Notes: ${m['notes']}',
      if ('${m['abstract'] ?? ''}'.trim().isNotEmpty) 'Abstract / passages: ${m['abstract']}',
    ];
    final entry = '${lines.join('\n')}\n\n';
    final room = maxContextChars - buf.length;
    if (entry.length <= room) {
      buf.write(entry);
      continue;
    }
    // Say what is missing, or the answer would speak for papers it never saw.
    if (room > 500) buf.write('${entry.substring(0, room - 3)}...\n\n');
    final left = papers.length - i - (room > 500 ? 1 : 0);
    if (left > 0) buf.write('($left more ${left == 1 ? 'paper' : 'papers'} left out: the list is too long.)');
    break;
  }

  final q = (question ?? '').trim();
  final ask = q.isEmpty ? 'Summarise the main themes, methods, and reading gaps across my papers.' : q;
  final contextText = buf.isEmpty ? '(No papers saved yet.)' : buf.toString().trimRight();
  return '$ask\n\n'
      'Answer using only my Papers list below. Cite papers by their [number] and title, '
      'and say plainly if something is not covered in the list.\n\n'
      'PAPERS LIST:\n$contextText';
}

/// Prompts for a question and opens `AiChatPage` with ONLY the Papers list.
Future<void> openAskAiAboutPapers(BuildContext context, AppDatabase db) async {
  if (!context.settings.aiEnabled) return;
  final nav = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.of(context);
  final papers = await db.watchResearch('papers').first;
  if (!context.mounted) return;
  if (papers.isEmpty) {
    messenger.showOnly(const SnackBar(persist: false, content: Text('Add at least one paper first')));
    return;
  }

  final c = TextEditingController();
  const suggestions = [
    'Summarise key findings and themes',
    'Which key papers should I read first?',
    'Compare experimental methods across these papers',
  ];

  final question = await showDialog<String>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('Ask AI about my papers'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Only your Papers list (${papers.length} ${papers.length == 1 ? 'paper' : 'papers'}: '
              'titles, authors, year, status, notes and abstracts) is shared.',
              style: TextStyle(fontSize: 13, color: Palette.of(dialog).muted, height: 1.35),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: c,
              autofocus: true,
              minLines: 2,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Question', hintText: 'What would you like to know?'),
              onSubmitted: (v) => Navigator.pop(dialog, v),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final s in suggestions)
                  ActionChip(
                    label: Text(s, style: const TextStyle(fontSize: 12)),
                    onPressed: () => c.text = s,
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialog, c.text), child: const Text('Ask AI')),
      ],
    ),
  );
  // The controller is left to the garbage collector: the dialog still draws the field while it fades away.
  if (question == null) return;

  final prompt = buildPapersContextPrompt(papers, question: question);
  await nav.push(MaterialPageRoute(builder: (_) => AiChatPage(agent: false, initialText: prompt)));
}

/// AppBar button for Papers; hidden when AI assistance is turned off.
class AskAiPapersButton extends StatelessWidget {
  const AskAiPapersButton({super.key});

  @override
  Widget build(BuildContext context) => !context.settings.aiEnabled
      ? const SizedBox.shrink()
      : IconButton(
          tooltip: 'Ask AI about my papers',
          icon: const Icon(Icons.chat_bubble_outline_rounded),
          onPressed: () => openAskAiAboutPapers(context, context.db),
        );
}

/// Picks PDF/document files from the device, copies them into
/// `<appDocs>/research_files/pdfs/`, and inserts `section: 'pdfs'` records.
Future<List<int>> addPdfsToLibrary(AppDatabase db, {String? paperRef, Directory? baseDir}) async {
  final files = await FilePicker.pickFiles(type: FileType.any);
  if (files.isEmpty) return const [];
  final inserted = <int>[];
  final now = DateTime.now().millisecondsSinceEpoch;
  for (final f in files) {
    final saved = await savePdfFile(fileName: f.name, bytes: f.xFile.openRead(), baseDir: baseDir);
    final stem = f.name.replaceFirst(RegExp(r'\.[^.]+$'), '').replaceAll('_', ' ').trim();
    final id = await db.saveResearch('pdfs', {
      'title': stem.isEmpty ? f.name : stem,
      'name': saved['name'],
      'mime': saved['mime'],
      'size': saved['size'],
      'relPath': saved['relPath'],
      'category': paperRef != null && paperRef.isNotEmpty ? 'Paper' : guessPdfCategory(f.name),
      if (paperRef != null && paperRef.isNotEmpty) 'paperId': paperRef,
      'added': now,
    });
    inserted.add(id);
  }
  return inserted;
}

/// Fetches a map of `{paperRowId: paperGid}` for matching `ro-` paper links.
Future<Map<int, String>> _loadPaperGids(AppDatabase db) async {
  final rows = await db
      .customSelect("SELECT id, gid FROM research_items WHERE section = 'papers' AND gid IS NOT NULL")
      .get();
  return {for (final r in rows) r.read<int>('id'): r.read<String>('gid')};
}

/// What a PDF writes down to point at paper [id]: the id it has on every device.
Future<String> _paperRef(AppDatabase db, int id) async {
  final row = await db
      .customSelect('SELECT gid FROM research_items WHERE id = ?', variables: [Variable.withInt(id)])
      .getSingleOrNull();
  return row?.readNullable<String>('gid') ?? '$id';
}

bool pdfMatchesPaper(Map<String, dynamic> pdfFields, int paperId, String? paperGid) {
  final ref = '${pdfFields['paperId'] ?? pdfFields['paper'] ?? ''}'.trim();
  if (ref.isEmpty) return false;
  if (ref == '$paperId') return true;
  if (paperGid != null && paperGid.isNotEmpty) {
    if (ref == paperGid) return true;
    if (paperGid.startsWith('ro-') && ref == paperGid.substring(3)) return true;
    if (!ref.startsWith('ro-') && 'ro-$ref' == paperGid) return true;
  }
  return false;
}

String _resolvePaperTitle(String ref, List<ResearchItem> papers, Map<int, String> gids) {
  if (ref.isEmpty) return '';
  for (final p in papers) {
    if ('${p.id}' == ref) return p.title;
    final gid = gids[p.id];
    if (gid != null && (gid == ref || (gid.startsWith('ro-') && gid.substring(3) == ref) || 'ro-$ref' == gid)) {
      return p.title;
    }
  }
  return '';
}

/// Full-page wrapper for the PDF library.
class PdfLibraryPage extends StatelessWidget {
  const PdfLibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: HubBar(title: const Text('PDF library'), actions: const [AskAiPapersButton()]),
      body: const PdfLibraryView(),
    );
  }
}

/// Searchable, filterable PDF library stored in `section: 'pdfs'` with files on disk.
class PdfLibraryView extends StatefulWidget {
  const PdfLibraryView({super.key});

  @override
  State<PdfLibraryView> createState() => _PdfLibraryViewState();
}

class _PdfLibraryViewState extends State<PdfLibraryView> {
  final _search = TextEditingController();
  String _category = '';
  Map<int, String> _paperGids = const {};

  /// How many papers there were when [_paperGids] was read.
  int _gidsFor = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refreshGids();
  }

  Future<void> _refreshGids() async {
    final gids = await _loadPaperGids(context.db);
    if (mounted) setState(() => _paperGids = gids);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final added = await addPdfsToLibrary(db);
      if (added.isNotEmpty) {
        messenger.showOnly(
          SnackBar(
            persist: false,
            content: Text('Added ${added.length} ${added.length == 1 ? 'file' : 'files'} to PDF library'),
          ),
        );
      }
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Could not add PDF: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    return WatchBuilder<List<ResearchItem>>(
      watch: () => db.watchResearch('pdfs'),
      builder: (context, pdfSnap) {
        return WatchBuilder<List<ResearchItem>>(
          watch: () => db.watchResearch('papers'),
          builder: (context, paperSnap) {
            final allPdfs = pdfSnap.data ?? const <ResearchItem>[];
            final papers = paperSnap.data ?? const <ResearchItem>[];
            if (_gidsFor != papers.length) {
              _gidsFor = papers.length;
              unawaited(_refreshGids());
            }
            final q = _search.text.trim().toLowerCase();

            final filtered = allPdfs.where((row) {
              final m = researchFields(row);
              final cat = '${m['category'] ?? m['cat'] ?? 'Paper'}';
              if (_category.isNotEmpty && cat != _category) return false;
              if (q.isEmpty) return true;
              final linked = _resolvePaperTitle('${m['paperId'] ?? m['paper'] ?? ''}', papers, _paperGids);
              final hay = [row.title, m['name'], m['tags'], m['notes'], cat, linked].join(' ').toLowerCase();
              return hay.contains(q);
            }).toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

            return Column(
              children: [
                if (_busy) const LinearProgressIndicator(minHeight: 2),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: ContentWidth(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _search,
                                onChanged: (_) => setState(() {}),
                                decoration: InputDecoration(
                                  hintText: 'Search PDFs, tags, notes',
                                  prefixIcon: const Icon(Icons.search_rounded),
                                  isDense: true,
                                  suffixIcon: _search.text.isNotEmpty
                                      ? IconButton(
                                          tooltip: 'Clear',
                                          icon: const Icon(Icons.close_rounded),
                                          onPressed: () => setState(() => _search.clear()),
                                        )
                                      : null,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            FilledButton.icon(
                              onPressed: _busy ? null : _add,
                              icon: const Icon(Icons.add_rounded),
                              label: const Text('Add PDF'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              FilterChip(
                                label: const Text('All'),
                                selected: _category.isEmpty,
                                onSelected: (_) => setState(() => _category = ''),
                              ),
                              for (final cat in pdfCategories) ...[
                                const SizedBox(width: 6),
                                FilterChip(
                                  label: Text(cat),
                                  selected: _category == cat,
                                  onSelected: (_) => setState(() => _category = _category == cat ? '' : cat),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: filtered.isEmpty
                      ? EmptyState(
                          icon: Icons.picture_as_pdf_outlined,
                          title: allPdfs.isEmpty ? 'No PDFs saved yet' : 'No matching PDFs',
                          message: allPdfs.isEmpty
                              ? 'Add articles, standards, datasheets or manuals. Files live on disk and can be linked to papers.'
                              : 'Try clearing the search or category filter.',
                          action: allPdfs.isEmpty
                              ? FilledButton.icon(
                                  onPressed: _busy ? null : _add,
                                  icon: const Icon(Icons.upload_file_outlined),
                                  label: const Text('Choose PDF files'),
                                )
                              : null,
                        )
                      : ListView.separated(
                          padding: EdgeInsets.fromLTRB(16, 4, 16, 100 + MediaQuery.paddingOf(context).bottom),
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => ContentWidth(child: Divider(height: 1, color: p.line)),
                          itemBuilder: (context, i) {
                            final row = filtered[i];
                            final m = researchFields(row);
                            final cat = '${m['category'] ?? m['cat'] ?? 'Paper'}';
                            final size = formatResearchBytes(m['size']);
                            final linked = _resolvePaperTitle(
                              '${m['paperId'] ?? m['paper'] ?? ''}',
                              papers,
                              _paperGids,
                            );
                            final subParts = [
                              cat,
                              if (size.isNotEmpty) size,
                              if (linked.isNotEmpty) 'for "$linked"',
                              if ('${m['tags'] ?? ''}'.trim().isNotEmpty) '${m['tags']}',
                            ];
                            return ContentWidth(
                              child: Press(
                                child: ListTile(
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                                  leading: Container(
                                    width: 38,
                                    height: 38,
                                    decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(10)),
                                    alignment: Alignment.center,
                                    child: Text(
                                      _extBadge('${m['name'] ?? row.title}'),
                                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: p.accent),
                                    ),
                                  ),
                                  title: Text(
                                    row.title.isEmpty ? '${m['name'] ?? 'Untitled'}' : row.title,
                                    style: const TextStyle(fontFamily: display, fontSize: 16),
                                  ),
                                  subtitle: Text(
                                    subParts.join(' · '),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: p.muted),
                                  ),
                                  trailing: IconButton(
                                    tooltip: 'Open file',
                                    icon: const Icon(Icons.open_in_new_rounded),
                                    onPressed: () => openResearchFile(context, m['relPath'] as String?),
                                  ),
                                  onTap: () => openPdfEditor(context, row, papers: papers),
                                  onLongPress: () => _deletePdf(context, row),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _deletePdf(BuildContext context, ResearchItem row) async {
    final db = context.db;
    await db.deleteResearch(row.id);
    if (context.mounted) showUndo(context, 'Deleted PDF entry', () => db.restoreResearch(row));
  }
}

String _extBadge(String name) {
  final m = RegExp(r'\.([a-z0-9]{1,4})$', caseSensitive: false).firstMatch(name);
  return (m?.group(1) ?? 'PDF').toUpperCase();
}

Future<void> openPdfEditor(
  BuildContext context,
  ResearchItem row, {
  List<ResearchItem>? papers,
}) async {
  final db = context.db;
  final paperList = papers ?? await db.watchResearch('papers').first;
  // Looked up each time: a paper added since the library opened would otherwise be linked by its row number, which is
  // another paper on another device.
  final gids = await _loadPaperGids(db);
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => _PdfEditorPage(row: row, papers: paperList, paperGids: gids),
    ),
  );
}

class _PdfEditorPage extends StatefulWidget {
  const _PdfEditorPage({required this.row, required this.papers, required this.paperGids});
  final ResearchItem row;
  final List<ResearchItem> papers;
  final Map<int, String> paperGids;

  @override
  State<_PdfEditorPage> createState() => _PdfEditorPageState();
}

class _PdfEditorPageState extends State<_PdfEditorPage> with WidgetsBindingObserver {
  late final Map<String, dynamic> _fields;
  late final TextEditingController _title;
  late final TextEditingController _tags;
  late final TextEditingController _notes;
  late String _category;
  String _paperId = '';

  @override
  void initState() {
    super.initState();
    _fields = researchFields(widget.row);
    _title = TextEditingController(text: '${_fields['title'] ?? ''}');
    _tags = TextEditingController(text: '${_fields['tags'] ?? ''}');
    _notes = TextEditingController(text: '${_fields['notes'] ?? ''}');
    final rawCat = '${_fields['category'] ?? _fields['cat'] ?? 'Paper'}';
    _category = pdfCategories.contains(rawCat) ? rawCat : 'Paper';

    final rawPaper = '${_fields['paperId'] ?? _fields['paper'] ?? ''}'.trim();
    // A paper that is not on this device yet stays linked.
    _paperId = rawPaper;
    if (rawPaper.isNotEmpty) {
      // Normalize to matching paper key in dropdown.
      for (final p in widget.papers) {
        final gid = widget.paperGids[p.id];
        if (rawPaper == '${p.id}' ||
            (gid != null &&
                (gid == rawPaper ||
                    (gid.startsWith('ro-') && gid.substring(3) == rawPaper) ||
                    'ro-$rawPaper' == gid))) {
          _paperId = gid ?? '${p.id}';
          break;
        }
      }
    }
    _opened = jsonEncode(_collect());
    WidgetsBinding.instance.addObserver(this);
  }

  late final _keeper = ResearchKeeper('pdfs', widget.row.id);
  late AppDatabase _db;

  /// The form as it was opened or last saved.
  late String _opened;

  /// Set once Save, Delete or "Make paper entry" has dealt with the row, so leaving does nothing more.
  bool _done = false;

  Map<String, dynamic> _collect() {
    final title = _title.text.trim();
    return {
      ..._fields,
      'title': title.isEmpty ? '${_fields['name'] ?? 'Untitled'}' : title,
      'category': _category,
      'paperId': _paperId,
      'tags': _tags.text.trim(),
      'notes': _notes.text.trim(),
    };
  }

  /// Keeps what was typed when the page is left with Back or the app goes to the background.
  void _keep() {
    final values = _collect();
    final now = jsonEncode(values);
    if (_done || now == _opened) return;
    _opened = now;
    unawaited(_keeper.save(_db, values));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _db = context.db;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) _keep();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _title.dispose();
    _tags.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_done) return;
    _done = true;
    await _keeper.save(_db, _collect());
    if (mounted) Navigator.pop(context);
  }

  Future<void> _createPaperFromPdf() async {
    if (_done) return;
    _done = true;
    final db = context.db;
    final title = _title.text.trim().isEmpty ? '${_fields['name'] ?? 'Untitled paper'}' : _title.text.trim();
    final newPaperId = await db.saveResearch('papers', {
      'title': title,
      'importance': 'Useful',
      'status': 'To read',
      'tags': _tags.text.trim(),
      'notes': _notes.text.trim(),
    });
    // The id that is the same on every device. The row number is only this device's, and could be another paper's
    // on the other one.
    await _keeper.save(db, {..._collect(), 'title': title, 'paperId': await _paperRef(db, newPaperId)});
    if (mounted) {
      ScaffoldMessenger.of(context).showOnly(SnackBar(persist: false, content: Text('Created paper "$title"')));
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final relPath = _fields['relPath'] as String?;
    final size = formatResearchBytes(_fields['size']);
    final paperItems = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: '', child: Text('None')),
      for (final paper in widget.papers)
        DropdownMenuItem(
          value: widget.paperGids[paper.id] ?? '${paper.id}',
          child: Text(paper.title.isEmpty ? 'Untitled' : paper.title, overflow: TextOverflow.ellipsis),
        ),
    ];

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _keep();
      },
      child: Scaffold(
        appBar: HubBar(
          title: const Text('PDF details'),
          actions: [
            if (relPath != null && relPath.isNotEmpty)
              IconButton(
                tooltip: 'Open file',
                icon: const Icon(Icons.open_in_new_rounded),
                onPressed: () => openResearchFile(context, relPath),
              ),
            TextButton(onPressed: _save, child: const Text('Save')),
          ],
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 40 + MediaQuery.paddingOf(context).bottom),
          children: [
            ContentWidth(
              child: TextField(
                controller: _title,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Title'),
              ),
            ),
            const SizedBox(height: 14),
            ContentWidth(
              child: DropdownButtonFormField<String>(
                initialValue: _category,
                decoration: const InputDecoration(labelText: 'Category'),
                items: [for (final c in pdfCategories) DropdownMenuItem(value: c, child: Text(c))],
                onChanged: (v) {
                  if (v != null) setState(() => _category = v);
                },
              ),
            ),
            const SizedBox(height: 14),
            ContentWidth(
              child: DropdownButtonFormField<String>(
                initialValue: paperItems.any((e) => e.value == _paperId) ? _paperId : '',
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Attached to paper'),
                items: paperItems,
                onChanged: (v) => setState(() => _paperId = v ?? ''),
              ),
            ),
            const SizedBox(height: 14),
            ContentWidth(
              child: TextField(
                controller: _tags,
                decoration: const InputDecoration(labelText: 'Tags', hintText: 'e.g. shear, ageing, review'),
              ),
            ),
            const SizedBox(height: 14),
            ContentWidth(
              child: TextField(
                controller: _notes,
                minLines: 4,
                maxLines: null,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Notes', alignLabelWithHint: true),
              ),
            ),
            const SizedBox(height: 14),
            ContentWidth(
              child: Text(
                '${_fields['name'] ?? ''}${size.isNotEmpty ? ' · $size' : ''}',
                style: TextStyle(color: p.muted, fontSize: 13),
              ),
            ),
            const SizedBox(height: 16),
            ContentWidth(
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  if (relPath != null && relPath.isNotEmpty)
                    FilledButton.icon(
                      onPressed: () => openResearchFile(context, relPath),
                      icon: const Icon(Icons.open_in_new_rounded),
                      label: const Text('Open PDF'),
                    ),
                  if (_paperId.isEmpty)
                    OutlinedButton.icon(
                      onPressed: _createPaperFromPdf,
                      icon: const Icon(Icons.article_outlined),
                      label: const Text('Make paper entry'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      _done = true;
                      final db = context.db;
                      await db.deleteResearch(widget.row.id);
                      if (context.mounted) {
                        Navigator.pop(context);
                        showUndo(context, 'Deleted PDF entry', () => db.restoreResearch(widget.row));
                      }
                    },
                    icon: Icon(Icons.delete_outline_rounded, color: p.danger),
                    label: Text('Delete', style: TextStyle(color: p.danger)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Widget embedded in the Paper editor showing PDFs attached to this paper
/// and allowing attaching a new PDF or linking an existing one.
class PaperAttachmentsSection extends StatefulWidget {
  const PaperAttachmentsSection({super.key, required this.paper});
  final ResearchItem paper;

  @override
  State<PaperAttachmentsSection> createState() => _PaperAttachmentsSectionState();
}

class _PaperAttachmentsSectionState extends State<PaperAttachmentsSection> {
  String? _paperGid;

  @override
  void initState() {
    super.initState();
    _loadGid();
  }

  Future<void> _loadGid() async {
    final row = await context.db
        .customSelect('SELECT gid FROM research_items WHERE id = ?', variables: [Variable.withInt(widget.paper.id)])
        .getSingleOrNull();
    if (mounted) setState(() => _paperGid = row?.readNullable<String>('gid'));
  }

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    return WatchBuilder<List<ResearchItem>>(
      watch: () => db.watchResearch('pdfs'),
      builder: (context, snap) {
        final all = snap.data ?? const <ResearchItem>[];
        final attached = all.where((r) => pdfMatchesPaper(researchFields(r), widget.paper.id, _paperGid)).toList();
        return GroupSection(
          title: 'Attached PDFs',
          trailing: TextButton.icon(
            onPressed: () => _attach(db),
            icon: const Icon(Icons.attach_file_rounded, size: 18),
            label: const Text('Attach PDF'),
          ),
          children: [
            if (attached.isEmpty)
              ListTile(
                title: Text('No PDF attached yet', style: TextStyle(color: p.muted, fontSize: 14)),
                trailing: all.isEmpty
                    ? null
                    : TextButton(onPressed: () => _pickExisting(context, db, all), child: const Text('Link existing')),
              )
            else ...[
              for (final pdf in attached)
                ListTile(
                  leading: const Icon(Icons.picture_as_pdf_outlined),
                  title: Text(pdf.title.isEmpty ? 'Untitled PDF' : pdf.title),
                  subtitle: Text(formatResearchBytes(researchFields(pdf)['size'])),
                  trailing: IconButton(
                    tooltip: 'Open PDF',
                    icon: const Icon(Icons.open_in_new_rounded),
                    onPressed: () => openResearchFile(context, researchFields(pdf)['relPath'] as String?),
                  ),
                  onTap: () => openPdfEditor(context, pdf),
                ),
            ],
          ],
        );
      },
    );
  }

  Future<void> _attach(AppDatabase db) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await addPdfsToLibrary(db, paperRef: await _paperRef(db, widget.paper.id));
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Could not attach that file: $e')));
    }
  }

  Future<void> _pickExisting(BuildContext context, AppDatabase db, List<ResearchItem> all) async {
    final picked = await showDialog<ResearchItem>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('Link existing PDF'),
        children: [
          for (final item in all)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, item),
              child: Text(item.title.isEmpty ? '${researchFields(item)['name'] ?? 'PDF'}' : item.title),
            ),
        ],
      ),
    );
    if (picked == null) return;
    final fields = researchFields(picked);
    await db.saveResearch('pdfs', {...fields, 'paperId': await _paperRef(db, widget.paper.id)}, id: picked.id);
  }
}
