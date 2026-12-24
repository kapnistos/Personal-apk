import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Parses a numeric value from a CSV cell or research field, supporting both dot
/// and comma decimals (e.g. `12,34` or `1,234.56`).
///
/// [decimal] says which of the two marks decimals when the file it comes from makes that clear: "1,234" on its own can
/// be either.
double? parseResearchNum(Object? v, {String? decimal}) {
  if (v == null) return null;
  if (v is num) return v.isFinite ? v.toDouble() : null;
  var s = '$v'.trim();
  if (s.isEmpty) return null;
  // Ordinary, non-breaking and thin spaces group digits; a typographic minus comes from pasted tables.
  s = s.replaceAll(RegExp(r'\s'), '').replaceAll('\u2212', '-');
  final groups = switch (decimal) {
    '.' => RegExp(r'^[-+]?[1-9]\d{0,2}(,\d{3})+(?!\d)'),
    ',' => RegExp(r'^[-+]?[1-9]\d{0,2}(\.\d{3})+(?!\d)'),
    _ => null,
  };
  if (groups != null && groups.hasMatch(s)) s = s.replaceAll(decimal == '.' ? ',' : '.', '');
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
    return line.trim().split(RegExp(r'\s+')).map((s) => s.trim().replaceAll(RegExp(r'^"|"$'), '')).toList();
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

/// Whether the numbers of a file have a decimal dot or a decimal comma, or null when they don't show it.
String? _decimalMark(Iterable<List<String>> rows) {
  // Not three figures after it, or both in one number: those are the ones that leave no doubt.
  final dot = RegExp(r'^[-+]?(\d{1,3}(,\d{3})+\.\d+|\d*\.(\d{1,2}|\d{4,}))(e[-+]?\d+)?$', caseSensitive: false);
  final comma = RegExp(r'^[-+]?(\d{1,3}(\.\d{3})+,\d+|\d*,(\d{1,2}|\d{4,}))(e[-+]?\d+)?$', caseSensitive: false);
  var dots = false, commas = false;
  for (final r in rows) {
    for (final c in r) {
      dots = dots || dot.hasMatch(c);
      commas = commas || comma.hasMatch(c);
    }
    if (dots && commas) return null;
  }
  return dots ? '.' : (commas ? ',' : null);
}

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
  final names = [for (var i = 0; i < width; i++) (i < head.length && head[i].isNotEmpty) ? head[i] : 'Column ${i + 1}'];
  final decimal = _decimalMark(rows.skip(ds));
  final cols = List.generate(width, (_) => <double?>[]);
  for (final r in rows.sublist(ds)) {
    if (r.length < width) continue;
    for (var i = 0; i < width; i++) {
      cols[i].add(parseResearchNum(r[i], decimal: decimal));
    }
  }
  if (cols.first.isEmpty) {
    throw const FormatException('No numeric data rows found');
  }
  return ParsedCsv(names: names, cols: cols, delimiter: delimiter);
}

/// Downsampled (x, y) curve stored on a test record, compatible with Research Organizer's `curve`.
class ResearchCurve {
  const ResearchCurve({required this.xName, required this.yName, required this.x, required this.y, this.file = ''});

  final String xName;
  final String yName;
  final List<double> x;
  final List<double> y;
  final String file;

  bool get isEmpty => x.isEmpty || y.isEmpty;
  int get length => math.min(x.length, y.length);

  Map<String, dynamic> toJson() => {'xn': xName, 'yn': yName, 'x': x, 'y': y, if (file.isNotEmpty) 'file': file};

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
  return ResearchCurve(xName: parsed.names[xIndex], yName: parsed.names[yIndex], x: xs, y: ys, file: file);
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

/// The loading part of a test, turned so that both axes go up: compression is often written down as negative numbers.
/// Points where the strain goes back (unloading, a preload cycle) are left out, and so is what comes after the
/// specimen breaks or the load is taken off: neither says anything about yield or softening.
(List<double>, List<double>, double, double) _loadingPart(ResearchCurve curve) {
  final n = curve.length;
  final top = curve.y.take(n).reduce(math.max), bottom = curve.y.take(n).reduce(math.min);
  final ySign = -bottom > top ? -1.0 : 1.0;
  final allY = [for (var i = 0; i < n; i++) curve.y[i] * ySign];
  var peak = 0;
  for (var i = 1; i < n; i++) {
    if (allY[i] > allY[peak]) peak = i;
  }
  final xSign = curve.x[peak] < curve.x[0] ? -1.0 : 1.0;
  final allX = [for (var i = 0; i < n; i++) curve.x[i] * xSign];

  final x = <double>[], y = <double>[];
  final shake = 4 * _noise(allX);
  var furthest = double.negativeInfinity;
  for (var i = 0; i < n; i++) {
    if (allX[i] < furthest - shake) continue;
    x.add(allX[i]);
    y.add(allY[i]);
    // The middle one of three, so a single wrong reading does not end the test.
    final a = allX[math.max(0, i - 1)], b = allX[i], c = allX[math.min(n - 1, i + 1)];
    furthest = math.max(furthest, math.max(math.min(a, b), math.min(math.max(a, b), c)));
  }
  final end = _endOfTest(x, y);
  return (x.sublist(0, end), y.sublist(0, end), xSign, ySign);
}

/// How many points there are before the stress falls away for good: down to under half of the highest, about as steep
/// as it went up or steeper. Softening is much more gradual.
int _endOfTest(List<double> x, List<double> y) {
  final n = y.length;
  var peak = 0;
  for (var i = 1; i < n; i++) {
    if (y[i] > y[peak]) peak = i;
  }
  final top = y[peak];
  final after = y.lastIndexWhere((v) => v >= top / 2) + 1;
  if (top <= 0 || after >= n) return n;
  final i1 = y.indexWhere((v) => v >= top * 0.15), i2 = y.indexWhere((v) => v >= top * 0.45);
  final dx = x[i2] - x[i1];
  final stiffness = dx > 0 ? (y[i2] - y[i1]) / dx : double.infinity;
  final step = math.max(1, n ~/ 150);
  bool fallsAway(int from, int to) {
    final drop = y[from] - y[to];
    return drop > 0 && (drop > stiffness * (x[to] - x[from]) / 2 || (to - from == 1 && drop > top * 0.3));
  }

  // One point first: a slow recording breaks between two of them.
  if (after - 1 < peak || !fallsAway(after - 1, after)) return n;
  var last = after - 1;
  while (last - step >= peak && fallsAway(last - step, last)) {
    last -= step;
  }
  // The fall can begin somewhere inside the last step.
  return (step > 1 ? math.max(peak, last - step) : last) + 1;
}

List<double> _smoothed(List<double> y, int w) {
  final n = y.length;
  return [
    for (var i = 0; i < n; i++)
      () {
        var sum = 0.0;
        final start = math.max(0, i - w), end = math.min(n - 1, i + w);
        for (var j = start; j <= end; j++) {
          sum += y[j];
        }
        return sum / (end - start + 1);
      }(),
  ];
}

/// The spread of the measuring noise, from how much each point is off the line through its neighbours. Too few points
/// lie too far apart to tell noise from the shape of the curve.
double _noise(List<double> y) {
  if (y.length < 50) return 0;
  final off = [for (var i = 1; i < y.length - 1; i++) (y[i - 1] - 2 * y[i] + y[i + 1]).abs()]..sort();
  return off[off.length ~/ 2] / (0.6745 * math.sqrt(6));
}

/// Computes smoothed peak (yield), post-yield minimum, and strain softening (stress drop), starting from the
/// moving average and 1.5% drop of Research Organizer.
CurveAnalysis? analyzeResearchCurve(ResearchCurve curve) {
  if (curve.length < 5) return null;
  final (x, y, xSign, ySign) = _loadingPart(curve);
  final n = y.length;
  if (n < 3) return null;

  final w = curve.length ~/ 150;
  final sm = _smoothed(y, w);
  // A dip has to stand out from the noise as well, but a clear one always counts.
  final dip = math.min(4 * _noise(y) / math.sqrt(2 * w + 1), y.reduce(math.max) * 0.05);
  final range = x.reduce(math.max) - x.first;

  // Noise around zero before the load picks up also rises and falls by 1.5%, but is no yield point.
  final floor = sm.reduce(math.max) * 0.05;
  var pk = 0;
  var found = false;
  for (var i = 1; i < n; i++) {
    if (sm[i] > sm[pk]) {
      pk = i;
    } else if (sm[pk] > 0 && sm[pk] >= floor && sm[i] < sm[pk] - math.max(sm[pk] * 0.015, dip)) {
      // A preload that relaxed: the stress goes on to twice as much, as steep as it came. After yield that takes far
      // more strain.
      final twice = sm.indexWhere((v) => v >= 2 * sm[pk], i);
      if (twice > 0 && x[twice] - x[pk] <= math.max(3 * (x[pk] - x.first), range * 0.05)) {
        pk = i = twice;
        continue;
      }
      found = true;
      break;
    }
  }
  if (!found) {
    for (var i = 1; i < n; i++) {
      if (sm[i] > sm[pk]) pk = i;
    }
  }

  // A test that goes on long after yield has few points before it, and an average over many of them would flatten the
  // straight part (half the modulus at a strain of 1.5) and shift the yield point.
  final fine = math.min(w, pk ~/ 20);
  final sharp = fine < w ? _smoothed(y, fine) : sm;
  if (fine < w) {
    final from = math.max(0, pk - 2 * w), to = math.min(n - 1, pk + (found ? 2 * w : w));
    for (var i = from; i <= to; i++) {
      if (sharp[i] > sharp[pk]) pk = i;
    }
  }
  final peak = sharp[pk];

  var lo = pk, low = peak;
  if (found) {
    for (var i = pk; i < n; i++) {
      if (sm[i] < low) low = sm[lo = i];
      if (sm[i] > peak) break;
    }
  }

  var maxAbsX = 0.0;
  for (final v in curve.x) {
    final abs = v.abs();
    if (abs > maxAbsX) maxAbsX = abs;
  }
  final frac = maxAbsX <= 2.0;

  // Initial chord modulus between ~15% and ~45% of peak stress before peak.
  double? modulus;
  if (pk >= 3 && peak > 0) {
    final targetLo = peak * 0.15;
    final targetHi = peak * 0.45;
    int? i1;
    int? i2;
    for (var i = 0; i <= pk; i++) {
      if (i1 == null && sharp[i] >= targetLo) i1 = i;
      if (sharp[i] <= targetHi) i2 = i;
    }
    if (i1 != null && i2 != null && i2 > i1) {
      final dx = x[i2] - x[i1];
      if (dx > 0) {
        final slope = (sharp[i2] - sharp[i1]) / dx;
        if (slope.isFinite && slope > 0) modulus = slope;
      }
    }
  }

  return CurveAnalysis(
    peak: peak * ySign,
    peakX: x[pk] * xSign,
    low: low * ySign,
    lowX: x[lo] * xSign,
    softening: found ? peak - low : 0.0,
    fractionalStrain: frac,
    pointCount: curve.length,
    modulus: modulus,
  );
}

/// Computes effective temperature (°C) from test temperature and either a manual
/// override, a direct temperature shift, or Arrhenius/Eyring rate equivalence:
/// `1/T_eff = 1/T + (R / Ea) * ln(rate / refRate)` (temperatures in Kelvin): faster acts like colder. With both rates
/// and Ea given, [shiftC] is not used.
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

/// How many of the unit named in [text] make a strain of 1, or null when it names none.
double? _strainScale(String text) {
  final t = text.toLowerCase();
  if (RegExp('%|percent').hasMatch(t)) return 100;
  if (t.contains('‰')) return 1e3;
  if (RegExp(r'[µμ]ε|[µμu]strain|microstrain|[µμu]m/m\b').hasMatch(t)) return 1e6;
  if (RegExp(r'\b(mm/mm|m/m|in/in)\b|[\[(][-–][\])]').hasMatch(t)) return 1;
  return null;
}

/// Pascals in the pressure unit named in [text], or null.
double? _pascals(String text) {
  final pa = RegExp(r'(?<![a-z])([kmg]?)pa(?![a-z])', caseSensitive: false).firstMatch(text)?.group(1)?.toLowerCase();
  if (pa != null) return const {'': 1.0, 'k': 1e3, 'm': 1e6, 'g': 1e9}[pa];
  final perArea = RegExp(r'(?<![A-Za-z])(k?)N\s*/\s*(mm|m)\s*(?:²|\^?2)').firstMatch(text);
  if (perArea != null) return (perArea.group(1) == 'k' ? 1e3 : 1.0) * (perArea.group(2) == 'mm' ? 1e6 : 1.0);
  final psi = RegExp(r'(?<![a-z])(psi|ksi)(?![a-z])', caseSensitive: false).firstMatch(text)?.group(1)?.toLowerCase();
  return const {'psi': 6894.757293, 'ksi': 6894757.293}[psi];
}

/// Newtons in the force unit named in [text], or null.
double? _newtons(String text) => switch (RegExp(r'(?<![A-Za-z/])([kKmM]?)N(?![A-Za-z/])').firstMatch(text)?.group(1)) {
  null => null,
  'k' || 'K' => 1e3,
  'm' => 1e-3,
  'M' => 1e6,
  _ => 1.0,
};

/// Metres in the length unit named in [text], or null.
double? _metres(String text) => const {
  'mm': 1e-3,
  'cm': 1e-2,
  'm': 1.0,
  'µm': 1e-6,
  'μm': 1e-6,
  'um': 1e-6,
}[RegExp(r'(?<![A-Za-zµμ/])([mcµμu]?m)(?![A-Za-z/])').firstMatch(text)?.group(1)];

/// What [curve] says for the result row called [name], in that row's [unit]; null when it says nothing about it. Better
/// an empty row than a number that means something else.
double? curveResultFor(String name, String unit, ResearchCurve curve, CurveAnalysis a) {
  final n = name.toLowerCase();
  // "Yield stress (MPa)" with the unit left empty.
  final inName = RegExp(r'[(\[]([^()\[\]]+)[)\]]\s*$').firstMatch(name)?.group(1) ?? '';
  final u = unit.trim().isNotEmpty || (_pascals(inName) ?? _newtons(inName) ?? _strainScale(inName)) == null
      ? unit.trim()
      : inName;
  final xn = curve.xName.toLowerCase(), yn = curve.yName.toLowerCase();

  final isStrain =
      !xn.contains('strain rate') && (RegExp(r'strain|ε|\beps|elongation').hasMatch(xn) || _strainScale(xn) != null);
  // Slope over a length or a time is no modulus.
  final isOther = !isStrain && RegExp(r'displ|extens|deflect|position|time|temp|rate|load|force|\bmm\b').hasMatch(xn);
  // Without a unit, values above 2 are taken for percent.
  final perStrain = _strainScale(xn) ?? (a.fractionalStrain ? 1.0 : 100.0);

  final stressUnit = _pascals(curve.yName);
  final isForce =
      stressUnit == null &&
      !RegExp('stress|σ').hasMatch(yn) &&
      (RegExp('load|force').hasMatch(yn) || _newtons(curve.yName) != null);
  final isStress =
      !isForce &&
      !yn.contains('modulus') &&
      (stressUnit != null ||
          RegExp('stress|σ').hasMatch(yn) ||
          !RegExp('strain|ε|temp|time|displ|extens|deflect').hasMatch(yn));

  /// A height on the curve, in the row's unit.
  double? height(double v) {
    if (isForce) {
      if (n.contains('stress') || (u.isNotEmpty && _newtons(u) == null)) return null;
      final from = _newtons(curve.yName), to = _newtons(u);
      return from != null && to != null ? v * from / to : v;
    }
    if (!isStress || RegExp('load|force').hasMatch(n) || (u.isNotEmpty && _pascals(u) == null)) return null;
    final to = _pascals(u);
    return stressUnit != null && to != null ? v * stressUnit / to : v;
  }

  final isTrue = RegExp(r'\btrue\b'), isNominal = RegExp(r'\b(engineering|nominal|eng)\b');
  if (isTrue.hasMatch(n) && isNominal.hasMatch('$xn $yn')) return null;
  if (isNominal.hasMatch(n) && isTrue.hasMatch('$xn $yn')) return null;
  // The curve is only read for its own yield point, not for one from an offset line.
  if (RegExp(r'offset|proof|\brp ?0|0[.,]2 ?%').hasMatch('$n $u')) return null;

  if (RegExp(r'strain at (yield|peak)|(yield|peak) strain|peak x').hasMatch(n)) {
    if (isOther) return n.contains('peak x') ? a.peakX : null;
    if (u.isEmpty) return a.peakX;
    final to = _strainScale(u) ?? (RegExp(r'^([-–]|1|ε|strain)$').hasMatch(u) ? 1.0 : null);
    return to == null ? null : a.peakX / perStrain * to;
  }
  if (RegExp(r'soften|stress drop').hasMatch(n)) return a.softening > 0 ? height(a.softening) : null;

  final slope = a.modulus;
  if (n.contains('modulus') || (n.contains('stiffness') && isStrain)) {
    // Those are read from another part of the curve, or from another test.
    if (RegExp('harden|secant|tangent|storage|loss|shear|bulk|relax|creep').hasMatch(n)) return null;
    if (slope == null || !isStress || isOther) return null;
    if (!isStrain && !a.fractionalStrain) return null;
    return height(slope * perStrain);
  }
  if (n.contains('stiffness')) {
    final row = RegExp(r'([kmM]?N)\s*/\s*([mcµμu]?m)(?![\w²^])').firstMatch(u);
    if (slope == null || !isForce || (u.isNotEmpty && row == null)) return null;
    final force = _newtons(curve.yName), length = _metres(curve.xName);
    if (row == null || force == null || length == null) return slope;
    return slope * force / length / _newtons(row.group(1)!)! * _metres(row.group(2)!)!;
  }
  if (n.contains('lower yield')) return a.softening > 0 ? height(a.low) : null;
  if (RegExp('strain|displ|extens|deflect|time|temp|energy|work').hasMatch(n)) return null;
  if (RegExp('yield stress|upper yield|peak').hasMatch(n)) return height(a.peak);
  return null;
}

/// Results that were filled in from [curve] earlier and come out differently now, by their place in [results]. The
/// value is what the curve says now, or null when it says nothing about that row.
///
/// Only a value that is still exactly what an earlier Auto-fill wrote (known from [saved], the summary kept with it)
/// counts: one the owner typed is theirs.
Map<int, double?> outdatedResults(
  List<Map<String, dynamic>> results,
  ResearchCurve curve,
  CurveAnalysis? saved, {
  CurveAnalysis? now,
}) {
  if (saved == null) return const {};
  bool same(double a, double b, double within) => (a - b).abs() <= within * math.max(a.abs(), b.abs());
  final filled = <int>{};
  void was(String pattern, List<double?> values) {
    final re = RegExp(pattern, caseSensitive: false);
    final i = results.indexWhere((r) => re.hasMatch('${r['n']}'));
    final v = i < 0 ? null : parseResearchNum(results[i]['v']);
    if (v != null && values.any((x) => x != null && x != 0 && same(x, v, 0.0006))) filled.add(i);
  }

  was('yield stress|upper yield|peak', [saved.peak]);
  was('strain at yield|yield strain|peak x', [saved.peakX, saved.peakX * 100]);
  was('soften|stress drop', [saved.softening]);
  was('modulus|stiffness', [saved.modulus]);
  if (filled.isEmpty) return const {};

  now ??= analyzeResearchCurve(curve);
  final out = <int, double?>{};
  for (final i in filled) {
    final v = now == null ? null : curveResultFor('${results[i]['n']}', '${results[i]['u'] ?? ''}', curve, now);
    if (v == null || !same(v, parseResearchNum(results[i]['v'])!, 0.02)) out[i] = v;
  }
  return out;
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

  /// "62.4 ± 1.3": the mean goes as far as the first two figures of its spread.
  @override
  String toString() {
    final sd = this.sd;
    if (sd == null || sd == 0) return '${formatCsvNum(mean)}${sd == null ? '' : ' ± 0'}';
    final digits = 1 - (math.log(sd) / math.ln10).floor();
    final shown = digits > 0 && digits <= 20 ? double.parse(mean.toStringAsFixed(digits)) : mean.roundToDouble();
    return '${formatCsvNum(shown, 15)} ± ${formatCsvNum(sd, 2)}';
  }
}

/// Formats a numeric value cleanly without unnecessary trailing zeros.
String formatCsvNum(double v, [int sigFigs = 5]) {
  final rounded = double.parse(v.toStringAsPrecision(sigFigs));
  final s = rounded.toString();
  // "1.5e-10" ends in a zero that belongs to the exponent.
  if (!s.contains('.') || s.contains('e')) return s;
  return s.replaceFirst(RegExp(r'\.?0+$'), '');
}
