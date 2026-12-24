import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Parses a numeric value from a CSV cell or research field, supporting both dot
/// and comma decimals (e.g. `12,34` or `1,234.56`).
double? parseResearchNum(Object? v) {
  if (v == null) return null;
  if (v is num) return v.isFinite ? v.toDouble() : null;
  var s = '$v'.trim();
  if (s.isEmpty) return null;
  // Ordinary, non-breaking and thin spaces group digits; a typographic minus comes from pasted tables.
  s = s.replaceAll(RegExp(r'\s'), '').replaceAll('\u2212', '-');
  final hasComma = s.contains(',');
  final hasDot = s.contains('.');
  if (hasComma && hasDot) {
    if (s.lastIndexOf(',') > s.lastIndexOf('.')) {
      // European format: 1.234,56
      s = s.replaceAll('.', '').replaceAll(',', '.');
    } else {
      // US format: 1,234.56
      s = s.replaceAll(',', '');
    }
  } else if (hasComma) {
    // One comma is a decimal; more can only be thousands (1,234,567).
    s = s.replaceAll(',', s.indexOf(',') == s.lastIndexOf(',') ? '.' : '');
  } else if (hasDot && s.indexOf('.') != s.lastIndexOf('.')) {
    s = s.replaceAll('.', '');
  }
  final parsed = double.tryParse(s);
  return parsed != null && parsed.isFinite ? parsed : null;
}

/// The text of a machine export. Most are UTF-8, but Windows software also writes UTF-16 and Latin-1 ("°C"), which
/// read as UTF-8 would lose the column names or every number.
String decodeResearchText(Uint8List bytes) {
  if (bytes.length >= 2) {
    final little = bytes[0] == 0xFF && bytes[1] == 0xFE, big = bytes[0] == 0xFE && bytes[1] == 0xFF;
    if (little || big) {
      final data = ByteData.sublistView(bytes);
      return String.fromCharCodes([
        for (var i = 2; i + 1 < bytes.length; i += 2) data.getUint16(i, little ? Endian.little : Endian.big),
      ]);
    }
  }
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}

/// Reads and parses in one go, so a large file can do both away from the screen.
(String, ParsedCsv) readResearchCsv(Uint8List bytes) {
  final text = decodeResearchText(bytes);
  return (text, parseResearchCsv(text));
}

/// A parsed numeric table extracted from a machine CSV/TXT export.
class ParsedCsv {
  const ParsedCsv({required this.names, required this.cols, required this.delimiter});

  final List<String> names;
  final List<List<double?>> cols;
  final String delimiter;

  int get columnCount => names.length;
  int get rowCount => cols.isEmpty ? 0 : cols.first.length;

  /// Best-guess X axis column (strain/displacement/deflection first, falling back to time).
  int guessXColumn() {
    final primary = names.indexWhere(RegExp(r'strain|ε|eps|extens|displ|deflect', caseSensitive: false).hasMatch);
    if (primary >= 0) return primary;
    return _guessCol(RegExp(r'time', caseSensitive: false), 0);
  }

  /// Best-guess Y axis column (stress, load, force, modulus, or temperature), never the X column: "True strain" next
  /// to "True stress" would otherwise be plotted against itself.
  int guessYColumn() {
    final x = guessXColumn();
    final pattern = RegExp(r'stress|σ|mpa|true|load|force|modulus|temp', caseSensitive: false);
    for (var i = 0; i < columnCount; i++) {
      if (i != x && pattern.hasMatch(names[i])) return i;
    }
    return columnCount < 2 ? 0 : (x == 1 ? 0 : 1);
  }

  int _guessCol(RegExp pattern, int fallback) {
    final i = names.indexWhere(pattern.hasMatch);
    return i >= 0 ? i : fallback;
  }
}

List<String> _splitCsvLine(String line, String delimiter) {
  if (delimiter == ' ') {
    return line
        .trim()
        .split(RegExp(r'\s+'))
        .map((s) => s.trim().replaceAll(RegExp(r'^"|"$'), ''))
        .toList();
  }
  if (delimiter == '\t') {
    return line.split('\t').map((s) => s.trim().replaceAll(RegExp(r'^"|"$'), '')).toList();
  }
  // Comma or semicolon: respect double-quoted segments.
  final out = <String>[];
  final buf = StringBuffer();
  var inQuotes = false;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (ch == '"') {
      if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
        buf.write('"');
        i++;
      } else {
        inQuotes = !inQuotes;
      }
    } else if (ch == delimiter && !inQuotes) {
      out.add(buf.toString().trim());
      buf.clear();
    } else {
      buf.write(ch);
    }
  }
  out.add(buf.toString().trim());
  return out;
}

final _numCellRe = RegExp(r'^[-+]?[\d.,]+(e[-+]?\d+)?$', caseSensitive: false);

bool _isNumericCell(String s) => s.isNotEmpty && _numCellRe.hasMatch(s) && parseResearchNum(s) != null;

/// The delimiter that cuts the middle of the file into the same number of (nearly) all numeric cells on every line.
String? _delimiterOfData(List<String> lines) {
  final from = lines.length ~/ 2;
  final sample = lines.sublist(from, math.min(lines.length, from + 10));
  for (final cand in const [';', '\t', ',']) {
    final rows = [for (final l in sample) _splitCsvLine(l, cand)];
    final width = rows.first.length;
    // "0,5 12,3" cut at its commas leaves "5 12", so there every cell has to be a number.
    final numeric = cand == ',' ? width : math.max(2, width - 1);
    if (width >= 2 && rows.every((r) => r.length == width && r.where(_isNumericCell).length >= numeric)) {
      return cand;
    }
  }
  return null;
}

final _unitCellRe = RegExp(r'^[(\[].{1,12}[)\]]$');

/// Parses a CSV, semicolon-delimited, TSV, or space-delimited numeric export,
/// skipping machine metadata preamble lines before the column header.
ParsedCsv parseResearchCsv(String raw) {
  final lines = raw.split(RegExp(r'\r?\n')).where((l) => l.trim().isNotEmpty).toList();
  if (lines.length < 2) {
    throw const FormatException('Too few rows');
  }

  final sampleStart = lines.length >= 6 ? 3 : 0;
  final sample = lines.sublist(sampleStart, math.min(lines.length, sampleStart + 10));
  var delimiter = ',';
  for (final cand in const [';', '\t', ',', ' ']) {
    final width = _splitCsvLine(sample.first, cand).length;
    if (width >= 2 && sample.every((l) => _splitCsvLine(l, cand).length == width)) {
      delimiter = cand;
      break;
    }
  }

  // A long preamble fills the sample above. Without this, "0,5;12,3" was cut at its decimal commas into wrong numbers.
  if (delimiter == ',' || delimiter == ' ') delimiter = _delimiterOfData(lines) ?? delimiter;

  final rows = [for (final l in lines) _splitCsvLine(l, delimiter)];
  final ds = rows.indexWhere((r) {
    if (r.length < 2) return false;
    final numericCount = r.where(_isNumericCell).length;
    return numericCount >= math.max(2, r.length - 1);
  });
  if (ds < 0) {
    throw const FormatException('No numeric columns found');
  }

  final width = rows[ds].length;
  var head = ds > 0 ? rows[ds - 1] : const <String>[];
  // Some machines write the units on a line of their own: "Strain,Stress" and then "(mm/mm),(MPa)".
  if (ds > 1 && rows[ds - 2].length == head.length && head.every((c) => c.isEmpty || _unitCellRe.hasMatch(c))) {
    final above = rows[ds - 2];
    head = [for (var i = 0; i < head.length; i++) '${above[i]} ${head[i]}'.trim()];
  }
  final names = [
    for (var i = 0; i < width; i++) (i < head.length && head[i].isNotEmpty) ? head[i] : 'Column ${i + 1}',
  ];
  final cols = List.generate(width, (_) => <double?>[]);
  for (final r in rows.sublist(ds)) {
    if (r.length < width) continue;
    for (var i = 0; i < width; i++) {
      cols[i].add(parseResearchNum(r[i]));
    }
  }
  if (cols.first.isEmpty) {
    throw const FormatException('No numeric data rows found');
  }
  return ParsedCsv(names: names, cols: cols, delimiter: delimiter);
}

/// Downsampled (x, y) curve stored on a test record, compatible with Research Organizer's `curve`.
class ResearchCurve {
  const ResearchCurve({
    required this.xName,
    required this.yName,
    required this.x,
    required this.y,
    this.file = '',
  });

  final String xName;
  final String yName;
  final List<double> x;
  final List<double> y;
  final String file;

  bool get isEmpty => x.isEmpty || y.isEmpty;
  int get length => math.min(x.length, y.length);

  Map<String, dynamic> toJson() => {
    'xn': xName,
    'yn': yName,
    'x': x,
    'y': y,
    if (file.isNotEmpty) 'file': file,
  };

  static ResearchCurve? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = raw.cast<String, dynamic>();
    final rx = m['x'];
    final ry = m['y'];
    if (rx is! List || ry is! List) return null;
    final len = math.min(rx.length, ry.length);
    final xs = <double>[];
    final ys = <double>[];
    for (var i = 0; i < len; i++) {
      final a = parseResearchNum(rx[i]);
      final b = parseResearchNum(ry[i]);
      if (a != null && b != null) {
        xs.add(a);
        ys.add(b);
      }
    }
    if (xs.isEmpty) return null;
    return ResearchCurve(
      xName: '${m['xn'] ?? m['xName'] ?? 'X'}',
      yName: '${m['yn'] ?? m['yName'] ?? 'Y'}',
      x: xs,
      y: ys,
      file: '${m['file'] ?? ''}',
    );
  }
}

double _precision6(double v) => double.parse(v.toStringAsPrecision(6));

/// Extracts a curve from [parsed] columns, downsampling above 2,000 points.
ResearchCurve buildResearchCurve(ParsedCsv parsed, int xIndex, int yIndex, {String file = ''}) {
  final colX = parsed.cols[xIndex];
  final colY = parsed.cols[yIndex];
  final n = math.min(colX.length, colY.length);
  final step = math.max(1, (n / 2000).ceil());
  final xs = <double>[];
  final ys = <double>[];
  for (var i = 0; i < n; i += step) {
    final a = colX[i];
    final b = colY[i];
    if (a != null && b != null) {
      xs.add(_precision6(a));
      ys.add(_precision6(b));
    }
  }
  return ResearchCurve(
    xName: parsed.names[xIndex],
    yName: parsed.names[yIndex],
    x: xs,
    y: ys,
    file: file,
  );
}

/// Summary metrics extracted from a curve (peak/yield, softening, and optional slope).
class CurveAnalysis {
  const CurveAnalysis({
    required this.peak,
    required this.peakX,
    required this.low,
    required this.lowX,
    required this.softening,
    required this.fractionalStrain,
    required this.pointCount,
    this.modulus,
  });

  final double peak;
  final double peakX;
  final double low;
  final double lowX;
  final double softening;
  final bool fractionalStrain;
  final int pointCount;
  final double? modulus;

  Map<String, dynamic> toJson() => {
    'peak': _precision6(peak),
    'peakX': _precision6(peakX),
    'low': _precision6(low),
    'lowX': _precision6(lowX),
    'softening': _precision6(softening),
    'fractionalStrain': fractionalStrain,
    'points': pointCount,
    if (modulus != null) 'modulus': _precision6(modulus!),
  };

  static CurveAnalysis? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = raw.cast<String, dynamic>();
    final peak = parseResearchNum(m['peak']);
    final peakX = parseResearchNum(m['peakX']);
    final low = parseResearchNum(m['low']);
    final lowX = parseResearchNum(m['lowX']);
    final soft = parseResearchNum(m['softening']);
    if (peak == null || peakX == null || low == null || lowX == null || soft == null) return null;
    return CurveAnalysis(
      peak: peak,
      peakX: peakX,
      low: low,
      lowX: lowX,
      softening: soft,
      fractionalStrain: m['fractionalStrain'] == true,
      pointCount: (m['points'] as num?)?.toInt() ?? 0,
      modulus: parseResearchNum(m['modulus']),
    );
  }
}

/// Computes smoothed peak (yield), post-yield minimum, and strain softening (stress drop)
/// using the same moving-average and 1.5% drop threshold as Research Organizer.
CurveAnalysis? analyzeResearchCurve(ResearchCurve curve) {
  final n = curve.length;
  if (n < 5) return null;
  final y = curve.y;
  final x = curve.x;
  final w = (n / 150).floor();
  final sm = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    var sum = 0.0;
    var count = 0;
    final start = math.max(0, i - w);
    final end = math.min(n - 1, i + w);
    for (var j = start; j <= end; j++) {
      sum += y[j];
      count++;
    }
    sm[i] = sum / count;
  }

  // Noise around zero before the load picks up also rises and falls by 1.5%, but is no yield point.
  final floor = sm.reduce(math.max) * 0.05;
  var pk = 0;
  var found = false;
  for (var i = 1; i < n; i++) {
    if (sm[i] > sm[pk]) {
      pk = i;
    } else if (sm[i] < sm[pk] * 0.985 && sm[pk] > 0 && sm[pk] >= floor) {
      found = true;
      break;
    }
  }
  if (!found) {
    for (var i = 1; i < n; i++) {
      if (sm[i] > sm[pk]) pk = i;
    }
  }

  var lo = pk;
  if (found) {
    for (var i = pk; i < n; i++) {
      if (sm[i] < sm[lo]) lo = i;
      if (sm[i] > sm[pk]) break;
    }
  }

  var maxAbsX = 0.0;
  for (final v in x) {
    final abs = v.abs();
    if (abs > maxAbsX) maxAbsX = abs;
  }
  final frac = maxAbsX <= 2.0;

  // Initial chord modulus between ~15% and ~45% of peak stress before peak.
  double? modulus;
  if (pk >= 3 && sm[pk] > 0) {
    final targetLo = sm[pk] * 0.15;
    final targetHi = sm[pk] * 0.45;
    int? i1;
    int? i2;
    for (var i = 0; i <= pk; i++) {
      if (i1 == null && sm[i] >= targetLo) i1 = i;
      if (sm[i] <= targetHi) i2 = i;
    }
    if (i1 != null && i2 != null && i2 > i1) {
      final dx = x[i2] - x[i1];
      if (dx > 0) {
        final slope = (sm[i2] - sm[i1]) / dx;
        if (slope.isFinite && slope > 0) modulus = slope;
      }
    }
  }

  return CurveAnalysis(
    peak: sm[pk],
    peakX: x[pk],
    low: sm[lo],
    lowX: x[lo],
    softening: found ? sm[pk] - sm[lo] : 0.0,
    fractionalStrain: frac,
    pointCount: n,
    modulus: modulus,
  );
}

/// Computes effective temperature (°C) from test temperature and either a manual
/// override, a direct temperature shift, or Arrhenius/Eyring rate equivalence:
/// `1/T_eff = 1/T - (R / Ea) * ln(rate / refRate)` (temperatures in Kelvin).
double? computeEffectiveTemp({
  double? testTempC,
  double? strainRate,
  double? refStrainRate,
  double? activationEnergyJ,
  double? shiftC,
  double? manualTeffC,
}) {
  if (manualTeffC != null) return manualTeffC;
  if (testTempC == null) return null;
  if (strainRate != null &&
      strainRate > 0 &&
      refStrainRate != null &&
      refStrainRate > 0 &&
      activationEnergyJ != null &&
      activationEnergyJ > 0) {
    const rGas = 8.314462618;
    final tKelvin = testTempC + 273.15;
    if (tKelvin <= 0) return testTempC;
    final invTeff = (1.0 / tKelvin) + (rGas / activationEnergyJ) * math.log(strainRate / refStrainRate);
    if (invTeff <= 0) return testTempC;
    return (1.0 / invTeff) - 273.15;
  }
  return testTempC + (shiftC ?? 0.0);
}

final _percentRe = RegExp(r'%|percent', caseSensitive: false);
final _strainRe = RegExp(r'strain|ε|\beps', caseSensitive: false);

/// Whether the X axis of [curve] is strain in percent. Its name decides; without a unit, values above 2 do.
bool _strainInPercent(ResearchCurve curve, CurveAnalysis a) {
  if (_percentRe.hasMatch(curve.xName)) return true;
  if (RegExp(r'\b(mm/mm|m/m|in/in)\b|\[-\]|\(-\)', caseSensitive: false).hasMatch(curve.xName)) return false;
  return !a.fractionalStrain;
}

/// Pascals in the pressure unit named in [text], or null.
double? _pascals(String text) => switch (RegExp(r'\b([kmg]?)pa\b', caseSensitive: false).firstMatch(text)?.group(1)) {
  null => null,
  final p => switch (p.toLowerCase()) {
    'k' => 1e3,
    'm' => 1e6,
    'g' => 1e9,
    _ => 1.0,
  },
};

/// What [curve] says for the result row called [name], in that row's [unit]; null when it says nothing about it.
double? curveResultFor(String name, String unit, ResearchCurve curve, CurveAnalysis a) {
  final n = name.toLowerCase();
  final from = _pascals(curve.yName), to = _pascals(unit);
  final scale = from != null && to != null ? from / to : 1.0;
  final isStrain = _strainRe.hasMatch(curve.xName);
  // Slope over a length or a time is no modulus.
  final isOther = !isStrain && RegExp(r'displ|extens|deflect|time|\bmm\b', caseSensitive: false).hasMatch(curve.xName);

  if (RegExp(r'strain at (yield|peak)|(yield|peak) strain|peak x').hasMatch(n)) {
    if (isOther && !n.contains('peak x')) return null;
    if (isOther) return a.peakX;
    final percent = _strainInPercent(curve, a);
    if (_percentRe.hasMatch(unit)) return percent ? a.peakX : a.peakX * 100;
    return percent && unit.trim().isNotEmpty ? a.peakX / 100 : a.peakX;
  }
  if (RegExp(r'soften|stress drop').hasMatch(n)) return a.softening > 0 ? a.softening * scale : null;
  if (n.contains('modulus')) {
    if (a.modulus == null || isOther) return null;
    return a.modulus! * (_strainInPercent(curve, a) ? 100 : 1) * scale;
  }
  if (n.contains('stiffness')) return a.modulus;
  if (n.contains('lower yield')) return a.softening > 0 ? a.low * scale : null;
  if (RegExp(r'yield stress|upper yield|peak').hasMatch(n)) return a.peak * scale;
  return null;
}

/// Mean and sample standard deviation of repeated tests, for one result.
class RepeatStats {
  const RepeatStats(this.count, this.mean, this.sd);
  final int count;
  final double mean;

  /// Null for a single test, which has no spread.
  final double? sd;

  static RepeatStats? of(Iterable<double> values) {
    final v = values.toList();
    if (v.isEmpty) return null;
    final mean = v.reduce((a, b) => a + b) / v.length;
    if (v.length < 2) return RepeatStats(1, mean, null);
    final squares = v.fold(0.0, (a, x) => a + (x - mean) * (x - mean));
    return RepeatStats(v.length, mean, math.sqrt(squares / (v.length - 1)));
  }

  /// "62.4 ± 1.3"
  @override
  String toString() => sd == null ? formatCsvNum(mean, 4) : '${formatCsvNum(mean, 4)} ± ${formatCsvNum(sd!, 2)}';
}

/// Formats a numeric value cleanly without unnecessary trailing zeros.
String formatCsvNum(double v, [int sigFigs = 5]) {
  final rounded = double.parse(v.toStringAsPrecision(sigFigs));
  final s = rounded.toString();
  // "1.5e-10" ends in a zero that belongs to the exponent.
  if (!s.contains('.') || s.contains('e')) return s;
  return s.replaceFirst(RegExp(r'\.?0+$'), '');
}
