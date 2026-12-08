import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/db/database.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'research_schema.dart';
import 'research_store.dart';
import 'ro_import.dart';

/// Research: the sections ported from Research Organizer, in its order.
class ResearchPage extends StatelessWidget {
  const ResearchPage({super.key});

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    return Scaffold(
      appBar: HubBar(
        title: const Text('Research'),
        actions: [
          IconButton(
            tooltip: 'Import from Research Organizer',
            icon: const Icon(Icons.download_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RoImportPage())),
          ),
        ],
      ),
      body: StreamBuilder<List<ResearchItem>>(
        stream: db.watchResearch(),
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
          return ListView(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 40 + MediaQuery.paddingOf(context).bottom),
            children: [
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
                  child: Text(
                    rows.isEmpty
                        ? 'Plan, testing plan, results, annealing, papers, notes, discussions and next steps. '
                              'Bring your Research Organizer data in with the import button above.'
                        : '$open open ${open == 1 ? 'step' : 'steps'} · ${rows.length} items in all',
                    style: TextStyle(color: p.muted, height: 1.4),
                  ),
                ),
              ),
              ContentWidth(
                child: GroupSection(
                  title: 'Sections',
                  children: [
                    for (final s in researchSections)
                      Press(
                        child: ListTile(
                          title: Text(s.title, style: const TextStyle(fontFamily: serif, fontSize: 17)),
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
                child: Text(
                  'Tests with raw curves and files, and the PDF library, come in the next update. '
                  'Keep Research Organizer installed until then.',
                  style: TextStyle(color: p.muted, fontSize: 13, height: 1.4),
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
class ResearchSectionPage extends StatelessWidget {
  const ResearchSectionPage({super.key, required this.section});
  final ResearchSection section;

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    return Scaffold(
      appBar: HubBar(title: Text(section.title)),
      floatingActionButton: FloatingActionButton(
        tooltip: 'New ${section.one}',
        onPressed: () => openResearchEditor(context, section),
        child: const Icon(Icons.add_rounded),
      ),
      body: StreamBuilder<List<ResearchItem>>(
        stream: db.watchResearch(section.id),
        builder: (context, snap) {
          if (!snap.hasData) return const SizedBox.shrink();
          final rows = [for (final r in snap.data!) (r, researchFields(r))]..sort((a, b) => section.sort(a.$2, b.$2));
          if (rows.isEmpty) {
            return EmptyState(icon: Icons.inbox_outlined, title: 'No ${section.one}s yet', message: section.sub);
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
    );
  }
}

String _fmtDate(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  final now = DateTime.now();
  return DateFormat(d.year == now.year ? 'd MMM' : 'd MMM y').format(d);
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
                  fontFamily: serif,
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
  const ResearchEditor({super.key, required this.section, this.row});
  final ResearchSection section;
  final ResearchItem? row;

  @override
  State<ResearchEditor> createState() => _ResearchEditorState();
}

class _ResearchEditorState extends State<ResearchEditor> {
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
    _loadSuggestions();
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
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Give the ${s.one} a ${s.fields.first.label.toLowerCase()}.')));
      return;
    }
    _saved = true;
    await context.db.saveResearch(s.id, values, id: widget.row?.id);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return PopScope(
      // Leaving with Back keeps what was typed, the way the task editor does, unless the title is empty.
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop || _saved) return;
        final values = _collect();
        final changed = widget.row == null || jsonEncode(values) != jsonEncode(researchFields(widget.row!));
        if (changed && '${values['title'] ?? ''}'.trim().isNotEmpty) {
          context.db.saveResearch(s.id, values, id: widget.row?.id);
        }
      },
      child: Scaffold(
        appBar: HubBar(
          title: Text(widget.row == null ? 'New ${s.one}' : s.title),
          actions: [TextButton(onPressed: _save, child: const Text('Save'))],
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 40 + MediaQuery.paddingOf(context).bottom),
          children: [
            for (final f in s.fields)
              ContentWidth(
                child: Padding(padding: const EdgeInsets.only(bottom: 14), child: _field(f, p)),
              ),
          ],
        ),
      ),
    );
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
            if (picked != null) setState(() => _values[f.key] = DateFormat('yyyy-MM-dd').format(picked));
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
            suffixIcon: f.type == FieldType.url && c.text.startsWith('http')
                ? IconButton(
                    tooltip: 'Open',
                    icon: const Icon(Icons.open_in_new_rounded),
                    onPressed: () => launchUrl(Uri.parse(c.text.trim()), mode: LaunchMode.externalApplication),
                  )
                : null,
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
    final files = await FilePicker.pickFiles(type: FileType.any);
    final f = files.firstOrNull;
    if (f == null) return;
    final text = utf8.decode(await f.xFile.readAsBytes(), allowMalformed: true);
    await _open(text);
  }

  Future<void> _open(String text, {String? password}) async {
    setState(() => _busy = true);
    try {
      final d = await openRoBackup(text, password: password);
      setState(() {
        _backup = d;
        _preview = RoPreview(d);
      });
    } on RoLockedException catch (e) {
      if (!mounted) return;
      final pw = await _askPassword(e.message);
      if (pw != null) {
        setState(() => _busy = false);
        return _open(text, password: pw);
      }
    } on FormatException catch (e) {
      setState(() => _error = e.message);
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
    setState(() => _busy = true);
    try {
      final r = await importRoBackup(context.db, _backup!);
      setState(() {
        _result = r;
        _backup = null;
      });
    } catch (e) {
      setState(() => _error = 'Import stopped: $e. Nothing was lost; a safety copy was saved first.');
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
                  for (final s in researchSections)
                    ListTile(dense: true, title: Text(s.title), trailing: Text('${pv.sections[s.id]}')),
                  ListTile(dense: true, title: const Text('Specimen types'), trailing: Text('${pv.types}')),
                  ListTile(dense: true, title: const Text('Machines'), trailing: Text('${pv.machines}')),
                ],
              ),
            ),
            if (pv.tests > 0 || pv.pdfs > 0)
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '${pv.tests} tests and ${pv.pdfs} PDFs are in the file too. They stay in Research Organizer for '
                    'now and come across with the next update, from this same file.',
                    style: TextStyle(color: p.muted, fontSize: 13, height: 1.4),
                  ),
                ),
              ),
            const SizedBox(height: 16),
            ContentWidth(
              child: Align(
                alignment: Alignment.centerLeft,
                child: FilledButton(onPressed: _busy ? null : _import, child: Text('Import ${pv.items} items')),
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
                  style: const TextStyle(fontFamily: serif, fontSize: 18),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
