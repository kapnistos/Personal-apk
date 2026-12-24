import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../shell/shell.dart' show aboveBar;

import 'package:intl/intl.dart' hide TextDirection;
import 'package:path_provider/path_provider.dart';

import '../../core/db/database.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'research_csv.dart';
import 'research_files.dart';
import 'research_schema.dart' show naturalCompare;
import 'research_store.dart';
import 'research_windows.dart';

import 'package:hub/core/snack.dart';

const testStatuses = ['Planned', 'Running', 'Done', 'Failed', 'Repeat needed'];
const defaultTeffTypes = ['Set (nominal)', 'Calculated (Arrhenius)', 'Measured', 'DSC / fictive'];

const _defaultParamsTemplate =
    'Test temperature, °C\nLoading mode\nStrain rate, 1/s\nSpecimen dimensions, mm\nConditioning';
const _defaultResultsTemplate = 'Yield stress, MPa\nStrain at yield, %\nStrain softening, MPa\nModulus, MPa';
const _defaultMachineTemplate = 'Load cell, kN\nControl mode\nCrosshead speed, mm/min\nData acquisition rate, Hz';
const _defaultChecklist = [
  'Specimen dimensions measured',
  'Chamber / fixture equilibrated',
  'Load cell zeroed',
  'Acquisition rate verified',
  'Data file saved',
];

const _curveLightPalette = [
  Color(0xFFC96442),
  Color(0xFF3D5A80),
  Color(0xFF4F7546),
  Color(0xFF7C6A8F),
  Color(0xFF8B6A2E),
  Color(0xFF29261B),
];

const _curveDarkPalette = [
  Color(0xFFD97757),
  Color(0xFF8FA9CC),
  Color(0xFFA3B897),
  Color(0xFFB7A6C9),
  Color(0xFFD8B878),
  Color(0xFFF0EEE6),
];

List<Color> _chartPalette(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? _curveDarkPalette : _curveLightPalette;

List<Map<String, dynamic>> parseTemplateLines(String raw) {
  final out = <Map<String, dynamic>>[];
  for (final line in raw.split('\n')) {
    var left = line.trim();
    if (left.isEmpty) continue;
    var def = '';
    final eq = left.indexOf('=');
    if (eq >= 0) {
      def = left.substring(eq + 1).trim();
      left = left.substring(0, eq).trim();
    }
    final comma = left.lastIndexOf(',');
    if (comma > 0) {
      out.add({'n': left.substring(0, comma).trim(), 'u': left.substring(comma + 1).trim(), 'v': def});
    } else {
      out.add({'n': left, 'u': '', 'v': def});
    }
  }
  return out;
}

List<Map<String, dynamic>> _readRowList(Object? raw) {
  if (raw is! List) return [];
  return [
    for (final item in raw)
      if (item is Map)
        {
          'n': '${item['n'] ?? ''}',
          'u': '${item['u'] ?? ''}',
          'v': '${item['v'] ?? ''}',
          if (item['c'] == true) 'c': true,
        },
  ];
}

List<Map<String, dynamic>> _mergeTemplateRows(List<Map<String, dynamic>> tpl, List<Map<String, dynamic>> old) {
  final out = <Map<String, dynamic>>[
    for (final p in tpl)
      () {
        final match = old.where((o) => o['n'] == p['n']).firstOrNull;
        return {'n': p['n'], 'u': p['u'], 'v': match != null ? '${match['v'] ?? ''}' : '${p['v'] ?? ''}'};
      }(),
  ];
  for (final o in old) {
    if (!tpl.any((p) => p['n'] == o['n']) && (o['c'] == true || '${o['v'] ?? ''}'.isNotEmpty)) {
      out.add({...o, 'c': true});
    }
  }
  return out;
}

String _nextTestCode(List<ResearchItem> existing) {
  var maxN = 0;
  final re = RegExp(r'(\d+)');
  for (final r in existing) {
    final m = researchFields(r);
    // A title only counts when it is a code itself: "Compression at 80 °C" is not test 80.
    final code = '${m['code'] ?? (RegExp(r'^[A-Za-z]{0,3}[- ]?\d+$').hasMatch(r.title.trim()) ? r.title : '')}';
    final match = re.firstMatch(code);
    if (match != null) {
      final n = int.tryParse(match.group(1)!) ?? 0;
      if (n > maxN) maxN = n;
    }
  }
  return 'T-${(maxN + 1).toString().padLeft(3, '0')}';
}

/// A named curve series for [ResearchCurveChart].
class CurveSeries {
  const CurveSeries({required this.label, required this.curve, required this.color, this.analysis});

  final String label;
  final ResearchCurve curve;
  final Color color;
  final CurveAnalysis? analysis;
}

/// Interactive `CustomPainter` curve chart supporting single-curve markers
/// (peak/yield and post-yield softening minimum) and multi-curve comparison.
class ResearchCurveChart extends StatefulWidget {
  const ResearchCurveChart({super.key, required this.series, this.height = 240, this.showMarkers = true});

  final List<CurveSeries> series;
  final double height;
  final bool showMarkers;

  @override
  State<ResearchCurveChart> createState() => _ResearchCurveChartState();
}

class _ResearchCurveChartState extends State<ResearchCurveChart> {
  double? _hoverX;

  void _updateHover(Offset local, double width) {
    if (widget.series.isEmpty) return;
    final bounds = _ChartBounds.fromSeries(widget.series);
    final left = width < 380 ? 44.0 : 54.0;
    const right = 14.0;
    final plotW = math.max(1.0, width - left - right);
    final frac = ((local.dx - left) / plotW).clamp(0.0, 1.0);
    setState(() => _hoverX = bounds.xMin + frac * (bounds.xMax - bounds.xMin));
  }

  void _clearHover() {
    if (_hoverX != null) setState(() => _hoverX = null);
  }

  String _readout() {
    if (_hoverX == null || widget.series.isEmpty) return '';
    final hx = _hoverX!;
    final parts = <String>[];
    for (final s in widget.series.take(4)) {
      final idx = _nearestXIndex(s.curve.x, hx);
      if (idx >= 0) {
        parts.add('${s.label}: (${formatCsvNum(s.curve.x[idx], 4)}, ${formatCsvNum(s.curve.y[idx], 4)})');
      }
    }
    if (widget.series.length > 4) parts.add('+${widget.series.length - 4} more');
    return parts.join('  ·  ');
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final nonEmpty = widget.series.where((s) => !s.curve.isEmpty).toList();
    if (nonEmpty.isEmpty) return const SizedBox.shrink();
    final readout = _readout();
    final xLabel = nonEmpty.first.curve.xName;
    final yLabel = nonEmpty.first.curve.yName;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 20,
          child: Text(
            readout.isEmpty ? '$yLabel vs $xLabel (touch or drag to inspect)' : readout,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: readout.isEmpty ? p.muted : p.ink),
          ),
        ),
        const SizedBox(height: 4),
        LayoutBuilder(
          builder: (context, box) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _updateHover(d.localPosition, box.maxWidth),
            onTapUp: (_) => _clearHover(),
            onTapCancel: _clearHover,
            onHorizontalDragStart: (d) => _updateHover(d.localPosition, box.maxWidth),
            onHorizontalDragUpdate: (d) => _updateHover(d.localPosition, box.maxWidth),
            onHorizontalDragEnd: (_) => _clearHover(),
            onHorizontalDragCancel: _clearHover,
            child: Semantics(
              label: 'Curve chart of the selected series. Touch and drag to read a value.',
              image: true,
              child: CustomPaint(
                size: Size(box.maxWidth, widget.height),
                painter: _CurvePainter(
                  series: nonEmpty,
                  hoverX: _hoverX,
                  showMarkers: widget.showMarkers && nonEmpty.length == 1,
                  line: p.line,
                  muted: p.muted,
                  ink: p.ink,
                  surface: p.surface,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

int _nearestXIndex(List<double> xs, double target) {
  if (xs.isEmpty) return -1;
  var best = 0;
  var bestDist = (xs[0] - target).abs();
  for (var i = 1; i < xs.length; i++) {
    final d = (xs[i] - target).abs();
    if (d < bestDist) {
      best = i;
      bestDist = d;
    }
  }
  return best;
}

class _ChartBounds {
  const _ChartBounds(this.xMin, this.xMax, this.yMin, this.yMax);
  final double xMin, xMax, yMin, yMax;

  factory _ChartBounds.fromSeries(List<CurveSeries> series) {
    var x0 = double.infinity;
    var x1 = double.negativeInfinity;
    var y0 = 0.0;
    var y1 = double.negativeInfinity;
    for (final s in series) {
      for (final x in s.curve.x) {
        if (x < x0) x0 = x;
        if (x > x1) x1 = x;
      }
      for (final y in s.curve.y) {
        if (y < y0) y0 = y;
        if (y > y1) y1 = y;
      }
    }
    if (!x0.isFinite || !x1.isFinite) {
      x0 = 0;
      x1 = 1;
    }
    if (!y1.isFinite) y1 = 1;
    if (x1 <= x0) x1 = x0 + 1;
    if (y1 <= y0) y1 = y0 + 1;
    y1 += (y1 - y0) * 0.06;
    return _ChartBounds(x0, x1, y0, y1);
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter({
    required this.series,
    required this.hoverX,
    required this.showMarkers,
    required this.line,
    required this.muted,
    required this.ink,
    required this.surface,
  });

  final List<CurveSeries> series;
  final double? hoverX;
  final bool showMarkers;
  final Color line;
  final Color muted;
  final Color ink;
  final Color surface;

  static List<double> _ticks(double a, double b) {
    final raw = (b - a) / 4;
    if (raw <= 0 || !raw.isFinite) return [a, b];
    final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final step = [1.0, 2.0, 2.5, 5.0, 10.0].map((k) => k * mag).firstWhere((k) => k >= raw, orElse: () => raw);
    final out = <double>[];
    for (var v = (a / step).ceil() * step; v <= b + step * 1e-6; v += step) {
      out.add(double.parse(v.toStringAsFixed(6)));
    }
    return out;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = _ChartBounds.fromSeries(series);
    final left = size.width < 380 ? 44.0 : 54.0;
    const right = 14.0;
    const top = 10.0;
    const bottom = 26.0;
    final plotW = math.max(1.0, size.width - left - right);
    final plotH = math.max(1.0, size.height - top - bottom);

    double mapX(double v) => left + plotW * (v - bounds.xMin) / (bounds.xMax - bounds.xMin);
    double mapY(double v) => top + plotH * (1 - (v - bounds.yMin) / (bounds.yMax - bounds.yMin));

    final gridPaint = Paint()
      ..color = line
      ..strokeWidth = 1;
    final axisStyle = TextStyle(
      fontFamily: 'Inter',
      fontSize: 11,
      color: muted,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    for (final v in _ticks(bounds.yMin, bounds.yMax)) {
      final y = mapY(v);
      if (y < top - 1 || y > top + plotH + 1) continue;
      canvas.drawLine(Offset(left, y), Offset(size.width - right, y), gridPaint);
      final tp = TextPainter(
        text: TextSpan(text: formatCsvNum(v, 4), style: axisStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(left - tp.width - 6, y - tp.height / 2));
    }

    for (final v in _ticks(bounds.xMin, bounds.xMax)) {
      final x = mapX(v);
      if (x < left - 1 || x > size.width - right + 1) continue;
      final tp = TextPainter(
        text: TextSpan(text: formatCsvNum(v, 4), style: axisStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset((x - tp.width / 2).clamp(left, size.width - tp.width), size.height - bottom + 6));
    }

    // Curves (min-max bucket downsampling preserves peaks/valleys at 60fps).
    for (final s in series) {
      final raw = [for (var i = 0; i < s.curve.length; i++) (s.curve.x[i], s.curve.y[i])];
      final pts = downsampleCurvePoints(raw, maxPoints: math.max(300, plotW.round() * 3));
      final path = Path();
      for (var i = 0; i < pts.length; i++) {
        final pt = Offset(mapX(pts[i].$1), mapY(pts[i].$2));
        if (i == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      final paint = Paint()
        ..color = s.color.withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeJoin = StrokeJoin.round;
      canvas.drawPath(path, paint);
    }

    // Yield / softening markers on single curve
    if (showMarkers && series.first.analysis != null) {
      final a = series.first.analysis!;
      final markPaint = Paint()
        ..color = ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8;
      canvas.drawCircle(Offset(mapX(a.peakX), mapY(a.peak)), 5, markPaint);
      if (a.softening > 0) {
        final softPaint = Paint()
          ..color = ink.withValues(alpha: 0.7)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5;
        canvas.drawCircle(Offset(mapX(a.lowX), mapY(a.low)), 5, softPaint);
      }
    }

    // Touch / drag crosshair
    if (hoverX != null) {
      final hx = mapX(hoverX!);
      canvas.drawLine(
        Offset(hx, top),
        Offset(hx, top + plotH),
        Paint()
          ..color = ink.withValues(alpha: 0.35)
          ..strokeWidth = 1.2,
      );
      for (final s in series) {
        final idx = _nearestXIndex(s.curve.x, hoverX!);
        if (idx >= 0) {
          final pt = Offset(mapX(s.curve.x[idx]), mapY(s.curve.y[idx]));
          canvas.drawCircle(pt, 4.5, Paint()..color = surface);
          canvas.drawCircle(pt, 3.5, Paint()..color = s.color);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CurvePainter old) =>
      old.hoverX != hoverX ||
      old.series != series ||
      old.showMarkers != showMarkers ||
      old.line != line ||
      old.ink != ink;
}

/// Preserves endpoints and per-bucket Y extrema (min and max) so yield peaks and
/// softening valleys remain sharp while large CSV curves stay 60fps.
List<(double, double)> downsampleCurvePoints(List<(double, double)> pts, {int maxPoints = 1200}) {
  if (pts.length <= maxPoints || maxPoints < 4) return pts;
  final buckets = ((maxPoints - 2) / 2).floor().clamp(1, pts.length - 2);
  final out = <(double, double)>[pts.first];
  final innerCount = pts.length - 2;
  for (var b = 0; b < buckets; b++) {
    final start = 1 + (b * innerCount) ~/ buckets;
    final end = 1 + ((b + 1) * innerCount) ~/ buckets;
    if (start >= end) continue;
    var minIdx = start;
    var maxIdx = start;
    var minY = pts[start].$2;
    var maxY = minY;
    for (var i = start + 1; i < end; i++) {
      final y = pts[i].$2;
      if (y < minY) {
        minY = y;
        minIdx = i;
      }
      if (y > maxY) {
        maxY = y;
        maxIdx = i;
      }
    }
    if (minIdx == maxIdx) {
      out.add(pts[minIdx]);
    } else if (minIdx < maxIdx) {
      out.add(pts[minIdx]);
      out.add(pts[maxIdx]);
    } else {
      out.add(pts[maxIdx]);
      out.add(pts[minIdx]);
    }
  }
  out.add(pts.last);
  return out;
}

enum _TestSort { newest, code, title, status }

/// Tests list & comparison view stored in `research_items` (`section: 'tests'`).
class ResearchTestsPage extends StatefulWidget {
  const ResearchTestsPage({super.key});

  @override
  State<ResearchTestsPage> createState() => _ResearchTestsPageState();
}

class _ResearchTestsPageState extends State<ResearchTestsPage> {
  bool _compareMode = false;
  final _search = TextEditingController();
  String _statusFilter = '';
  String _typeFilter = '';
  _TestSort _sort = _TestSort.newest;
  List<Map<String, dynamic>> _types = const [];
  List<Map<String, dynamic>> _machines = const [];

  @override
  void initState() {
    super.initState();
    _loadMeta();
  }

  Future<void> _loadMeta() async {
    final db = context.db;
    final t = await db.readResearchMeta(metaTypes);
    final m = await db.readResearchMeta(metaMachines);
    if (!mounted) return;
    setState(() {
      _types = _metaList(t);
      _machines = _metaList(m);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _typeName(String idOrName) {
    if (idOrName.isEmpty) return '';
    for (final t in _types) {
      if ('${t['id']}' == idOrName || '${t['name']}' == idOrName) return '${t['name'] ?? idOrName}';
    }
    return idOrName;
  }

  String _machineName(String idOrName) {
    if (idOrName.isEmpty) return '';
    for (final m in _machines) {
      if ('${m['id']}' == idOrName || '${m['name']}' == idOrName) return '${m['name'] ?? idOrName}';
    }
    return idOrName;
  }

  Future<void> _openEditor([ResearchItem? row, List<ResearchItem> allTests = const []]) async {
    await openTestEditor(context, row: row, allTests: allTests);
    if (mounted) await _loadMeta();
  }

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    return WatchBuilder<List<ResearchItem>>(
      watch: () => db.watchResearch('tests'),
      builder: (context, snap) {
        final rows = snap.data ?? const <ResearchItem>[];
        return Scaffold(
          appBar: HubBar(
            title: const Text('Tests'),
            actions: [
              IconButton(
                tooltip: 'Specimen types & machines',
                icon: const Icon(Icons.tune_rounded),
                onPressed: () async {
                  await _openMetaManager(context, db);
                  if (mounted) await _loadMeta();
                },
              ),
            ],
          ),
          floatingActionButton: _compareMode
              ? null
              : aboveBar(
                  FloatingActionButton(
                    tooltip: 'New test',
                    onPressed: () => _openEditor(null, rows),
                    child: const Icon(Icons.add_rounded),
                  ),
                ),
          body: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: ContentWidth(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: PillToggle<bool>(
                      dense: true,
                      options: const [(false, 'All tests'), (true, 'Compare & curves')],
                      value: _compareMode,
                      onChanged: (v) => setState(() => _compareMode = v),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: _compareMode
                    ? _TestCompareView(
                        rows: rows,
                        types: _types,
                        typeName: _typeName,
                        onOpenTest: (r) => _openEditor(r, rows),
                      )
                    : _buildTestsList(context, rows, p),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _cycleStatus(BuildContext context, ResearchItem row, Map<String, dynamic> fields) async {
    const cycle = ['Planned', 'Running', 'Done'];
    final cur = '${fields['status'] ?? 'Planned'}';
    final next = cycle[(cycle.indexOf(cur) + 1) % cycle.length];
    HapticFeedback.selectionClick();
    final db = context.db;
    await db.saveResearch('tests', {...fields, 'status': next}, id: row.id);
    // Planned and Running come round again with a tap. These would have to be found in the form.
    if (context.mounted && !const ['Planned', 'Running'].contains(cur)) {
      showUndo(context, 'Status changed from $cur to $next', () => db.update(db.researchItems).replace(row));
    }
  }

  Widget _buildTestsList(BuildContext context, List<ResearchItem> rows, Palette p) {
    final q = _search.text.trim().toLowerCase();
    final fieldsById = <int, Map<String, dynamic>>{for (final r in rows) r.id: researchFields(r)};
    final filtered =
        rows.where((r) {
          final m = fieldsById[r.id]!;
          final st = '${m['status'] ?? 'Planned'}';
          final ty = '${m['specimenType'] ?? m['type'] ?? ''}';
          if (_statusFilter.isNotEmpty && st != _statusFilter) return false;
          if (_typeFilter.isNotEmpty && ty != _typeFilter) return false;
          if (q.isEmpty) return true;
          final hay = [
            r.title,
            m['code'],
            m['specimen'],
            m['condition'],
            _typeName(ty),
            m['obs'],
            m['concl'],
          ].join(' ').toLowerCase();
          return hay.contains(q);
        }).toList()..sort((a, b) {
          final am = fieldsById[a.id]!;
          final bm = fieldsById[b.id]!;
          switch (_sort) {
            case _TestSort.newest:
              final dc = '${bm['date'] ?? ''}'.compareTo('${am['date'] ?? ''}');
              if (dc != 0) return dc;
              return naturalCompare('${bm['code'] ?? b.title}', '${am['code'] ?? a.title}');
            case _TestSort.code:
              return naturalCompare('${am['code'] ?? a.title}', '${bm['code'] ?? b.title}');
            case _TestSort.title:
              return a.title.toLowerCase().compareTo(b.title.toLowerCase());
            case _TestSort.status:
              final sc = '${am['status'] ?? 'Planned'}'.compareTo('${bm['status'] ?? 'Planned'}');
              if (sc != 0) return sc;
              return '${bm['date'] ?? ''}'.compareTo('${am['date'] ?? ''}');
          }
        });

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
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
                          hintText: 'Search code, title, specimen, notes',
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
                    const SizedBox(width: 8),
                    PopupMenuButton<_TestSort>(
                      tooltip: 'Sort tests',
                      initialValue: _sort,
                      onSelected: (v) => setState(() => _sort = v),
                      icon: const Icon(Icons.sort_rounded),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: _TestSort.newest, child: Text('Newest first')),
                        PopupMenuItem(value: _TestSort.code, child: Text('By code')),
                        PopupMenuItem(value: _TestSort.title, child: Text('By title')),
                        PopupMenuItem(value: _TestSort.status, child: Text('By status')),
                      ],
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
                        selected: _statusFilter.isEmpty,
                        onSelected: (_) => setState(() => _statusFilter = ''),
                      ),
                      for (final st in testStatuses) ...[
                        const SizedBox(width: 6),
                        FilterChip(
                          label: Text(st),
                          selected: _statusFilter == st,
                          onSelected: (_) => setState(() => _statusFilter = _statusFilter == st ? '' : st),
                        ),
                      ],
                      if (_types.isNotEmpty) ...[
                        const SizedBox(width: 10),
                        for (final t in _types) ...[
                          FilterChip(
                            label: Text('${t['name']}'),
                            selected: _typeFilter == '${t['id']}',
                            onSelected: (_) =>
                                setState(() => _typeFilter = _typeFilter == '${t['id']}' ? '' : '${t['id']}'),
                          ),
                          const SizedBox(width: 6),
                        ],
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
                  icon: Icons.science_outlined,
                  title: rows.isEmpty ? 'No tests logged yet' : 'No matching tests',
                  message: rows.isEmpty
                      ? 'Log experiments with parameters, results, raw CSV curves and file attachments.'
                      : 'Try clearing the search or filters.',
                  action: rows.isEmpty
                      ? FilledButton.icon(
                          onPressed: () => _openEditor(null, rows),
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('New test'),
                        )
                      : null,
                )
              : ListView.separated(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 120 + MediaQuery.paddingOf(context).bottom),
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => ContentWidth(child: Divider(height: 1, color: p.line)),
                  itemBuilder: (context, i) {
                    final row = filtered[i];
                    final m = fieldsById[row.id]!;
                    final code = '${m['code'] ?? ''}'.trim();
                    final status = '${m['status'] ?? 'Planned'}';
                    final typeLabel = _typeName('${m['specimenType'] ?? m['type'] ?? ''}');
                    final machLabel = _machineName('${m['machine'] ?? ''}');
                    final teff = '${m['effectiveTemp'] ?? m['teff'] ?? ''}'.trim();
                    final attachments = (m['attachments'] as List?) ?? (m['files'] as List?) ?? const [];
                    final results = _readRowList(m['results']).where((r) => '${r['v'] ?? ''}'.isNotEmpty).take(3);

                    final metaParts = [
                      if (typeLabel.isNotEmpty) typeLabel,
                      if ('${m['date'] ?? ''}'.isNotEmpty) '${m['date']}',
                      if (machLabel.isNotEmpty) machLabel,
                      if (teff.isNotEmpty) 'Teff $teff °C',
                      if (m['curve'] is Map) hasOutdatedResults(row) ? 'Curve: results to check' : 'Curve',
                      if (attachments.isNotEmpty) '${attachments.length} ${attachments.length == 1 ? 'file' : 'files'}',
                    ];
                    final resultLine = [
                      for (final r in results)
                        '${r['n']}: ${r['v']}${'${r['u'] ?? ''}'.isNotEmpty ? ' ${r['u']}' : ''}',
                    ].join(' · ');

                    return ContentWidth(
                      child: Press(
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                          title: Text(
                            code.isNotEmpty && row.title != code
                                ? '$code · ${row.title.isEmpty ? 'Untitled' : row.title}'
                                : (row.title.isEmpty ? 'Untitled test' : row.title),
                            style: const TextStyle(fontFamily: display, fontSize: 16.5),
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (metaParts.isNotEmpty)
                                Text(metaParts.join(' · '), style: TextStyle(color: p.muted, fontSize: 13)),
                              if (resultLine.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(resultLine, style: TextStyle(color: p.ink, fontSize: 12.5)),
                                ),
                            ],
                          ),
                          trailing: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () => _cycleStatus(context, row, m),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: p.raised,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: p.line),
                              ),
                              child: Text(
                                status,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: status == 'Done'
                                      ? p.positive
                                      : status == 'Failed'
                                      ? p.danger
                                      : p.muted,
                                ),
                              ),
                            ),
                          ),
                          onTap: () => _openEditor(row, rows),
                          onLongPress: () => _deleteTest(context, row),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Future<void> _deleteTest(BuildContext context, ResearchItem row) async {
    final db = context.db;
    await db.deleteResearch(row.id);
    if (context.mounted) showUndo(context, 'Deleted test', () => db.restoreResearch(row));
  }
}

/// [attachments] with the CSV file just read. The same file again adds nothing. A newer one of the same name is added
/// beside the first: neither the old raw data nor the new is lost.
Future<List<Map<String, dynamic>>> attachCsv(
  List<Map<String, dynamic>> attachments, {
  required String testKey,
  required String fileName,
  required Uint8List bytes,
  Directory? baseDir,
}) async {
  for (final a in attachments) {
    if (a['size'] != bytes.length) continue;
    final file = await resolveResearchFile(a['relPath'] as String?, baseDir: baseDir);
    if (file != null && listEquals(await file.readAsBytes(), bytes)) return attachments;
  }
  final dot = fileName.lastIndexOf('.');
  final (stem, ext) = dot > 0 ? (fileName.substring(0, dot), fileName.substring(dot)) : (fileName, '');
  var name = fileName;
  for (var n = 2; attachments.any((a) => a['name'] == name); n++) {
    name = '$stem ($n)$ext';
  }
  return [
    ...attachments,
    await saveTestAttachmentBytes(testKey: testKey, fileName: name, bytes: bytes, baseDir: baseDir),
  ];
}

/// Opens a test, or a new one, with the owner's specimen types and machines: without them the form has no pickers and
/// a new test starts from the general template instead of the type's own.
Future<void> openTestEditor(BuildContext context, {ResearchItem? row, List<ResearchItem> allTests = const []}) async {
  final db = context.db;
  final types = _metaList(await db.readResearchMeta(metaTypes));
  final machines = _metaList(await db.readResearchMeta(metaMachines));
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => TestEditorPage(row: row, allTests: allTests, types: types, machines: machines),
    ),
  );
}

List<Map<String, dynamic>> _metaList(Object? raw) => [
  if (raw is List)
    for (final e in raw)
      if (e is Map) e.cast<String, dynamic>(),
];

/// Create/edit screen for one test record (`section: 'tests'`).
class TestEditorPage extends StatefulWidget {
  const TestEditorPage({
    super.key,
    this.row,
    this.allTests = const [],
    this.types = const [],
    this.machines = const [],
    this.duplicateFrom,
  });

  final ResearchItem? row;
  final List<ResearchItem> allTests;
  final List<Map<String, dynamic>> types;
  final List<Map<String, dynamic>> machines;
  final Map<String, dynamic>? duplicateFrom;

  @override
  State<TestEditorPage> createState() => _TestEditorPageState();
}

class _TestEditorPageState extends State<TestEditorPage> with WidgetsBindingObserver {
  late String _testKey;
  late TextEditingController _code;
  late TextEditingController _title;
  late TextEditingController _specimen;
  late TextEditingController _condition;
  late TextEditingController _plan;
  late TextEditingController _roomT;
  late TextEditingController _rh;
  late TextEditingController _teff;
  late TextEditingController _shiftC;
  late TextEditingController _strainRate;
  late TextEditingController _refRate;
  late TextEditingController _activationKj;
  late TextEditingController _obs;
  late TextEditingController _concl;

  String _date = '';
  String _status = 'Planned';
  String _specimenType = '';
  String _machine = '';
  String _teffType = defaultTeffTypes.first;
  bool _teffAuto = false;

  late List<Map<String, dynamic>> _params;
  late List<Map<String, dynamic>> _results;
  late List<Map<String, dynamic>> _mopts;
  late Set<String> _checked;
  late List<Map<String, dynamic>> _attachments;
  ResearchCurve? _curve;
  CurveAnalysis? _curveSummary;

  /// The summary as it was stored with the test. It says which results an earlier Auto-fill wrote, so it stays until
  /// they are filled in again.
  CurveAnalysis? _savedSummary;
  String? _rawCsv;

  // Staging area when importing CSV before picking columns
  ParsedCsv? _pendingCsv;
  String _pendingCsvFile = '';

  /// Its text, kept with the test only once its curve is plotted: after Cancel the old curve keeps its own data.
  String? _pendingRaw;
  int _pendingX = 0;
  int _pendingY = 1;

  List<String> _checklistItems = _defaultChecklist;
  List<String> _teffTypes = defaultTeffTypes;
  List<String> _annealBatches = const [];
  Map<String, dynamic> _extraFields = const {};
  bool _busy = false;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final src = widget.duplicateFrom ?? (widget.row != null ? researchFields(widget.row!) : null);
    _testKey = widget.row != null ? 'test-${widget.row!.id}' : newResearchUid('t');

    final defaultCode = _nextTestCode(widget.allTests);
    _code = TextEditingController(text: widget.duplicateFrom != null ? defaultCode : '${src?['code'] ?? defaultCode}');
    _title = TextEditingController(text: '${src?['title'] ?? ''}');
    _specimen = TextEditingController(text: '${src?['specimen'] ?? ''}');
    _condition = TextEditingController(text: '${src?['condition'] ?? ''}');
    _plan = TextEditingController(text: '${src?['plan'] ?? ''}');
    _roomT = TextEditingController(text: '${src?['roomT'] ?? ''}');
    _rh = TextEditingController(text: '${src?['rh'] ?? ''}');
    _teff = TextEditingController(text: '${src?['effectiveTemp'] ?? src?['teff'] ?? ''}');
    _shiftC = TextEditingController(text: '${src?['tempShift'] ?? ''}');
    _strainRate = TextEditingController(text: '${src?['strainRate'] ?? ''}');
    _refRate = TextEditingController(text: '${src?['refStrainRate'] ?? ''}');
    _activationKj = TextEditingController(text: '${src?['activationKj'] ?? ''}');
    _obs = TextEditingController(text: widget.duplicateFrom != null ? '' : '${src?['obs'] ?? ''}');
    _concl = TextEditingController(text: widget.duplicateFrom != null ? '' : '${src?['concl'] ?? ''}');

    _date = widget.duplicateFrom != null ? today : '${src?['date'] ?? today}';
    _status = widget.duplicateFrom != null ? 'Planned' : '${src?['status'] ?? 'Planned'}';
    if (!testStatuses.contains(_status)) _status = 'Planned';

    _specimenType =
        '${src?['specimenType'] ?? src?['type'] ?? (widget.types.isNotEmpty ? widget.types.first['id'] : '')}';
    _machine = '${src?['machine'] ?? (widget.machines.isNotEmpty ? widget.machines.first['id'] : '')}';
    _teffAuto = src?['effectiveTempAuto'] == true;
    final rawTeffType = '${src?['teffType'] ?? ''}';
    _teffType = rawTeffType.isNotEmpty ? rawTeffType : defaultTeffTypes.first;

    _params = _readRowList(src?['parameters'] ?? src?['params']);
    _results = _readRowList(src?['results']);
    if (widget.duplicateFrom != null) {
      for (final r in _results) {
        r['v'] = '';
      }
    }
    // After both lists are read: the template fills in either.
    if (_params.isEmpty) _applyTypeTemplate(_specimenType);
    if (_results.isEmpty) _results = parseTemplateLines(_defaultResultsTemplate);

    _mopts = _readRowList(src?['machineOptions'] ?? src?['mopts']);
    if (_mopts.isEmpty) _applyMachineTemplate(_machine);

    final rawChecks = src?['checklist'] ?? src?['checks'];
    _checked = rawChecks is List ? rawChecks.map((e) => '$e').toSet() : <String>{};

    if (widget.duplicateFrom != null) {
      _attachments = [];
      _curve = null;
      _curveSummary = null;
      _rawCsv = null;
    } else {
      final rawAtt = (src?['attachments'] as List?) ?? (src?['files'] as List?) ?? const [];
      _attachments = rawAtt.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
      _curve = ResearchCurve.fromJson(src?['curve']);
      _curveSummary = _curve != null ? analyzeResearchCurve(_curve!) : null;
      _savedSummary = CurveAnalysis.fromJson(src?['curveSummary']) ?? _curveSummary;
      _rawCsv = src?['rawCsv'] as String?;
    }

    if (src != null) {
      const known = {
        'code',
        'title',
        'specimen',
        'condition',
        'plan',
        'roomT',
        'rh',
        'effectiveTemp',
        'teff',
        'effectiveTempAuto',
        'teffType',
        'tempShift',
        'strainRate',
        'refStrainRate',
        'activationKj',
        'obs',
        'concl',
        'date',
        'status',
        'specimenType',
        'type',
        'machine',
        'parameters',
        'params',
        'results',
        'machineOptions',
        'mopts',
        'checklist',
        'checks',
        'attachments',
        'files',
        'curve',
        'curveSummary',
        'rawCsv',
      };
      _extraFields = {
        for (final e in src.entries)
          if (!known.contains(e.key)) e.key: e.value,
      };
    }

    _opened = _now();
    WidgetsBinding.instance.addObserver(this);
    _loadProjectMeta();
  }

  late final _keeper = ResearchKeeper('tests', widget.row?.id);

  /// The form as it was opened or last saved, to tell whether anything was changed.
  late String _opened;
  String _now() => jsonEncode(_collect());

  /// Keeps what was typed when the page is left with Back or the app goes to the background. A test that was only
  /// looked at is not saved: that would count as an edit and win from a real one on another device.
  void _keep() {
    final now = _now();
    if (_saved || now == _opened) return;
    _opened = now;
    final data = _collect();
    if ('${data['title']}'.isEmpty) {
      data['title'] = (widget.row?.title ?? '').isEmpty ? 'Untitled test' : widget.row!.title;
    }
    unawaited(_keeper.save(_db, data));
  }

  late AppDatabase _db;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _db = context.db;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) _keep();
  }

  Future<void> _loadProjectMeta() async {
    final db = context.db;
    final profile = await db.readResearchMeta(metaProfile);
    final batches = [for (final r in await db.watchResearch('anneal').first) r.title];
    if (!mounted) return;
    final untouched = _now() == _opened;
    setState(() {
      _annealBatches = batches;
      if (profile is Map) {
        final cl = '${profile['checklist'] ?? ''}'.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
        if (cl.isNotEmpty) _checklistItems = cl;
        final tt = '${profile['teffTypes'] ?? ''}'.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
        if (tt.isNotEmpty) {
          _teffTypes = tt;
          if (!_teffTypes.contains(_teffType)) _teffType = _teffTypes.first;
        }
      }
    });
    if (untouched) _opened = _now();
  }

  void _applyTypeTemplate(String typeId) {
    final ty = widget.types.where((t) => '${t['id']}' == typeId).firstOrNull;
    final pTpl = parseTemplateLines('${ty?['params'] ?? _defaultParamsTemplate}');
    final rTpl = parseTemplateLines('${ty?['results'] ?? _defaultResultsTemplate}');
    _params = _mergeTemplateRows(pTpl, _params);
    _results = _mergeTemplateRows(rTpl, _results);
  }

  void _applyMachineTemplate(String machineId) {
    final mc = widget.machines.where((m) => '${m['id']}' == machineId).firstOrNull;
    final mTpl = parseTemplateLines('${mc?['options'] ?? _defaultMachineTemplate}');
    _mopts = _mergeTemplateRows(mTpl, _mopts);
  }

  /// T_eff as this form gives it now, or empty.
  String _workedOutTeff() {
    // The test temperature, also when an annealing or room temperature is listed before it.
    final other = RegExp(r'anneal|\bag(e|ed|eing|ing)\b|mou?ld|process|melt|glass|storage|dry|condition');
    final room = RegExp('room|ambient');
    final temps = [
      for (final p in _params)
        if ('${p['n']}'.toLowerCase() case final n when n.contains('temperature') || n.contains('test temp')) (n, p),
    ];
    final tempRow =
        (temps.where((t) => t.$1.contains('test temp')).firstOrNull ??
                temps.where((t) => !other.hasMatch(t.$1) && !room.hasMatch(t.$1)).firstOrNull ??
                temps.where((t) => !other.hasMatch(t.$1)).firstOrNull)
            ?.$2;
    var testT = parseResearchNum(tempRow?['v']);
    if (testT != null && RegExp(r'^\W*(K|[Kk]elvin)\W*$').hasMatch('${tempRow?['u']}')) testT -= 273.15;
    final rate = parseResearchNum(_strainRate.text);
    final ref = parseResearchNum(_refRate.text);
    final eaKj = parseResearchNum(_activationKj.text);
    final shift = parseResearchNum(_shiftC.text);
    final computed = computeEffectiveTemp(
      testTempC: testT,
      strainRate: rate,
      refStrainRate: ref,
      activationEnergyJ: eaKj != null ? eaKj * 1000 : null,
      shiftC: shift,
    );
    return computed == null ? '' : formatCsvNum(computed, 4);
  }

  void _recomputeAutoTeff() {
    // Without a test temperature the last answer belongs to nothing on this form any more.
    if (_teffAuto) _teff.text = _workedOutTeff();
  }

  /// What T_eff was worked out from, and whether the saved one still agrees.
  String _teffHelp() {
    final now = _workedOutTeff();
    final saved = parseResearchNum(_teff.text), value = parseResearchNum(now);
    if (saved != null && value != null && (saved - value).abs() > 0.05 + value.abs() * 0.0005) {
      return 'Saved. Works out to $now °C now';
    }
    double? n(TextEditingController c) => switch (parseResearchNum(c.text)) {
      final v? when v > 0 => v,
      _ => null,
    };
    return n(_strainRate) != null && n(_refRate) != null && n(_activationKj) != null
        ? 'From test temperature and rates; the offset is not used'
        : 'From test temperature and offset';
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _code.dispose();
    _title.dispose();
    _specimen.dispose();
    _condition.dispose();
    _plan.dispose();
    _roomT.dispose();
    _rh.dispose();
    _teff.dispose();
    _shiftC.dispose();
    _strainRate.dispose();
    _refRate.dispose();
    _activationKj.dispose();
    _obs.dispose();
    _concl.dispose();
    super.dispose();
  }

  Map<String, dynamic> _collect() {
    final code = _code.text.trim();
    final title = _title.text.trim();
    return {
      ..._extraFields,
      'code': code,
      'title': title.isNotEmpty ? title : code,
      'date': _date,
      'status': _status,
      if (_specimenType.isNotEmpty) 'specimenType': _specimenType,
      if (_machine.isNotEmpty) 'machine': _machine,
      'specimen': _specimen.text.trim(),
      'condition': _condition.text.trim(),
      'plan': _plan.text.trim(),
      'roomT': _roomT.text.trim(),
      'rh': _rh.text.trim(),
      'effectiveTemp': _teff.text.trim(),
      'effectiveTempAuto': _teffAuto,
      'teffType': _teffType,
      'tempShift': _shiftC.text.trim(),
      'strainRate': _strainRate.text.trim(),
      'refStrainRate': _refRate.text.trim(),
      'activationKj': _activationKj.text.trim(),
      'parameters': _params,
      'results': _results,
      'machineOptions': _mopts,
      'checklist': _checked.toList(),
      if (_rawCsv != null && _rawCsv!.isNotEmpty) 'rawCsv': _rawCsv,
      if (_curve != null) 'curve': _curve!.toJson(),
      if (_savedSummary != null) 'curveSummary': _savedSummary!.toJson(),
      'attachments': _attachments,
      'obs': _obs.text.trim(),
      'concl': _concl.text.trim(),
    };
  }

  Future<void> _save() async {
    final data = _collect();
    if ('${data['code']}'.isEmpty && '${data['title']}'.isEmpty) {
      ScaffoldMessenger.of(context)
          .showOnly(const SnackBar(persist: false, content: Text('Give the test a code or title')));
      return;
    }
    // A second tap while it saves would close the page underneath as well.
    if (_saved) return;
    _saved = true;
    try {
      await _keeper.save(_db, data);
    } catch (_) {
      _saved = false;
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showOnly(const SnackBar(persist: false, content: Text('Could not save this test. Try again.')));
      }
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  static const _csvMaxBytes = 60 * 1024 * 1024;

  static String _why(Object e) => e is FormatException ? e.message : '$e';

  Future<void> _pickCsvFile() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      final f = files.firstOrNull;
      if (f == null || !mounted) return;
      if (await f.xFile.length() > _csvMaxBytes) {
        messenger.showOnly(
          const SnackBar(
            persist: false,
            content: Text('That file is too large to plot. Add it under Attachments instead.'),
          ),
        );
        return;
      }
      setState(() => _busy = true);
      final bytes = await f.xFile.readAsBytes();
      // A long recording takes a second or more to read, which would freeze the page.
      final (text, parsed) = bytes.length > 300000 ? await compute(readResearchCsv, bytes) : readResearchCsv(bytes);
      final docs = await getApplicationDocumentsDirectory();
      final attachments = await attachCsv(
        _attachments,
        testKey: _testKey,
        fileName: f.name,
        bytes: bytes,
        baseDir: docs,
      );
      if (!mounted) return;
      setState(() {
        _pendingCsv = parsed;
        _pendingCsvFile = f.name;
        _pendingX = parsed.guessXColumn();
        _pendingY = parsed.guessYColumn();
        _pendingRaw = text.length <= 200000 ? text : null;
        _attachments = attachments;
      });
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Could not read that file: ${_why(e)}')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pasteCsvDialog() async {
    final c = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Paste CSV data'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: c,
            autofocus: true,
            minLines: 6,
            maxLines: 12,
            decoration: const InputDecoration(
              hintText: 'Strain,Stress\n0.00,0.0\n0.02,30.0\n0.05,62.0',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialog, c.text), child: const Text('Parse')),
        ],
      ),
    );
    // The controller is left to the garbage collector: the dialog still draws the field while it fades away.
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    try {
      final parsed = parseResearchCsv(raw);
      setState(() {
        _pendingCsv = parsed;
        _pendingCsvFile = 'pasted.csv';
        _pendingX = parsed.guessXColumn();
        _pendingY = parsed.guessYColumn();
        _pendingRaw = raw.length <= 200000 ? raw : null;
      });
    } catch (e) {
      ScaffoldMessenger.of(context).showOnly(SnackBar(persist: false, content: Text('Could not read that: ${_why(e)}')));
    }
  }

  void _applyPendingCsv() {
    final parsed = _pendingCsv;
    if (parsed == null) return;
    final curve = buildResearchCurve(parsed, _pendingX, _pendingY, file: _pendingCsvFile);
    final summary = analyzeResearchCurve(curve);
    setState(() {
      _curve = curve;
      _curveSummary = summary;
      _savedSummary = summary;
      _rawCsv = _pendingRaw;
      _pendingCsv = null;
    });
  }

  void _autoFillFromCurve() {
    final curve = _curve;
    if (curve == null) return;
    final a = _curveSummary;
    if (a == null) {
      ScaffoldMessenger.of(context).showOnly(const SnackBar(persist: false, content: Text('Not enough curve points')));
      return;
    }
    var filled = 0;
    for (final r in _results) {
      final value = curveResultFor('${r['n']}', '${r['u'] ?? ''}', curve, a);
      if (value == null) continue;
      r['v'] = formatCsvNum(value, 5);
      filled++;
    }
    setState(() => _savedSummary = a);
    ScaffoldMessenger.of(context).showOnly(
      SnackBar(
        persist: false,
        content: Text(
          filled > 0
              ? 'Filled $filled ${filled == 1 ? 'result' : 'results'} from curve'
                    // Without a drop there is no yield point to see, only a highest stress.
                    '${a.softening > 0 ? '' : '. The stress never drops, so yield is its highest value'}'
              : 'No matching result rows (Yield stress, Strain at yield, Strain softening)',
        ),
      ),
    );
  }

  Future<void> _addAttachments() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      if (files.isEmpty || !mounted) return;
      setState(() => _busy = true);
      final docs = await getApplicationDocumentsDirectory();
      final added = <Map<String, dynamic>>[];
      for (final f in files) {
        added.add(
          await saveTestAttachment(testKey: _testKey, fileName: f.name, bytes: f.xFile.openRead(), baseDir: docs),
        );
      }
      if (added.any((a) => (a['size'] as int) > researchFileMaxBytes)) {
        messenger.showOnly(
          const SnackBar(persist: false, content: Text('Files over 300 MB stay on this device and do not sync.')),
        );
      }
      if (mounted) {
        setState(() => _attachments = [..._attachments, ...added]);
      }
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Could not attach file: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _keep();
      },
      child: Scaffold(
        appBar: HubBar(
          title: Text(
            widget.row == null
                ? 'New test'
                : _code.text.trim().isEmpty
                ? 'Test'
                : _code.text.trim(),
          ),
          actions: [
            if (isWindowsResearchHost)
              IconButton(
                tooltip: 'Open test folder',
                icon: const Icon(Icons.folder_open_rounded),
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  try {
                    final docs = await getApplicationDocumentsDirectory();
                    final id = _keeper.id;
                    final gid = id == null
                        ? null
                        : (await _db.customSelect('SELECT gid FROM research_items WHERE id = $id').getSingleOrNull())
                              ?.readNullable<String>('gid');
                    final dir = await openTestFolderWindows(_collect(), testId: gid, filesBaseDir: docs);
                    messenger.showOnly(SnackBar(persist: false, content: Text('Opened ${dir.path}')));
                  } catch (e) {
                    messenger.showOnly(SnackBar(persist: false, content: Text('Could not open folder: $e')));
                  }
                },
              ),
            if (widget.row != null)
              IconButton(
                tooltip: 'Duplicate test',
                icon: const Icon(Icons.copy_rounded),
                onPressed: () {
                  // This page goes away without a Back.
                  _keep();
                  Navigator.of(context).pushReplacement(
                    MaterialPageRoute(
                      builder: (_) => TestEditorPage(
                        allTests: widget.allTests,
                        types: widget.types,
                        machines: widget.machines,
                        duplicateFrom: _collect(),
                      ),
                    ),
                  );
                },
              ),
            TextButton(onPressed: _save, child: const Text('Save')),
          ],
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 60 + MediaQuery.paddingOf(context).bottom),
          children: [
            if (_busy) const LinearProgressIndicator(minHeight: 2),
            ContentWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      SizedBox(
                        width: 110,
                        child: TextField(
                          controller: _code,
                          decoration: const InputDecoration(labelText: 'Code'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: _title,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: const InputDecoration(labelText: 'Title', hintText: 'e.g. Compression at 80 °C'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: _status,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Status'),
                          items: [
                            for (final s in testStatuses)
                              DropdownMenuItem(
                                value: s,
                                child: Text(s, overflow: TextOverflow.ellipsis),
                              ),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _status = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: InkWell(
                          onTap: () async {
                            final picked = await showDatePicker(
                              context: context,
                              initialDate: DateTime.tryParse(_date) ?? DateTime.now(),
                              firstDate: DateTime(1990),
                              lastDate: DateTime(2100),
                            );
                            if (picked != null && mounted) {
                              setState(() => _date = DateFormat('yyyy-MM-dd').format(picked));
                            }
                          },
                          child: InputDecorator(
                            decoration: const InputDecoration(
                              labelText: 'Date',
                              suffixIcon: Icon(Icons.event_outlined),
                            ),
                            child: Text(_date),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (widget.types.isNotEmpty)
                    DropdownButtonFormField<String>(
                      initialValue: widget.types.any((t) => '${t['id']}' == _specimenType) ? _specimenType : null,
                      decoration: const InputDecoration(labelText: 'Specimen type'),
                      items: [
                        const DropdownMenuItem(value: '', child: Text('None')),
                        for (final t in widget.types)
                          DropdownMenuItem(value: '${t['id']}', child: Text('${t['name']}')),
                      ],
                      onChanged: (v) {
                        setState(() {
                          _specimenType = v ?? '';
                          _applyTypeTemplate(_specimenType);
                        });
                      },
                    ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _specimen,
                          decoration: const InputDecoration(labelText: 'Specimen ID', hintText: 'e.g. S-01'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: _condition,
                          decoration: const InputDecoration(labelText: 'Condition / annealing'),
                        ),
                      ),
                    ],
                  ),
                  if (_annealBatches.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final b in _annealBatches.take(8))
                          ActionChip(label: Text(b), onPressed: () => setState(() => _condition.text = b)),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _roomT,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                          decoration: const InputDecoration(labelText: 'Room temp (°C)'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: _rh,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Humidity (% RH)'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),

                  // Effective temperature block (auto or manual)
                  _buildEffectiveTempCard(p),
                  const SizedBox(height: 18),

                  // Machine & machine options
                  if (widget.machines.isNotEmpty) ...[
                    DropdownButtonFormField<String>(
                      initialValue: widget.machines.any((m) => '${m['id']}' == _machine) ? _machine : null,
                      decoration: const InputDecoration(labelText: 'Machine'),
                      items: [
                        const DropdownMenuItem(value: '', child: Text('None')),
                        for (final m in widget.machines)
                          DropdownMenuItem(value: '${m['id']}', child: Text('${m['name']}')),
                      ],
                      onChanged: (v) {
                        setState(() {
                          _machine = v ?? '';
                          _applyMachineTemplate(_machine);
                        });
                      },
                    ),
                    const SizedBox(height: 12),
                  ],
                  _KeyValueSection(title: 'Machine options', rows: _mopts, onChanged: () => setState(() {})),
                  const SizedBox(height: 16),
                  _KeyValueSection(
                    title: 'Parameters',
                    rows: _params,
                    onChanged: () {
                      setState(() {
                        if (_teffAuto) _recomputeAutoTeff();
                      });
                    },
                  ),
                  const SizedBox(height: 16),
                  _KeyValueSection(title: 'Results', rows: _results, onChanged: () => setState(() {})),
                  const SizedBox(height: 18),

                  // Raw CSV & Curve section
                  _buildCurveSection(p),
                  const SizedBox(height: 18),

                  // Checklist
                  GroupSection(
                    title: 'Checklist (${_checklistItems.where(_checked.contains).length}/${_checklistItems.length})',
                    children: [
                      for (final item in _checklistItems)
                        CheckboxListTile(
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(item, style: const TextStyle(fontSize: 14)),
                          value: _checked.contains(item),
                          onChanged: (v) => setState(() {
                            if (v == true) {
                              _checked.add(item);
                            } else {
                              _checked.remove(item);
                            }
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),

                  // Attachments
                  _buildAttachmentsSection(p),
                  const SizedBox(height: 18),

                  TextField(
                    controller: _obs,
                    minLines: 3,
                    maxLines: null,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(labelText: 'Observations', alignLabelWithHint: true),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _concl,
                    minLines: 2,
                    maxLines: null,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(labelText: 'Conclusion', alignLabelWithHint: true),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEffectiveTempCard(Palette p) {
    return GroupSection(
      title: 'Effective temperature',
      // Beside the title there is not always room for it at the largest text size.
      trailing: Flexible(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: PillToggle<bool>(
            dense: true,
            options: const [(false, 'Manual'), (true, 'Auto')],
            value: _teffAuto,
            onChanged: (v) {
              setState(() {
                _teffAuto = v;
                final typed = _teff.text;
                if (v) _recomputeAutoTeff();
                // Nothing to work it out from yet: what was typed stays.
                if (_teff.text.isEmpty) _teff.text = typed;
              });
            },
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _teff,
                    readOnly: _teffAuto,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                    decoration: InputDecoration(
                      labelText: 'T_eff (°C)',
                      helperText: _teffAuto ? _teffHelp() : null,
                      helperMaxLines: 3,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _teffTypes.contains(_teffType) ? _teffType : _teffTypes.first,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Method'),
                    items: [
                      for (final t in _teffTypes)
                        DropdownMenuItem(
                          value: t,
                          child: Text(t, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _teffType = v);
                    },
                  ),
                ),
              ],
            ),
            if (_teffAuto) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _shiftC,
                      onChanged: (_) => setState(_recomputeAutoTeff),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                      decoration: const InputDecoration(labelText: 'Offset (°C)', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _strainRate,
                      onChanged: (_) => setState(_recomputeAutoTeff),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Rate (1/s)', isDense: true),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _refRate,
                      onChanged: (_) => setState(_recomputeAutoTeff),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Ref rate (1/s)', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _activationKj,
                      onChanged: (_) => setState(_recomputeAutoTeff),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Ea (kJ/mol)', isDense: true),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCurveSection(Palette p) {
    final palette = _chartPalette(context);
    return GroupSection(
      title: 'Raw CSV & curve',
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_pendingCsv != null) ...[
              Text(
                'Loaded $_pendingCsvFile (${_pendingCsv!.rowCount} rows). Pick X and Y columns:',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      initialValue: _pendingX,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'X axis'),
                      items: [
                        for (var i = 0; i < _pendingCsv!.names.length; i++)
                          DropdownMenuItem(value: i, child: Text(_pendingCsv!.names[i])),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _pendingX = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      initialValue: _pendingY,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Y axis'),
                      items: [
                        for (var i = 0; i < _pendingCsv!.names.length; i++)
                          DropdownMenuItem(value: i, child: Text(_pendingCsv!.names[i])),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _pendingY = v);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  FilledButton(onPressed: _applyPendingCsv, child: const Text('Plot curve')),
                  const SizedBox(width: 8),
                  TextButton(onPressed: () => setState(() => _pendingCsv = null), child: const Text('Cancel')),
                ],
              ),
            ] else if (_curve != null) ...[
              ResearchCurveChart(
                series: [
                  CurveSeries(
                    label: _code.text.trim().isEmpty ? 'Curve' : _code.text.trim(),
                    curve: _curve!,
                    color: palette.first,
                    analysis: _curveSummary,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_curveSummary != null)
                Text(
                  'Peak / yield: ${formatCsvNum(_curveSummary!.peak, 4)} at ${formatCsvNum(_curveSummary!.peakX, 4)}'
                  '${_curveSummary!.softening > 0 ? ' · Softening: ${formatCsvNum(_curveSummary!.softening, 4)}' : ''}'
                  '${_curveSummary!.modulus != null ? ' · Slope: ${formatCsvNum(_curveSummary!.modulus!, 4)}' : ''}',
                  style: TextStyle(fontSize: 13, color: p.muted),
                ),
              _OutdatedResults(_results, outdatedResults(_results, _curve!, _savedSummary, now: _curveSummary)),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _autoFillFromCurve,
                    icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
                    label: const Text('Auto-fill yield & softening'),
                  ),
                  OutlinedButton(onPressed: _busy ? null : _pickCsvFile, child: const Text('Replace CSV')),
                  TextButton(
                    onPressed: () => setState(() {
                      _curve = null;
                      _curveSummary = null;
                      _savedSummary = null;
                    }),
                    child: Text('Remove', style: TextStyle(color: p.danger)),
                  ),
                ],
              ),
            ] else ...[
              Text(
                'Import a CSV or TXT export (comma, semicolon, or tab-delimited) or paste raw rows.',
                style: TextStyle(color: p.muted, fontSize: 13.5),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _pickCsvFile,
                    icon: const Icon(Icons.upload_file_outlined, size: 18),
                    label: const Text('Import CSV'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _pasteCsvDialog,
                    icon: const Icon(Icons.content_paste_rounded, size: 18),
                    label: const Text('Paste CSV'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAttachmentsSection(Palette p) {
    return GroupSection(
      title: 'Attachments (${_attachments.length})',
      trailing: TextButton.icon(
        onPressed: _busy ? null : _addAttachments,
        icon: const Icon(Icons.attach_file_rounded, size: 18),
        label: const Text('Add file'),
      ),
      children: [
        if (_attachments.isEmpty)
          ListTile(
            title: Text('No files attached yet', style: TextStyle(color: p.muted, fontSize: 14)),
          )
        else
          for (var i = 0; i < _attachments.length; i++)
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: Text('${_attachments[i]['name'] ?? 'file'}'),
              subtitle: Text(formatResearchBytes(_attachments[i]['size'])),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_attachments[i]['relPath'] != null)
                    IconButton(
                      tooltip: 'Open',
                      icon: const Icon(Icons.open_in_new_rounded),
                      onPressed: () => openResearchFile(context, _attachments[i]['relPath'] as String?),
                    ),
                  IconButton(
                    tooltip: 'Remove',
                    icon: Icon(Icons.close_rounded, color: p.muted),
                    onPressed: () => setState(() => _attachments.removeAt(i)),
                  ),
                ],
              ),
              onTap: _attachments[i]['relPath'] != null
                  ? () => openResearchFile(context, _attachments[i]['relPath'] as String?)
                  : null,
            ),
      ],
    );
  }
}

class _KeyValueSection extends StatelessWidget {
  const _KeyValueSection({required this.title, required this.rows, required this.onChanged});

  final String title;
  final List<Map<String, dynamic>> rows;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GroupSection(
      title: title,
      trailing: TextButton.icon(
        onPressed: () {
          rows.add({'n': '', 'u': '', 'v': '', 'c': true});
          onChanged();
        },
        icon: const Icon(Icons.add_rounded, size: 18),
        label: const Text('Add'),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: rows.isEmpty
            ? Text('No rows yet', style: TextStyle(color: p.muted, fontSize: 13.5))
            : Column(
                children: [
                  for (var i = 0; i < rows.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    _KeyValueRow(
                      key: ObjectKey(rows[i]),
                      row: rows[i],
                      onChanged: onChanged,
                      onRemove: () {
                        rows.removeAt(i);
                        onChanged();
                      },
                    ),
                  ],
                ],
              ),
      ),
    );
  }
}

class _KeyValueRow extends StatefulWidget {
  const _KeyValueRow({super.key, required this.row, required this.onChanged, required this.onRemove});

  final Map<String, dynamic> row;
  final VoidCallback onChanged;
  final VoidCallback onRemove;

  @override
  State<_KeyValueRow> createState() => _KeyValueRowState();
}

class _KeyValueRowState extends State<_KeyValueRow> {
  late final TextEditingController _n;
  late final TextEditingController _u;
  late final TextEditingController _v;

  @override
  void initState() {
    super.initState();
    _n = TextEditingController(text: '${widget.row['n'] ?? ''}');
    _u = TextEditingController(text: '${widget.row['u'] ?? ''}');
    _v = TextEditingController(text: '${widget.row['v'] ?? ''}');
  }

  /// The row can be filled in from the curve while its field is on screen.
  @override
  void didUpdateWidget(_KeyValueRow old) {
    super.didUpdateWidget(old);
    final v = '${widget.row['v'] ?? ''}';
    if (_v.text != v) _v.text = v;
  }

  @override
  void dispose() {
    _n.dispose();
    _u.dispose();
    _v.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final custom = widget.row['c'] == true || '${widget.row['n'] ?? ''}'.isEmpty;
    final unit = '${widget.row['u'] ?? ''}';
    if (!custom) {
      return Row(
        children: [
          Expanded(
            flex: 5,
            child: Text(
              unit.isEmpty ? '${widget.row['n']}' : '${widget.row['n']} ($unit)',
              style: const TextStyle(fontSize: 14),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 4,
            child: TextField(
              controller: _v,
              onChanged: (v) {
                widget.row['v'] = v;
                widget.onChanged();
              },
              decoration: const InputDecoration(isDense: true, hintText: 'Value'),
            ),
          ),
        ],
      );
    }
    return Row(
      children: [
        Expanded(
          flex: 4,
          child: TextField(
            controller: _n,
            onChanged: (v) {
              widget.row['n'] = v;
              widget.onChanged();
            },
            decoration: const InputDecoration(isDense: true, hintText: 'Name'),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          flex: 2,
          child: TextField(
            controller: _u,
            onChanged: (v) {
              widget.row['u'] = v;
              widget.onChanged();
            },
            decoration: const InputDecoration(isDense: true, hintText: 'Unit'),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          flex: 3,
          child: TextField(
            controller: _v,
            onChanged: (v) {
              widget.row['v'] = v;
              widget.onChanged();
            },
            decoration: const InputDecoration(isDense: true, hintText: 'Value'),
          ),
        ),
        IconButton(tooltip: 'Remove', icon: const Icon(Icons.close_rounded, size: 18), onPressed: widget.onRemove),
      ],
    );
  }
}

/// Says which saved results the curve no longer gives. Only that: the numbers may be in a report already, so replacing
/// them is up to the owner.
class _OutdatedResults extends StatelessWidget {
  const _OutdatedResults(this.results, this.outdated);
  final List<Map<String, dynamic>> results;
  final Map<int, double?> outdated;

  @override
  Widget build(BuildContext context) {
    if (outdated.isEmpty) return const SizedBox.shrink();
    final p = Palette.of(context);
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(
            'Filled in from this curve earlier, and different when worked out now:',
            style: TextStyle(fontSize: 13, color: p.muted),
          ),
          for (final MapEntry(key: i, :value) in outdated.entries)
            Text(
              () {
                final r = results[i], unit = '${r['u'] ?? ''}'.trim();
                final u = unit.isEmpty ? '' : ' $unit';
                return value == null
                    ? '${r['n']}: ${r['v']}$u saved, but this curve does not give it'
                    : '${r['n']}: ${r['v']}$u saved, ${formatCsvNum(value)}$u now';
              }(),
              style: const TextStyle(fontSize: 13.5),
            ),
          Text(
            'Your saved numbers stay as they are. Auto-fill puts in the new ones.',
            style: TextStyle(fontSize: 13, color: p.muted),
          ),
        ],
      ),
    );
  }
}

const _outdatedLimit = 512;
final _outdatedCache = <(int, String), bool>{};

/// Whether the saved results of a test differ from what its curve gives now. Remembered, as the list asks on every
/// scroll and working it out means reading the whole curve.
bool hasOutdatedResults(ResearchItem row) {
  final key = (row.id, row.data);
  final known = _outdatedCache[key];
  if (known != null) return known;
  final m = researchFields(row);
  final saved = CurveAnalysis.fromJson(m['curveSummary']);
  final curve = saved == null ? null : ResearchCurve.fromJson(m['curve']);
  if (_outdatedCache.length >= _outdatedLimit) _outdatedCache.clear();
  return _outdatedCache[key] = curve != null && outdatedResults(_readRowList(m['results']), curve, saved).isNotEmpty;
}

/// Tests of the same specimen type, condition, temperature, rate and way of loading: repeats of one experiment.
class RepeatGroup {
  RepeatGroup(this.type, this.condition, this.teff, this.settings);
  final String type;
  final String condition;

  /// As shown, or empty.
  final String teff;

  /// The strain rate and the parameters that make it another experiment, "Loading mode: compression".
  final String settings;
  final tests = <ResearchItem>[];

  /// By result name and unit, for the results of at least one test that are numbers.
  final stats = <(String, String), RepeatStats>{};
}

/// Parameters that are chosen for a test, unlike its measured dimensions, which differ a little every time.
final _settingRe = RegExp(r'temp|rate|speed|mode|pressure|humidity|direction|condition', caseSensitive: false);

/// The repeats among [rows], two tests or more each, in the order they first appear.
List<RepeatGroup> repeatGroups(List<ResearchItem> rows) {
  final groups = <(String, String, String, String), RepeatGroup>{};
  String plain(Object? v) => switch (parseResearchNum(v)) {
    null => '${v ?? ''}'.trim(),
    final n => formatCsvNum(n),
  };
  for (final r in rows) {
    final m = researchFields(r);
    final type = '${m['specimenType'] ?? m['type'] ?? ''}'.trim();
    final condition = '${m['condition'] ?? ''}'.trim();
    final rawTeff = '${m['effectiveTemp'] ?? m['teff'] ?? ''}'.trim();
    // 80, 80.0 and "80,0" are one temperature.
    final teff = plain(rawTeff);
    final rate = plain(m['strainRate']);
    final settings = [
      if (rate.isNotEmpty) 'Rate $rate 1/s',
      for (final row in _readRowList(m['parameters'] ?? m['params']))
        if (_settingRe.hasMatch('${row['n']}') && plain(row['v']).isNotEmpty)
          '${row['n']}: ${plain(row['v'])}${row['u'] == '' ? '' : ' ${row['u']}'}',
    ].join(' · ');
    (groups[(type, condition.toLowerCase(), teff, settings.toLowerCase())] ??= RepeatGroup(
      type,
      condition,
      teff,
      settings,
    )).tests.add(r);
  }
  final out = [
    for (final g in groups.values)
      if (g.tests.length > 1) g,
  ];
  for (final g in out) {
    final values = <(String, String), List<double>>{};
    for (final t in g.tests) {
      final seen = <(String, String)>{};
      for (final row in _readRowList(researchFields(t)['results'])) {
        final key = ('${row['n']}', '${row['u']}'), value = parseResearchNum(row['v']);
        if (key.$1.isNotEmpty && value != null && seen.add(key)) (values[key] ??= []).add(value);
      }
    }
    for (final MapEntry(:key, :value) in values.entries) {
      g.stats[key] = RepeatStats.of(value)!;
    }
  }
  return out;
}

/// Multi-curve comparison chart + Results comparison table across selected tests.
class _TestCompareView extends StatefulWidget {
  const _TestCompareView({required this.rows, required this.types, required this.typeName, required this.onOpenTest});

  final List<ResearchItem> rows;
  final List<Map<String, dynamic>> types;
  final String Function(String idOrName) typeName;
  final ValueChanged<ResearchItem> onOpenTest;

  @override
  State<_TestCompareView> createState() => _TestCompareViewState();
}

class _TestCompareViewState extends State<_TestCompareView> {
  final Set<int> _deselected = {};
  bool _includeFailed = false;
  String _typeFilter = '';

  List<ResearchItem> get _eligible => widget.rows.where((r) {
    final m = researchFields(r);
    if (!_includeFailed && m['status'] == 'Failed') return false;
    final ty = '${m['specimenType'] ?? m['type'] ?? ''}';
    if (_typeFilter.isNotEmpty && ty != _typeFilter) return false;
    return true;
  }).toList();

  List<ResearchItem> get _selected => _eligible.where((r) => !_deselected.contains(r.id)).toList();

  Future<void> _exportCsv(List<ResearchItem> selected, List<(String, String)> resultCols) async {
    final messenger = ScaffoldMessenger.of(context);
    String esc(Object? v) {
      final s = '${v ?? ''}';
      return RegExp(r'[",\n;]').hasMatch(s) ? '"${s.replaceAll('"', '""')}"' : s;
    }

    String cell(List<Map<String, dynamic>> rows, (String, String) c) =>
        '${rows.where((x) => x['n'] == c.$1 && x['u'] == c.$2).firstOrNull?['v'] ?? ''}';

    final header = [
      'Code',
      'Title',
      'Specimen type',
      'Date',
      'Status',
      'Teff (°C)',
      ...resultCols.map((c) => c.$2.isEmpty ? c.$1 : '${c.$1} (${c.$2})'),
    ];
    final lines = <String>[header.map(esc).join(',')];
    for (final r in selected) {
      final m = researchFields(r);
      final res = _readRowList(m['results']);
      lines.add(
        [
          m['code'] ?? '',
          r.title,
          widget.typeName('${m['specimenType'] ?? m['type'] ?? ''}'),
          m['date'] ?? '',
          m['status'] ?? '',
          m['effectiveTemp'] ?? m['teff'] ?? '',
          for (final c in resultCols) cell(res, c),
        ].map(esc).join(','),
      );
    }
    // The mark at the start tells Excel it is UTF-8, or "°C" comes out as "Â°C".
    final bytes = utf8.encode('\uFEFF${lines.join('\r\n')}');
    final Uri? where;
    try {
      where = await FilePicker.saveFile(
        dialogTitle: 'Export test results CSV',
        fileName: 'research-results-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.csv',
        bytes: bytes,
      );
    } catch (_) {
      messenger.showOnly(const SnackBar(persist: false, content: Text('Could not save the CSV.')));
      return;
    }
    messenger.showOnly(SnackBar(persist: false, content: Text(where == null ? 'Not saved' : 'Exported CSV')));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final palette = _chartPalette(context);
    final eligible = _eligible;
    final selected = _selected;

    // Collect distinct result names across selected tests
    final resultCols = <(String, String)>[];
    for (final r in selected) {
      final m = researchFields(r);
      for (final row in _readRowList(m['results'])) {
        // MPa and GPa of the same result are two columns: under one heading, one of them would be wrong.
        final col = ('${row['n'] ?? ''}', '${row['u'] ?? ''}');
        if (col.$1.isNotEmpty && !resultCols.contains(col)) resultCols.add(col);
      }
    }

    // Build multi-curve series
    final curveSeries = <CurveSeries>[];
    for (var i = 0; i < selected.length; i++) {
      final r = selected[i];
      final m = researchFields(r);
      final curve = ResearchCurve.fromJson(m['curve']);
      if (curve == null || curve.isEmpty) continue;
      final code = '${m['code'] ?? ''}'.trim();
      curveSeries.add(
        CurveSeries(
          label: code.isNotEmpty ? code : r.title,
          curve: curve,
          color: palette[curveSeries.length % palette.length],
        ),
      );
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 40 + MediaQuery.paddingOf(context).bottom),
      children: [
        ContentWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilterChip(
                    label: const Text('Include failed'),
                    selected: _includeFailed,
                    onSelected: (v) => setState(() => _includeFailed = v),
                  ),
                  if (widget.types.isNotEmpty) ...[
                    FilterChip(
                      label: const Text('All types'),
                      selected: _typeFilter.isEmpty,
                      onSelected: (_) => setState(() => _typeFilter = ''),
                    ),
                    for (final t in widget.types)
                      FilterChip(
                        label: Text('${t['name']}'),
                        selected: _typeFilter == '${t['id']}',
                        onSelected: (_) =>
                            setState(() => _typeFilter = _typeFilter == '${t['id']}' ? '' : '${t['id']}'),
                      ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              // With a lot of tests, comparing two would take a tap on every other one.
              if (eligible.length > 2)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(
                      () => selected.isEmpty
                          ? _deselected.clear()
                          : _deselected.addAll([for (final r in eligible) r.id]),
                    ),
                    child: Text(selected.isEmpty ? 'Select all' : 'Select none'),
                  ),
                ),
              if (eligible.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final r in eligible)
                      FilterChip(
                        label: Text('${researchFields(r)['code'] ?? r.title}'),
                        selected: !_deselected.contains(r.id),
                        onSelected: (on) => setState(() {
                          if (on) {
                            _deselected.remove(r.id);
                          } else {
                            _deselected.add(r.id);
                          }
                        }),
                      ),
                  ],
                ),
              const SizedBox(height: 16),

              if (curveSeries.isNotEmpty) ...[
                GroupSection(
                  title: 'Curve comparison (${curveSeries.length})',
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ResearchCurveChart(series: curveSeries, height: 260, showMarkers: false),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 12,
                          runSpacing: 6,
                          children: [
                            for (final s in curveSeries)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 10,
                                    height: 10,
                                    decoration: BoxDecoration(color: s.color, shape: BoxShape.circle),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(s.label, style: const TextStyle(fontSize: 12.5)),
                                ],
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ],

              for (final g in repeatGroups(selected))
                if (g.stats.isNotEmpty) ...[
                  _RepeatCard(group: g, type: widget.typeName(g.type)),
                  const SizedBox(height: 16),
                ],

              GroupSection(
                title: 'Results comparison (${selected.length})',
                trailing: selected.isEmpty
                    ? null
                    : TextButton.icon(
                        onPressed: () => _exportCsv(selected, resultCols),
                        icon: const Icon(Icons.download_outlined, size: 18),
                        label: const Text('CSV'),
                      ),
                child: selected.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text('Select tests above to compare results.', style: TextStyle(color: p.muted)),
                      )
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: DataTable(
                          columnSpacing: 18,
                          columns: [
                            const DataColumn(label: Text('Test')),
                            const DataColumn(label: Text('Type')),
                            const DataColumn(label: Text('Teff °C'), numeric: true),
                            for (final c in resultCols)
                              DataColumn(label: Text(c.$2.isEmpty ? c.$1 : '${c.$1} (${c.$2})'), numeric: true),
                          ],
                          rows: [
                            for (final r in selected)
                              () {
                                final m = researchFields(r);
                                final res = _readRowList(m['results']);
                                final code = '${m['code'] ?? ''}'.trim();
                                return DataRow(
                                  cells: [
                                    DataCell(
                                      Text(
                                        code.isNotEmpty ? code : r.title,
                                        style: TextStyle(color: p.accent, fontWeight: FontWeight.w600),
                                      ),
                                      onTap: () => widget.onOpenTest(r),
                                    ),
                                    DataCell(Text(widget.typeName('${m['specimenType'] ?? m['type'] ?? ''}'))),
                                    DataCell(Text('${m['effectiveTemp'] ?? m['teff'] ?? ''}')),
                                    for (final c in resultCols)
                                      DataCell(Text('${res.where((x) => x['n'] == c.$1 && x['u'] == c.$2).firstOrNull?['v'] ?? ''}')),
                                  ],
                                );
                              }(),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Averages over repeated tests: "Yield stress (MPa)   62.4 ± 1.3", and over how many when not all have it.
class _RepeatCard extends StatelessWidget {
  const _RepeatCard({required this.group, required this.type});
  final RepeatGroup group;
  final String type;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final n = group.tests.length;
    final about = [
      if (type.isNotEmpty) type,
      if (group.condition.isNotEmpty) group.condition,
      if (group.teff.isNotEmpty) 'Teff ${group.teff} °C',
      if (group.settings.isNotEmpty) group.settings,
    ].join(' · ');
    return GroupSection(
      title: 'Average of $n repeats',
      trailing: IconButton(
        tooltip: 'Copy averages',
        icon: const Icon(Icons.copy_rounded, size: 18),
        onPressed: () async {
          final messenger = ScaffoldMessenger.of(context);
          await Clipboard.setData(
            ClipboardData(
              text: [
                '${about.isEmpty ? 'Tests' : about} (n = $n, mean ± sample SD, n − 1)',
                for (final e in group.stats.entries)
                  '${_label(e.key)}: ${e.value}${e.value.count == n ? '' : ' (n = ${e.value.count})'}',
              ].join('\n'),
            ),
          );
          messenger.showOnly(const SnackBar(persist: false, content: Text('Copied')));
        },
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              [
                if (about.isNotEmpty) about,
                'mean ± sample standard deviation (n − 1)',
                if (group.tests.any(hasOutdatedResults)) 'some tests have results to check',
              ].join(' · '),
              style: TextStyle(color: p.muted, fontSize: 13),
            ),
            for (final e in group.stats.entries)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Text(_label(e.key))),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(
                        '${e.value}${e.value.count == n ? '' : ' (${e.value.count} of $n)'}',
                        textAlign: TextAlign.end,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  static String _label((String, String) c) => c.$2.isEmpty ? c.$1 : '${c.$1} (${c.$2})';
}

Future<void> _openMetaManager(BuildContext context, AppDatabase db) async {
  final rawTypes = await db.readResearchMeta(metaTypes);
  final rawMachines = await db.readResearchMeta(metaMachines);
  final types = rawTypes is List
      ? rawTypes.whereType<Map>().map((e) => Map<String, dynamic>.of(e.cast<String, dynamic>())).toList()
      : <Map<String, dynamic>>[];
  final machines = rawMachines is List
      ? rawMachines.whereType<Map>().map((e) => Map<String, dynamic>.of(e.cast<String, dynamic>())).toList()
      : <Map<String, dynamic>>[];

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, setState) => AlertDialog(
        title: const Text('Specimen types & machines'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Specimen types', style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                for (var i = 0; i < types.length; i++)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${types[i]['name'] ?? ''}'),
                    trailing: IconButton(
                      tooltip: 'Remove',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => setState(() => types.removeAt(i)),
                    ),
                    onTap: () async {
                      final edited = await _editTemplateItem(
                        dialog,
                        title: 'Specimen type',
                        name: '${types[i]['name'] ?? ''}',
                        fields1Label: 'Parameters (Name, unit per line)',
                        fields1: '${types[i]['params'] ?? _defaultParamsTemplate}',
                        fields2Label: 'Results (Name, unit per line)',
                        fields2: '${types[i]['results'] ?? _defaultResultsTemplate}',
                      );
                      if (edited != null) {
                        setState(() {
                          types[i]['name'] = edited.$1;
                          types[i]['params'] = edited.$2;
                          types[i]['results'] = edited.$3;
                        });
                      }
                    },
                  ),
                TextButton.icon(
                  onPressed: () async {
                    final edited = await _editTemplateItem(
                      dialog,
                      title: 'New specimen type',
                      name: '',
                      fields1Label: 'Parameters (Name, unit per line)',
                      fields1: _defaultParamsTemplate,
                      fields2Label: 'Results (Name, unit per line)',
                      fields2: _defaultResultsTemplate,
                    );
                    if (edited != null && edited.$1.isNotEmpty) {
                      setState(() {
                        types.add({
                          'id': newResearchUid('ty'),
                          'name': edited.$1,
                          'params': edited.$2,
                          'results': edited.$3,
                        });
                      });
                    }
                  },
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add specimen type'),
                ),
                const Divider(height: 20),
                const Text('Machines', style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                for (var i = 0; i < machines.length; i++)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${machines[i]['name'] ?? ''}'),
                    trailing: IconButton(
                      tooltip: 'Remove',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => setState(() => machines.removeAt(i)),
                    ),
                    onTap: () async {
                      final edited = await _editTemplateItem(
                        dialog,
                        title: 'Machine',
                        name: '${machines[i]['name'] ?? ''}',
                        fields1Label: 'Machine options (Name, unit per line)',
                        fields1: '${machines[i]['options'] ?? _defaultMachineTemplate}',
                      );
                      if (edited != null) {
                        setState(() {
                          machines[i]['name'] = edited.$1;
                          machines[i]['options'] = edited.$2;
                        });
                      }
                    },
                  ),
                TextButton.icon(
                  onPressed: () async {
                    final edited = await _editTemplateItem(
                      dialog,
                      title: 'New machine',
                      name: '',
                      fields1Label: 'Machine options (Name, unit per line)',
                      fields1: _defaultMachineTemplate,
                    );
                    if (edited != null && edited.$1.isNotEmpty) {
                      setState(() {
                        machines.add({'id': newResearchUid('mc'), 'name': edited.$1, 'options': edited.$2});
                      });
                    }
                  },
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add machine'),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              await db.writeResearchMeta(metaTypes, types);
              await db.writeResearchMeta(metaMachines, machines);
              if (dialog.mounted) Navigator.pop(dialog);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
}

Future<(String, String, String)?> _editTemplateItem(
  BuildContext context, {
  required String title,
  required String name,
  required String fields1Label,
  required String fields1,
  String? fields2Label,
  String? fields2,
}) async {
  final n = TextEditingController(text: name);
  final f1 = TextEditingController(text: fields1);
  final f2 = TextEditingController(text: fields2 ?? '');
  final res = await showDialog<(String, String, String)>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: n,
                autofocus: name.isEmpty,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: f1,
                minLines: 4,
                maxLines: 8,
                decoration: InputDecoration(labelText: fields1Label, alignLabelWithHint: true),
              ),
              if (fields2Label != null) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: f2,
                  minLines: 4,
                  maxLines: 8,
                  decoration: InputDecoration(labelText: fields2Label, alignLabelWithHint: true),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, (n.text.trim(), f1.text.trim(), f2.text.trim())),
          child: const Text('Done'),
        ),
      ],
    ),
  );
  // The controllers are left to the garbage collector: the dialog still draws the fields while it fades away.
  return res;
}
