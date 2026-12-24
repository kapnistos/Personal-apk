// Reading machine exports and what is worked out from them. Made-up numbers only.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/research/research_csv.dart';

/// A made-up curve: noise at the start, a yield point, softening, then hardening above the yield point.
ResearchCurve _curve({String xName = 'Strain', String yName = 'Stress (MPa)', double xScale = 1}) {
  final x = <double>[], y = <double>[];
  for (var i = 0; i < 100; i++) {
    final e = i / 1000;
    x.add(e * xScale);
    y.add(e < 0.03 ? e * 2000 : (e < 0.05 ? 60 - (e - 0.03) * 500 : 50 + (e - 0.05) * 400));
  }
  return ResearchCurve(xName: xName, yName: yName, x: x, y: y);
}

void main() {
  test('numbers as machines and tables write them', () {
    expect(parseResearchNum('1,5'), 1.5);
    expect(parseResearchNum('1,234,567'), 1234567);
    expect(parseResearchNum('1.234.567'), 1234567);
    expect(parseResearchNum('1\u00a0234.5'), 1234.5);
    expect(parseResearchNum('\u22125'), -5);
    expect(formatCsvNum(1.5e-10), '1.5e-10');
    expect(formatCsvNum(100), '100');
  });

  test('a long preamble does not turn decimal commas into columns', () {
    final csv = parseResearchCsv(
      [
        for (var i = 0; i < 14; i++) 'Machine setting $i: on',
        'Strain;Stress',
        for (var i = 0; i < 30; i++) '0,${i.toString().padLeft(2, '0')};$i,5',
      ].join('\n'),
    );
    expect(csv.delimiter, ';');
    expect(csv.names, ['Strain', 'Stress']);
    expect(csv.cols[1][3], 3.5);
  });

  test('units on their own line join the names', () {
    final csv = parseResearchCsv('Time,Strain,Stress\n(s),(mm/mm),(MPa)\n0,0,0\n1,0.1,20\n2,0.2,30');
    expect(csv.names, ['Time (s)', 'Strain (mm/mm)', 'Stress (MPa)']);
    expect((csv.guessXColumn(), csv.guessYColumn()), (1, 2));
  });

  test('true strain is not plotted against itself', () {
    final csv = parseResearchCsv('True strain,True stress\n0,0\n0.1,20\n0.2,30');
    expect((csv.guessXColumn(), csv.guessYColumn()), (0, 1));
  });

  test('reads UTF-16 and Latin-1 exports', () {
    const text = 'Temp °C;Load\n1,5;2,5\n2,5;3,5';
    final utf16 = Uint8List.fromList([
      0xFF,
      0xFE,
      for (final c in text.codeUnits) ...[c & 0xFF, c >> 8],
    ]);
    expect(decodeResearchText(utf16), text);
    expect(decodeResearchText(Uint8List.fromList(latin1.encode(text))), text);
    expect(readResearchCsv(utf16).$2.names.first, 'Temp °C');
  });

  test('noise before the load picks up is not the yield point', () {
    final c = _curve();
    c.y
      ..[0] = 0.02
      ..[1] = 0.05
      ..[2] = 0.01;
    final a = analyzeResearchCurve(c)!;
    expect(a.peak, closeTo(60, 1));
    expect(a.softening, closeTo(10, 1));
  });

  group('results from a curve', () {
    double? value(String name, String unit, ResearchCurve c) => curveResultFor(name, unit, c, analyzeResearchCurve(c)!);

    test('come in the unit the row asks for', () {
      final fraction = _curve(), percent = _curve(xName: 'Strain (%)', xScale: 100);
      for (final c in [fraction, percent]) {
        expect(value('Strain at yield', '%', c), closeTo(3, 0.01), reason: c.xName);
        expect(value('Modulus', 'MPa', c), closeTo(2000, 1), reason: c.xName);
      }
      expect(value('Yield stress', 'MPa', fraction), closeTo(60, 0.1));
      expect(value('Yield stress', 'GPa', fraction), closeTo(0.06, 0.001));
      expect(value('Yield stress', 'MPa', _curve(yName: 'Stress (kPa)')), closeTo(0.06, 0.001));
      expect(value('Lower yield stress', 'MPa', fraction), closeTo(50, 0.1));
      // Below 2 in all, but the name says percent.
      expect(value('Strain at yield', '%', _curve(xName: 'Strain (%)')), closeTo(0.03, 0.001));
    });

    test('leave out what the curve does not say', () {
      final c = _curve(xName: 'Displacement (mm)');
      expect(value('Modulus', 'MPa', c), isNull);
      expect(value('Strain at yield', '%', c), isNull);
      expect(value('Strain at peak', '%', _curve()), closeTo(3, 0.01), reason: 'not the peak stress');
      expect(value('Density', 'g/cm3', c), isNull);
    });
  });

  test('repeats: mean and sample standard deviation', () {
    final s = RepeatStats.of([60, 62, 64])!;
    expect((s.count, s.mean, s.sd), (3, 62, 2));
    expect('$s', '62 ± 2');
    expect(RepeatStats.of([60])!.sd, isNull);
    expect(RepeatStats.of(const []), isNull);
  });
}
