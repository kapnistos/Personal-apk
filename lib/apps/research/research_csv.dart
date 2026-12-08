import 'dart:math' as math;

/// Parses a numeric value from a CSV cell or research field, supporting both dot
/// and comma decimals (e.g. `12,34` or `1,234.56`).
double? parseResearchNum(Object? v) {
  if (v == null) return null;
  if (v is num) return v.isFinite ? v.toDouble() : null;
  var s = '$v'.trim();
  if (s.isEmpty) return null;
  s = s.replaceAll(' ', '');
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
    s = s.replaceAll(',', '.');
  }
  final parsed = double.tryParse(s);
  return parsed != null && parsed.isFinite ? parsed : null;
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

  /// Best-guess Y axis column (stress, load, force, modulus, or temperature).
  int guessYColumn() => _guessCol(
    RegExp(r'stress|σ|mpa|true|load|force|modulus|temp', caseSensitive: false),
    columnCount > 1 ? 1 : 0,
  );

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
  final head = ds > 0 ? rows[ds - 1] : const <String>[];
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

  var pk = 0;
  var found = false;
  for (var i = 1; i < n; i++) {
    if (sm[i] > sm[pk]) {
      pk = i;
    } else if (sm[i] < sm[pk] * 0.985 && sm[pk] > 0) {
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

/// Formats a numeric value cleanly without unnecessary trailing zeros.
String formatCsvNum(double v, [int sigFigs = 5]) {
  final rounded = double.parse(v.toStringAsPrecision(sigFigs));
  final s = rounded.toString();
  if (!s.contains('.')) return s;
  return s.replaceFirst(RegExp(r'\.?0+$'), '');
}
