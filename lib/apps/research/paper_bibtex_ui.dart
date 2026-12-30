/// Calm, flat UI widgets for adding papers by DOI and exporting/importing BibTeX.
library;

import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/snack.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'paper_bibtex.dart';
import 'paper_doi.dart';
import 'research_store.dart';

/// Compact card inside the Paper editor to look up metadata by DOI on Crossref.
/// Fetches only when the user taps "Look up", never automatically.
class PaperDoiLookupCard extends StatefulWidget {
  const PaperDoiLookupCard({
    super.key,
    required this.onFill,
    required this.onOpenExisting,
    this.initialDoi = '',
    this.excludePaperId,
    this.client,
  });

  /// Called with Crossref metadata; the editor fills empty fields only.
  /// Returns the number of fields that were filled.
  final int Function(PaperMetadata meta) onFill;

  /// Called when the user taps "Open existing" for a duplicate DOI.
  final void Function(ResearchItem existing) onOpenExisting;

  final String initialDoi;
  final int? excludePaperId;

  /// Optional HTTP client for tests (e.g. `MockClient`).
  final http.Client? client;

  @override
  State<PaperDoiLookupCard> createState() => _PaperDoiLookupCardState();
}

class _PaperDoiLookupCardState extends State<PaperDoiLookupCard> {
  late final TextEditingController _doi;
  bool _busy = false;
  String? _status;
  bool _isError = false;
  ResearchItem? _duplicate;

  @override
  void initState() {
    super.initState();
    _doi = TextEditingController(text: widget.initialDoi);
  }

  @override
  void dispose() {
    _doi.dispose();
    super.dispose();
  }

  Future<void> _lookup() async {
    final raw = _doi.text.trim();
    final normalized = normalizeDoi(raw);
    if (normalized == null) {
      setState(() {
        _duplicate = null;
        _isError = true;
        _status = 'Enter a DOI like 10.1000/182 or a doi.org link.';
      });
      return;
    }

    setState(() {
      _busy = true;
      _status = null;
      _isError = false;
      _duplicate = null;
    });

    try {
      final existing = await context.db.watchResearch('papers').first;
      final dup = findPaperByDoi(existing, normalized, excludeId: widget.excludePaperId);
      if (!mounted) return;
      if (dup != null) {
        setState(() {
          _busy = false;
          _duplicate = dup;
          _isError = false;
          _status = 'This paper is already in your list.';
        });
        return;
      }

      final meta = await fetchCrossrefPaper(normalized, client: widget.client);
      if (!mounted) return;
      final filled = widget.onFill(meta);
      setState(() {
        _busy = false;
        _isError = false;
        _status = filled == 0
            ? 'All matching fields are already filled.'
            : 'Filled $filled empty ${filled == 1 ? 'field' : 'fields'} from Crossref.';
      });
    } on CrossrefException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _isError = true;
        _status = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _isError = true;
        _status = 'Could not look up that DOI right now.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.raised,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Add by DOI',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.ink),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _doi,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) {
              if (!_busy) _lookup();
            },
            decoration: const InputDecoration(
              labelText: 'DOI or doi.org link',
              hintText: '10.1000/182 or https://doi.org/…',
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton(onPressed: _busy ? null : _lookup, child: Text(_busy ? 'Looking up…' : 'Look up')),
              if (_duplicate != null)
                OutlinedButton(onPressed: () => widget.onOpenExisting(_duplicate!), child: const Text('Open existing')),
            ],
          ),
          if (_status != null) ...[
            const SizedBox(height: 8),
            Text(_status!, style: TextStyle(fontSize: 13, color: _isError ? p.danger : p.muted, height: 1.35)),
          ],
          if (_duplicate != null && _duplicate!.title.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              _duplicate!.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: p.ink),
            ),
          ],
        ],
      ),
    );
  }
}

/// Copies a single paper formatted as BibTeX to the clipboard.
Future<void> copyPaperBibtex(BuildContext context, ResearchItem paper) async {
  final messenger = ScaffoldMessenger.of(context);
  final bib = paperToBibtex(paper);
  await Clipboard.setData(ClipboardData(text: bib));
  messenger.showOnly(const SnackBar(persist: false, content: Text('Copied BibTeX')));
}

/// Shows a calm flat sheet to copy all (or filtered) papers as BibTeX or save a `.bib` file.
Future<void> showExportBibtexSheet(BuildContext context, List<ResearchItem> papers, {String? filterLabel}) async {
  final messenger = ScaffoldMessenger.of(context);
  if (papers.isEmpty) {
    messenger.showOnly(const SnackBar(persist: false, content: Text('No papers to export yet')));
    return;
  }
  final bib = exportPapersToBibtex(papers);
  final count = papers.length;
  final label = filterLabel == null || filterLabel.isEmpty
      ? '$count ${count == 1 ? 'paper' : 'papers'}'
      : '$count matching ${count == 1 ? 'paper' : 'papers'} ($filterLabel)';

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) {
      final p = Palette.of(sheet);
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Export BibTeX',
                style: TextStyle(fontFamily: display, fontSize: 18, color: p.ink),
              ),
              const SizedBox(height: 4),
              Text(
                '$label · UTF-8 with Greek and accents kept as-is.',
                style: TextStyle(color: p.muted, fontSize: 13.5),
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: const Icon(Icons.copy_outlined),
                title: const Text('Copy BibTeX'),
                subtitle: const Text('Copy all entries to the clipboard'),
                onTap: () async {
                  Navigator.pop(sheet);
                  await Clipboard.setData(ClipboardData(text: bib));
                  messenger.showOnly(
                    SnackBar(
                      persist: false,
                      content: Text('Copied $count ${count == 1 ? 'paper' : 'papers'} as BibTeX'),
                    ),
                  );
                },
              ),
              Divider(height: 1, color: p.line),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: const Icon(Icons.save_alt_outlined),
                title: const Text('Save .bib file'),
                subtitle: const Text('Save as a UTF-8 BibTeX file'),
                onTap: () async {
                  Navigator.pop(sheet);
                  try {
                    final day = DateFormat('yyyy-MM-dd').format(DateTime.now());
                    final where = await FilePicker.saveFile(
                      dialogTitle: 'Save BibTeX file',
                      fileName: 'papers-$day.bib',
                      bytes: utf8.encode(bib),
                    );
                    messenger.showOnly(
                      SnackBar(
                        persist: false,
                        content: Text(
                          where == null ? 'Not saved' : 'Saved $count ${count == 1 ? 'paper' : 'papers'} to .bib',
                        ),
                      ),
                    );
                  } catch (e) {
                    messenger.showOnly(SnackBar(persist: false, content: Text('Could not save .bib file: $e')));
                  }
                },
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Imports a `.bib` file or pasted BibTeX text into Papers.
/// Shows a preview before anything is written, and pops with the inserted row IDs
/// so the caller can offer one Undo.
class BibtexImportPage extends StatefulWidget {
  const BibtexImportPage({super.key});

  @override
  State<BibtexImportPage> createState() => _BibtexImportPageState();
}

class _BibtexImportPageState extends State<BibtexImportPage> {
  final _paste = TextEditingController();
  BibtexImportPreview? _preview;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _paste.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    setState(() {
      _error = null;
      _preview = null;
    });
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      final f = files.firstOrNull;
      if (f == null) return;
      final text = utf8.decode(await f.xFile.readAsBytes(), allowMalformed: true);
      if (mounted) await _buildPreview(text);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not read that file.');
    }
  }

  Future<void> _buildPreview(String text) async {
    if (text.trim().isEmpty) {
      setState(() {
        _preview = null;
        _error = 'Paste BibTeX entries or choose a .bib file first.';
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _preview = null;
    });
    try {
      final existing = await context.db.watchResearch('papers').first;
      final preview = previewBibtexImport(text, existing);
      if (!mounted) return;
      if (preview.totalRead == 0) {
        setState(() {
          _busy = false;
          _error = preview.skippedCount > 0
              ? 'No valid BibTeX entries were found (${preview.skippedCount} skipped).'
              : 'No BibTeX entries found in that text.';
        });
        return;
      }
      setState(() {
        _busy = false;
        _preview = preview;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not read those BibTeX entries.';
        });
      }
    }
  }

  Future<void> _import() async {
    final pv = _preview;
    if (pv == null || pv.newEntries.isEmpty || _busy) return;
    setState(() => _busy = true);
    final db = context.db;
    final inserted = <int>[];
    try {
      for (final entry in pv.newEntries) {
        inserted.add(await db.saveResearch('papers', entry.fields));
      }
      if (!mounted) return;
      Navigator.pop(context, inserted);
    } catch (_) {
      // Roll back partially inserted rows if anything went wrong.
      for (final id in inserted) {
        await db.deleteResearch(id);
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not import those papers. Nothing was saved.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final pv = _preview;
    return Scaffold(
      appBar: HubBar(title: const Text('Import BibTeX')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 40 + MediaQuery.paddingOf(context).bottom),
        children: [
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          ContentWidth(
            child: Text(
              'Choose a .bib file or paste BibTeX entries below. You will see a short preview before anything is saved.',
              style: TextStyle(color: p.muted, height: 1.4),
            ),
          ),
          const SizedBox(height: 14),
          ContentWidth(
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy ? null : _pickFile,
                  icon: const Icon(Icons.file_open_outlined),
                  label: const Text('Choose .bib file'),
                ),
                FilledButton(onPressed: _busy ? null : () => _buildPreview(_paste.text), child: const Text('Preview')),
              ],
            ),
          ),
          const SizedBox(height: 14),
          ContentWidth(
            child: TextField(
              controller: _paste,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(
                labelText: 'Paste BibTeX',
                hintText: '@article{smith2024title, ...}',
                alignLabelWithHint: true,
              ),
            ),
          ),
          if (_error != null)
            ContentWidth(
              child: Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Text(_error!, style: TextStyle(color: p.danger)),
              ),
            ),
          if (pv != null) ...[
            const SizedBox(height: 18),
            ContentWidth(
              child: GroupSection(
                title: 'Preview',
                children: [
                  ListTile(
                    dense: true,
                    title: const Text('New papers'),
                    trailing: Text('${pv.newEntries.length}', style: TextStyle(color: p.ink)),
                  ),
                  ListTile(
                    dense: true,
                    title: const Text('Already in your list'),
                    trailing: Text('${pv.duplicateCount}', style: TextStyle(color: p.muted)),
                  ),
                  if (pv.skippedCount > 0)
                    ListTile(
                      dense: true,
                      title: const Text('Skipped (unreadable)'),
                      trailing: Text('${pv.skippedCount}', style: TextStyle(color: p.muted)),
                    ),
                ],
              ),
            ),
            if (pv.newEntries.isNotEmpty) ...[
              const SizedBox(height: 12),
              ContentWidth(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton(
                    onPressed: _busy ? null : _import,
                    child: Text('Import ${pv.newEntries.length} ${pv.newEntries.length == 1 ? 'paper' : 'papers'}'),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              ContentWidth(
                child: GroupSection(
                  title: 'Will be added',
                  children: [
                    for (final e in pv.newEntries.take(25))
                      ListTile(
                        dense: true,
                        title: Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          [
                            if ('${e.fields['authors'] ?? ''}'.isNotEmpty) '${e.fields['authors']}',
                            if ('${e.fields['year'] ?? ''}'.isNotEmpty) '${e.fields['year']}',
                          ].join(', '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.muted),
                        ),
                      ),
                    if (pv.newEntries.length > 25)
                      ListTile(
                        dense: true,
                        title: Text('And ${pv.newEntries.length - 25} more…', style: TextStyle(color: p.muted)),
                      ),
                  ],
                ),
              ),
            ] else
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text('Everything in this BibTeX is already in your list.', style: TextStyle(color: p.muted)),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
