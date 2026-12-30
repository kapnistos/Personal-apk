import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../shell/shell.dart' show aboveBar;

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/db/database.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'paper_bibtex_ui.dart';
import 'paper_doi.dart';
import 'research_papers_tools.dart';
import 'research_overview.dart';
import 'research_schema.dart';
import 'research_store.dart';
import 'research_tests_page.dart';
import 'research_windows.dart';
import 'ro_export.dart';
import 'ro_import.dart';

import 'package:hub/core/snack.dart';

/// Research: tests with raw curves, PDF library, and the eight organizer sections
/// ported from Research Organizer.
class ResearchPage extends StatefulWidget {
  const ResearchPage({super.key});

  @override
  State<ResearchPage> createState() => _ResearchPageState();
}

class _ResearchPageState extends State<ResearchPage> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _sectionLabel(String id) => switch (id) {
    'tests' => 'Tests',
    'pdfs' => 'PDF library',
    _ => researchSection(id)?.title ?? id,
  };

  void _openItem(BuildContext context, ResearchItem row, List<ResearchItem> allRows) {
    if (row.section == 'tests') {
      final tests = [
        for (final r in allRows)
          if (r.section == 'tests') r,
      ];
      openTestEditor(context, row: row, allTests: tests);
      return;
    }
    if (row.section == 'pdfs') {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PdfLibraryPage()));
      return;
    }
    final sec = researchSection(row.section);
    if (sec != null) openResearchEditor(context, sec, row: row);
  }

  Future<void> _exportRo(BuildContext context) async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    final pwCtrl = TextEditingController();
    final pw = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Export RO v2 backup'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Exports your organizer sections, tests, PDFs, specimen types, machines and profile '
              'in Research Organizer v2 format.',
              style: TextStyle(fontSize: 13.5, color: Palette.of(dialog).muted, height: 1.4),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pwCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Password (optional)',
                hintText: 'Leave blank for plain JSON',
              ),
              onSubmitted: (v) => Navigator.pop(dialog, v),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialog, pwCtrl.text), child: const Text('Export')),
        ],
      ),
    );
    // The controller is left to the garbage collector: the dialog still draws the field while it fades away.
    if (pw == null) return;

    try {
      final docs = await getApplicationDocumentsDirectory();
      final jsonText = await exportRoBackup(db, password: pw, filesBaseDir: docs);
      final day = DateFormat('yyyy-MM-dd').format(DateTime.now());
      final where = await FilePicker.saveFile(
        dialogTitle: 'Export Research Organizer backup',
        fileName: 'research-backup-$day.json',
        bytes: utf8.encode(jsonText),
      );
      messenger.showOnly(
        SnackBar(persist: false, content: Text(where == null ? 'Not saved' : 'Exported RO v2 backup')),
      );
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Export failed: $e')));
    }
  }

  Future<void> _runDailyWindowsBackup(BuildContext context) async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final docs = await getApplicationDocumentsDirectory();
      final file = await writeRollingResearchBackup(db, filesBaseDir: docs);
      messenger.showOnly(SnackBar(persist: false, content: Text('Saved daily backup: ${file.uri.pathSegments.last}')));
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Daily backup failed: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    return Scaffold(
      appBar: HubBar(
        title: const Text('Research'),
        actions: [
          IconButton(
            tooltip: 'Export RO v2 backup',
            icon: const Icon(Icons.upload_outlined),
            onPressed: () => _exportRo(context),
          ),
          IconButton(
            tooltip: 'Import from Research Organizer',
            icon: const Icon(Icons.download_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RoImportPage())),
          ),
        ],
      ),
      body: WatchBuilder<List<ResearchItem>>(
        watch: db.watchResearch,
        builder: (context, snap) {
          final rows = snap.data ?? const <ResearchItem>[];
          final counts = <String, int>{};
          for (final r in rows) {
            counts[r.section] = (counts[r.section] ?? 0) + 1;
          }
          final open = [
            for (final r in rows)
              if (r.section == 'next') researchFields(r),
          ].where((m) => !isDoneItem(m)).length;
          final query = _search.text.trim().toLowerCase();
          final matches = <(ResearchItem, Map<String, dynamic>)>[
            if (query.isNotEmpty)
              for (final r in rows)
                if ([
                  r.title,
                  _sectionLabel(r.section),
                  for (final MapEntry(:key, :value) in researchFields(r).entries)
                    // Not the raw data of a test: up to 200,000 characters of numbers, in which every number is found.
                    if (key != 'rawCsv' && key != 'relPath' && (value is String || value is num)) value,
                ].join(' ').toLowerCase().contains(query))
                  (r, researchFields(r)),
          ];
          final testRows = [
            for (final r in rows)
              if (r.section == 'tests') r,
          ];
          return ListView(
            primary: true,
            padding: EdgeInsets.fromLTRB(16, 4, 16, 40 + MediaQuery.paddingOf(context).bottom),
            children: [
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 2, 0, 8),
                  child: TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: 'Search tests, papers, notes, plan…',
                      prefixIcon: const Icon(Icons.search_rounded),
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(999)),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(999),
                        borderSide: BorderSide(color: p.line),
                      ),
                      suffixIcon: query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () => setState(() => _search.clear()),
                            ),
                    ),
                  ),
                ),
              ),
              if (query.isNotEmpty) ...[
                ContentWidth(
                  child: GroupSection(
                    title: 'Results (${matches.length})',
                    children: [
                      if (matches.isEmpty)
                        ListTile(
                          title: Text('No matches for "$query"', style: TextStyle(color: p.muted)),
                        )
                      else
                        for (final (r, f) in matches.take(25))
                          Press(
                            child: ListTile(
                              title: Text(
                                r.title.isEmpty ? 'Untitled' : r.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                [
                                  _sectionLabel(r.section),
                                  if ('${f['status'] ?? ''}'.isNotEmpty) '${f['status']}',
                                  if ('${f['code'] ?? ''}'.isNotEmpty) '${f['code']}',
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: p.muted),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded, size: 18),
                              onTap: () => _openItem(context, r, rows),
                            ),
                          ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
                  child: Text(
                    rows.isEmpty
                        ? 'Tests with raw curves, PDF library, plan, testing plan, results, annealing, '
                              'papers, notes, discussions and next steps.'
                        : '$open open ${open == 1 ? 'step' : 'steps'} · ${rows.length} items in all',
                    style: TextStyle(color: p.muted, height: 1.4),
                  ),
                ),
              ),
              if (rows.isNotEmpty) ContentWidth(child: ResearchOverview(rows: rows)),
              ContentWidth(
                child: GroupSection(
                  title: 'Tests & library',
                  children: [
                    Press(
                      child: ListTile(
                        title: const Text('Tests', style: TextStyle(fontFamily: display, fontSize: 17)),
                        subtitle: const Text(
                          'Experiments, raw CSV curves, effective temp & attachments',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Text('${counts['tests'] ?? 0}', style: TextStyle(color: p.muted)),
                        onTap: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ResearchTestsPage())),
                      ),
                    ),
                    Press(
                      child: ListTile(
                        title: const Text('PDF library', style: TextStyle(fontFamily: display, fontSize: 17)),
                        subtitle: const Text(
                          'Articles, standards, datasheets & attached files',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Text('${counts['pdfs'] ?? 0}', style: TextStyle(color: p.muted)),
                        onTap: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PdfLibraryPage())),
                      ),
                    ),
                  ],
                ),
              ),
              ContentWidth(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(top: 10, bottom: 2),
                  child: Row(
                    children: [
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        avatar: const Icon(Icons.add_rounded, size: 17),
                        label: const Text('Test'),
                        onPressed: () => openTestEditor(context, allTests: testRows),
                      ),
                      const SizedBox(width: 8),
                      for (final (id, label) in [('next', 'Next step'), ('papers', 'Paper'), ('notes', 'Note')]) ...[
                        ActionChip(
                          visualDensity: VisualDensity.compact,
                          avatar: const Icon(Icons.add_rounded, size: 17),
                          label: Text(label),
                          onPressed: () {
                            final sec = researchSection(id);
                            if (sec != null) openResearchEditor(context, sec);
                          },
                        ),
                        const SizedBox(width: 8),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              ContentWidth(
                child: GroupSection(
                  title: 'Sections',
                  children: [
                    for (final s in researchSections)
                      Press(
                        child: ListTile(
                          title: Text(s.title, style: const TextStyle(fontFamily: display, fontSize: 17)),
                          subtitle: Text(s.sub, maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: Text('${counts[s.id] ?? 0}', style: TextStyle(color: p.muted)),
                          onTap: () =>
                              Navigator.of(context)
                                  .push(MaterialPageRoute(builder: (_) => ResearchSectionPage(section: s))),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              ContentWidth(
                child: GroupSection(
                  title: 'Backups',
                  children: [
                    Press(
                      child: ListTile(
                        title: const Text('Export Research Organizer backup'),
                        subtitle: const Text('v2 JSON file with optional password encryption'),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => _exportRo(context),
                      ),
                    ),
                    Press(
                      child: ListTile(
                        title: const Text('Import from Research Organizer'),
                        subtitle: const Text('Merge a v2 backup including tests & PDFs'),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RoImportPage())),
                      ),
                    ),
                    if (isWindowsResearchHost)
                      Press(
                        child: ListTile(
                          title: const Text('Daily rolling backup (Windows)'),
                          subtitle: const Text('Saves up to 7 daily copies under Documents/Research Tests/_backups'),
                          trailing: const Icon(Icons.save_alt_rounded),
                          onTap: () => _runDailyWindowsBackup(context),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The rows of one section, in Research Organizer's order.
/// For Papers, includes a segmented toggle to the PDF library and an Ask AI action.
class ResearchSectionPage extends StatefulWidget {
  const ResearchSectionPage({super.key, required this.section});
  final ResearchSection section;

  @override
  State<ResearchSectionPage> createState() => _ResearchSectionPageState();
}

enum _PaperMenu { importBibtex, exportBibtex }

String _dataWithoutCiteKey(String rawJson) {
  try {
    final map = (jsonDecode(rawJson) as Map).cast<String, dynamic>()..remove('citeKey');
    return jsonEncode(map);
  } catch (_) {
    return rawJson;
  }
}

class _ResearchSectionPageState extends State<ResearchSectionPage> {
  bool _showPdfLibrary = false;

  Future<void> _importBibtex() async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    final snapshots = await Navigator.of(context)
        .push<List<ResearchItem>>(MaterialPageRoute(builder: (_) => const BibtexImportPage()));
    if (snapshots == null || snapshots.isEmpty || !mounted) return;
    final count = snapshots.length;
    showUndo(context, 'Imported $count ${count == 1 ? 'paper' : 'papers'}', () async {
      var kept = 0;
      var removed = 0;
      await db.transaction(() async {
        for (final snap in snapshots) {
          final current = await (db.select(db.researchItems)..where((r) => r.id.equals(snap.id))).getSingleOrNull();
          if (current == null) continue;
          if (current.title == snap.title &&
              _dataWithoutCiteKey(current.data) == _dataWithoutCiteKey(snap.data) &&
              current.updatedAt == snap.updatedAt) {
            await db.deleteResearch(snap.id);
            removed++;
          } else {
            kept++;
          }
        }
      });
      if (kept > 0) {
        messenger.showOnly(
          SnackBar(
            persist: false,
            content: Text(
              'Removed $removed ${removed == 1 ? 'paper' : 'papers'}; '
              'kept $kept edited since import',
            ),
          ),
        );
      }
    });
  }

  Future<void> _exportBibtex() async {
    final db = context.db;
    final rows = await db.watchResearch('papers').first;
    final gids = await loadPaperGidsForBibtex(db);
    if (!mounted) return;
    final sorted = [...rows]..sort((a, b) => widget.section.sort(researchFields(a), researchFields(b)));
    await showExportBibtexSheet(context, sorted, allPapers: rows, gids: gids);
  }

  @override
  Widget build(BuildContext context) {
    final section = widget.section;
    final db = context.db;
    final p = Palette.of(context);
    final isPapers = section.id == 'papers';

    return Scaffold(
      appBar: HubBar(
        title: Text(section.title),
        actions: [
          if (isPapers) const AskAiPapersButton(),
          if (isPapers && !_showPdfLibrary)
            PopupMenuButton<_PaperMenu>(
              tooltip: 'More',
              icon: const Icon(Icons.more_vert_rounded),
              onSelected: (v) {
                switch (v) {
                  case _PaperMenu.importBibtex:
                    _importBibtex();
                  case _PaperMenu.exportBibtex:
                    _exportBibtex();
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: _PaperMenu.importBibtex, child: Text('Import BibTeX')),
                PopupMenuItem(value: _PaperMenu.exportBibtex, child: Text('Export BibTeX')),
              ],
            ),
        ],
      ),
      floatingActionButton: isPapers && _showPdfLibrary
          ? null
          : aboveBar(
              FloatingActionButton(
                tooltip: 'New ${section.one}',
                onPressed: () => openResearchEditor(context, section),
                child: const Icon(Icons.add_rounded),
              ),
            ),
      body: Column(
        children: [
          if (isPapers)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: ContentWidth(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: PillToggle<bool>(
                    dense: true,
                    options: const [(false, 'Reading list'), (true, 'PDF library')],
                    value: _showPdfLibrary,
                    onChanged: (v) => setState(() => _showPdfLibrary = v),
                  ),
                ),
              ),
            ),
          Expanded(
            child: isPapers && _showPdfLibrary
                ? const PdfLibraryView()
                : WatchBuilder<List<ResearchItem>>(
                    watch: () => db.watchResearch(section.id),
                    args: section.id,
                    builder: (context, snap) {
                      if (!snap.hasData) return const SizedBox.shrink();
                      final rows = [for (final r in snap.data!) (r, researchFields(r))]
                        ..sort((a, b) => section.sort(a.$2, b.$2));
                      if (rows.isEmpty) {
                        return EmptyState(
                          icon: Icons.inbox_outlined,
                          title: 'No ${section.one}s yet',
                          message: section.sub,
                        );
                      }
                      return ListView.separated(
                        padding: EdgeInsets.fromLTRB(16, 4, 16, 120 + MediaQuery.paddingOf(context).bottom),
                        itemCount: rows.length,
                        separatorBuilder: (_, _) => ContentWidth(child: Divider(height: 1, color: p.line)),
                        itemBuilder: (context, i) {
                          final (row, m) = rows[i];
                          return ContentWidth(
                            child: _Row(section: section, row: row, fields: m),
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

String _fmtDate(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  final now = DateTime.now();
  return DateFormat(d.year == now.year ? 'd MMM' : 'd MMM y').format(d);
}

/// The web address in a paper's "Link or DOI" field: a full link, or a DOI on its own ("10.1000/182", "doi:10.1000/182").
Uri? paperLink(String raw) {
  final text = raw.trim();
  final doi = RegExp(
    r'^(?:doi:\s*|(?:https?://)?(?:dx\.)?doi\.org/)?(10\.\d{4,9}/\S+)$',
    caseSensitive: false,
  ).firstMatch(text);
  if (doi != null) return Uri(scheme: 'https', host: 'doi.org', path: '/${doi.group(1)}');
  if (!RegExp(r'^https?://\S+$', caseSensitive: false).hasMatch(text)) return null;
  return Uri.tryParse(text);
}

/// One line under the title: what Research Organizer shows on its list rows.
String researchMetaLine(ResearchSection s, Map<String, dynamic> m) {
  String v(String k) => '${m[k] ?? ''}'.trim();
  final parts = <String>[
    for (final k in const ['phase', 'specimen', 'material', 'priority', 'area', 'category', 'confidence', 'who'])
      if (s.field(k) != null && v(k).isNotEmpty) v(k),
    if (s.id == 'papers' && v('authors').isNotEmpty) [v('authors'), if (v('year').isNotEmpty) v('year')].join(', '),
    if (s.id == 'testplan' && v('qty').isNotEmpty) '${v('done').isEmpty ? 0 : v('done')}/${v('qty')} done',
    if (s.id == 'plan' && v('progress').isNotEmpty) '${v('progress')}%',
    if (s.id == 'anneal' && v('temp').isNotEmpty) '${v('temp')} °C',
    if (s.dateKey != null && v(s.dateKey!).isNotEmpty) _fmtDate(v(s.dateKey!)),
  ];
  return parts.join(' · ');
}

class _Row extends StatelessWidget {
  const _Row({required this.section, required this.row, required this.fields});
  final ResearchSection section;
  final ResearchItem row;
  final Map<String, dynamic> fields;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final done = isDoneItem(fields);
    final status = '${fields['status'] ?? fields['importance'] ?? ''}';
    final line = researchMetaLine(section, fields);
    final pinned = fields['pin'] == 'Yes';
    return Press(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        title: Row(
          children: [
            if (pinned)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Icon(Icons.push_pin, size: 14, color: p.accent),
              ),
            Expanded(
              child: Text(
                row.title.isEmpty ? 'Untitled' : row.title,
                style: TextStyle(
                  fontFamily: display,
                  fontSize: 16.5,
                  color: done ? p.muted : p.ink,
                  decoration: done && section.id == 'next' ? TextDecoration.lineThrough : null,
                ),
              ),
            ),
          ],
        ),
        subtitle: line.isEmpty ? null : Text(line, style: TextStyle(color: p.muted)),
        trailing: status.isEmpty
            ? null
            : Text(status, style: TextStyle(fontSize: 12.5, color: done ? p.positive : p.muted)),
        onTap: () => openResearchEditor(context, section, row: row),
        onLongPress: () => _delete(context),
      ),
    );
  }

  Future<void> _delete(BuildContext context) async {
    final db = context.db;
    await db.deleteResearch(row.id);
    if (context.mounted) showUndo(context, 'Deleted ${section.one}', () => db.restoreResearch(row));
  }
}

void openResearchEditor(BuildContext context, ResearchSection section, {ResearchItem? row}) {
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => ResearchEditor(section: section, row: row),
    ),
  );
}

/// The form for one row, drawn from the section's fields like Research Organizer's own.
class ResearchEditor extends StatefulWidget {
  const ResearchEditor({super.key, required this.section, this.row, this.crossrefClient});
  final ResearchSection section;
  final ResearchItem? row;

  /// Optional HTTP client for Crossref DOI lookups (used in tests).
  final http.Client? crossrefClient;

  @override
  State<ResearchEditor> createState() => _ResearchEditorState();
}

class _ResearchEditorState extends State<ResearchEditor> with WidgetsBindingObserver {
  late final Map<String, dynamic> _values;
  final _text = <String, TextEditingController>{};
  List<String> _types = const [];
  List<String> _batches = const [];
  bool _saved = false;

  ResearchSection get s => widget.section;

  @override
  void initState() {
    super.initState();
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    _values = widget.row == null
        ? {
            for (final f in s.fields)
              if (f.defaultToday)
                f.key: today
              else if (f.defaultValue != null)
                f.key: f.defaultValue
              else if (f.type == FieldType.select)
                f.key: f.options.first,
          }
        : researchFields(widget.row!);
    for (final f in s.fields) {
      if (f.type != FieldType.select && f.type != FieldType.date) {
        _text[f.key] = TextEditingController(text: '${_values[f.key] ?? ''}');
      }
    }
    _opened = jsonEncode(_collect());
    WidgetsBinding.instance.addObserver(this);
    _loadSuggestions();
  }

  late final _keeper = ResearchKeeper(s.id, widget.row?.id);
  late AppDatabase _db;

  /// The form as it was opened or last saved. Compared with the form, not the stored row: a form also holds the
  /// empty fields, so it would always differ and only looking at an entry would save it.
  late String _opened;

  /// Keeps what was typed when the page is left with Back or the app goes to the background.
  void _keep() {
    final values = _collect();
    final now = jsonEncode(values);
    if (_saved || now == _opened) return;
    _opened = now;
    if ('${values['title'] ?? ''}'.trim().isEmpty) {
      values['title'] = (widget.row?.title ?? '').isEmpty ? 'Untitled ${s.one}' : widget.row!.title;
    }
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

  Future<void> _loadSuggestions() async {
    final db = context.db;
    final types = await db.researchTypeNames();
    final batches = [for (final r in await db.watchResearch('anneal').first) r.title];
    if (mounted) {
      setState(() {
        _types = types;
        _batches = batches;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic> _collect() {
    final out = Map<String, dynamic>.of(_values);
    for (final MapEntry(:key, value: c) in _text.entries) {
      final f = s.field(key)!;
      final t = c.text.trim();
      out[key] = f.type == FieldType.number && t.isNotEmpty ? (num.tryParse(t.replaceAll(',', '.')) ?? t) : t;
    }
    return out;
  }

  Future<void> _save() async {
    final values = _collect();
    if ('${values['title'] ?? ''}'.trim().isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showOnly(SnackBar(persist: false, content: Text('Give the ${s.one} a ${s.fields.first.label.toLowerCase()}.')));
      return;
    }
    // A second tap while it saves would close the page underneath as well.
    if (_saved) return;
    _saved = true;
    try {
      await _keeper.save(_db, values);
    } catch (_) {
      _saved = false;
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showOnly(SnackBar(persist: false, content: Text('Could not save this ${s.one}. Try again.')));
      }
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  int _fillFromCrossref(PaperMetadata meta) {
    var filled = 0;
    void fill(String key, String value) {
      final c = _text[key];
      if (c == null || value.trim().isEmpty || c.text.trim().isNotEmpty) return;
      c.text = value.trim();
      filled++;
    }

    fill('title', meta.title);
    fill('authors', meta.authors);
    fill('year', meta.year);
    fill('venue', meta.venue);
    fill('link', meta.link);
    return filled;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return PopScope(
      // Leaving with Back keeps what was typed, the way the task editor does.
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _keep();
      },
      child: Scaffold(
        appBar: HubBar(
          title: Text(widget.row == null ? 'New ${s.one}' : s.title),
          actions: [
            if (s.id == 'papers')
              IconButton(
                tooltip: 'Copy BibTeX',
                icon: const Icon(Icons.copy_outlined),
                onPressed: () => copyPaperBibtex(context, fields: _collect(), paperId: _keeper.id ?? widget.row?.id),
              ),
            TextButton(onPressed: _save, child: const Text('Save')),
          ],
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 40 + MediaQuery.paddingOf(context).bottom),
          children: [
            if (s.id == 'papers')
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: PaperDoiLookupCard(
                    excludePaperId: widget.row?.id,
                    excludePaperIdGetter: () => _keeper.id ?? widget.row?.id,
                    initialDoi: normalizeDoi(_text['link']?.text ?? '') != null ? _text['link']!.text : '',
                    client: widget.crossrefClient,
                    onFill: _fillFromCrossref,
                    onOpenExisting: (existing) async {
                      final nav = Navigator.of(context);
                      final dirty = jsonEncode(_collect()) != _opened || _keeper.id != null;
                      if (widget.row != null) {
                        _keep();
                      } else if (dirty) {
                        final discard = await showDialog<bool>(
                          context: context,
                          builder: (dialog) => AlertDialog(
                            title: const Text('Leave this new paper?'),
                            content: const Text('Opening the existing paper will discard what you typed here.'),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(dialog, false),
                                child: const Text('Keep editing'),
                              ),
                              FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Discard')),
                            ],
                          ),
                        );
                        if (discard != true || !mounted) return;
                        if (_keeper.id != null) {
                          await _db.deleteResearch(_keeper.id!);
                        }
                      }
                      if (!mounted) return;
                      _saved = true;
                      nav.pushReplacement(
                        MaterialPageRoute(
                          builder: (_) =>
                              ResearchEditor(section: s, row: existing, crossrefClient: widget.crossrefClient),
                        ),
                      );
                    },
                  ),
                ),
              ),
            for (final f in s.fields)
              ContentWidth(
                child: Padding(padding: const EdgeInsets.only(bottom: 14), child: _field(f, p)),
              ),
            if (s.id == 'papers' && widget.row != null)
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: PaperAttachmentsSection(paper: widget.row!),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openLink(Uri uri) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {}
    messenger.showOnly(const SnackBar(persist: false, content: Text('Could not open the link.')));
  }

  Widget _field(ResearchField f, Palette p) {
    switch (f.type) {
      case FieldType.select:
        final current = '${_values[f.key] ?? ''}';
        final options = [...f.options, if (current.isNotEmpty && !f.options.contains(current)) current];
        return DropdownButtonFormField<String>(
          initialValue: current.isEmpty ? null : current,
          decoration: InputDecoration(labelText: f.label),
          items: [for (final o in options) DropdownMenuItem(value: o, child: Text(o))],
          onChanged: (v) => setState(() => _values[f.key] = v),
        );
      case FieldType.date:
        final v = '${_values[f.key] ?? ''}';
        return InkWell(
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: DateTime.tryParse(v) ?? DateTime.now(),
              firstDate: DateTime(1990),
              lastDate: DateTime(2100),
            );
            if (picked != null && mounted) setState(() => _values[f.key] = DateFormat('yyyy-MM-dd').format(picked));
          },
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: f.label,
              suffixIcon: v.isEmpty
                  ? const Icon(Icons.event_outlined)
                  : IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => setState(() => _values.remove(f.key)),
                    ),
            ),
            child: Text(v.isEmpty ? '' : _fmtDate(v)),
          ),
        );
      default:
        final c = _text[f.key]!;
        final area = f.type == FieldType.area;
        final field = TextField(
          controller: c,
          autofocus: widget.row == null && f.required,
          minLines: area ? 3 : 1,
          maxLines: area ? null : 1,
          keyboardType: switch (f.type) {
            FieldType.number => const TextInputType.numberWithOptions(decimal: true, signed: true),
            FieldType.url => TextInputType.url,
            FieldType.area => TextInputType.multiline,
            _ => TextInputType.text,
          },
          textCapitalization: f.type == FieldType.url ? TextCapitalization.none : TextCapitalization.sentences,
          inputFormatters: f.type == FieldType.number ? [FilteringTextInputFormatter.allow(RegExp(r'[-0-9.,]'))] : null,
          decoration: InputDecoration(
            labelText: f.label,
            hintText: f.hint,
            alignLabelWithHint: area,
            suffixIcon: f.type != FieldType.url
                ? null
                : ValueListenableBuilder(
                    valueListenable: c,
                    builder: (context, value, _) => switch (paperLink(value.text)) {
                      null => const SizedBox.shrink(),
                      final uri => IconButton(
                        tooltip: 'Open',
                        icon: const Icon(Icons.open_in_new_rounded),
                        onPressed: () => _openLink(uri),
                      ),
                    },
                  ),
          ),
        );
        final suggestions = switch (f.suggest) {
          'types' => _types,
          'anneal' => _batches,
          _ => const <String>[],
        };
        if (suggestions.isEmpty) return field;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            field,
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final sug in suggestions.take(12))
                  ActionChip(label: Text(sug), onPressed: () => setState(() => c.text = sug)),
              ],
            ),
          ],
        );
    }
  }
}

/// Brings a Research Organizer backup in, on this device. Shows what the file
/// holds before anything is written.
class RoImportPage extends StatefulWidget {
  const RoImportPage({super.key});

  @override
  State<RoImportPage> createState() => _RoImportPageState();
}

class _RoImportPageState extends State<RoImportPage> {
  Map<String, dynamic>? _backup;
  RoPreview? _preview;
  RoImportResult? _result;
  String? _error;
  bool _busy = false;

  Future<void> _pick() async {
    setState(() {
      _error = null;
      _result = null;
      _preview = null;
      _backup = null;
    });
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      final f = files.firstOrNull;
      if (f == null) return;
      final text = utf8.decode(await f.xFile.readAsBytes(), allowMalformed: true);
      if (mounted) await _open(text);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not read that file.');
    }
  }

  Future<void> _open(String text, {String? password}) async {
    setState(() => _busy = true);
    try {
      final d = await openRoBackup(text, password: password);
      if (!mounted) return;
      setState(() {
        _backup = d;
        _preview = RoPreview(d);
      });
    } on RoLockedException catch (e) {
      if (!mounted) return;
      final pw = await _askPassword(e.message);
      if (pw != null && mounted) {
        setState(() => _busy = false);
        return _open(text, password: pw);
      }
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _askPassword(String why) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(why),
        content: TextField(
          controller: c,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Backup password'),
          onSubmitted: (v) => Navigator.pop(dialog, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(dialog, c.text), child: const Text('Open')),
        ],
      ),
    );
  }

  Future<void> _import() async {
    final db = context.db;
    setState(() => _busy = true);
    try {
      final docs = await getApplicationDocumentsDirectory();
      final r = await importRoBackup(db, _backup!, filesDir: docs);
      if (!mounted) return;
      setState(() {
        _result = r;
        _backup = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Import stopped: $e. Nothing was lost; a safety copy was saved first.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final pv = _preview;
    return Scaffold(
      appBar: HubBar(title: const Text('Import from Research Organizer')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: [
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          ContentWidth(
            child: Text(
              'In Research Organizer, open Setup & backup and tap Export (full backup). Then pick that file here. '
              'The file is read on this device only. Rows already here are kept; where both have the same row, '
              'the newer edit wins. A safety copy of everything is saved before the import.',
              style: TextStyle(color: p.muted, height: 1.45),
            ),
          ),
          const SizedBox(height: 16),
          ContentWidth(
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: _busy ? null : _pick,
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('Choose backup file'),
              ),
            ),
          ),
          if (_error != null)
            ContentWidth(
              child: Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(_error!, style: TextStyle(color: p.danger)),
              ),
            ),
          if (pv != null && _result == null) ...[
            const SizedBox(height: 20),
            ContentWidth(
              child: GroupSection(
                title: pv.exported == null
                    ? 'In this file'
                    : 'In this file, saved ${DateFormat('d MMM y, HH:mm').format(pv.exported!.toLocal())}',
                children: [
                  ListTile(dense: true, title: const Text('Tests'), trailing: Text('${pv.tests}')),
                  ListTile(dense: true, title: const Text('PDFs'), trailing: Text('${pv.pdfs}')),
                  for (final s in researchSections)
                    ListTile(dense: true, title: Text(s.title), trailing: Text('${pv.sections[s.id]}')),
                  ListTile(dense: true, title: const Text('Specimen types'), trailing: Text('${pv.types}')),
                  ListTile(dense: true, title: const Text('Machines'), trailing: Text('${pv.machines}')),
                ],
              ),
            ),
            const SizedBox(height: 16),
            ContentWidth(
              child: Align(
                alignment: Alignment.centerLeft,
                child: FilledButton(onPressed: _busy ? null : _import, child: Text('Import ${pv.totalItems} items')),
              ),
            ),
          ],
          if (_result != null)
            ContentWidth(
              child: Padding(
                padding: const EdgeInsets.only(top: 20),
                child: Text(
                  _result!.changed == 0
                      ? 'Everything in the file was already here. Nothing changed.'
                      : 'Done. ${_result!.changed} items were added or updated.',
                  style: const TextStyle(fontFamily: display, fontSize: 18),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
