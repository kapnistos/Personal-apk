// Reading machine exports and what is worked out from them. Made-up numbers only.
import 'dart:convert';
import 'dart:math' as math;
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

  // Exact by hand: straight at 2000 MPa to 60 MPa at 0.03, softening in a line to 50 MPa at 0.05, then up by 80 MPa.
  // The peak here is a sharp corner, which the moving average (1.3% of the points) rounds off by 1%. No real yield point is that sharp.
  double stress(double e) => e <= 0
      ? 0
      : e < 0.03
      ? 2000 * e
      : e < 0.05
      ? 60 - (e - 0.03) * 500
      : 50 + (e - 0.05) * 80;
  List<double> steps(int n, double end) => [for (var i = 0; i < n; i++) end * i / (n - 1)];
  void isKnown(
    List<double> x,
    List<double> y, {
    String xName = 'Strain (mm/mm)',
    double at = 0.03,
    double sign = 1,
    double within = 1,
    String? reason,
  }) {
    final c = ResearchCurve(xName: xName, yName: 'Stress (MPa)', x: x, y: y);
    final a = analyzeResearchCurve(c)!;
    expect(a.peak * sign, closeTo(60, within), reason: reason);
    expect(a.peakX * sign, closeTo(at, 0.0015), reason: reason);
    expect(a.softening, closeTo(10, 2 * within), reason: reason);
    expect(curveResultFor('Modulus', 'MPa', c, a), closeTo(2000, 40), reason: reason);
  }

  group('yield, softening and modulus of a curve with known answers', () {
    double Function() noise(int seed, double sd) {
      final r = math.Random(seed);
      return () => sd * math.sqrt(-2 * math.log(1 - r.nextDouble())) * math.cos(2 * math.pi * r.nextDouble());
    }

    test('clean, noisy, with a toe and with a preload', () {
      for (final n in [101, 501, 2000]) {
        isKnown(steps(n, 0.2), steps(n, 0.2).map(stress).toList(), reason: '$n points');
      }
      final e = noise(5, 0.4), x = steps(2000, 0.2);
      isKnown(x, [for (final v in x) stress(v) + e()], reason: 'noise');
      // The machine takes up slack first: a curved foot of 0.005. The strain is as measured, so it is in there.
      isKnown(x, [for (final v in x) v < 0.01 ? 1e5 * v * v : stress(v - 0.005)], at: 0.035, reason: 'toe');
      isKnown(x, [for (final v in x) stress(v + 0.0025)], at: 0.0275, reason: 'starts at 5 MPa');
    });

    test('a test that goes on to a large strain keeps its yield point and modulus', () {
      // Straight at 2000 MPa to 0.02, rounding off to 60 MPa at 0.04, down to 45 MPa at 0.10, then up again.
      double round(double e) => e < 0.02
          ? 2000 * e
          : e < 0.04
          ? 60 - 20 * math.pow((0.04 - e) / 0.02, 2).toDouble()
          : e < 0.1
          ? 52.5 + 7.5 * math.cos(math.pi * (e - 0.04) / 0.06)
          : 45 + 100 * (e - 0.1);
      for (final (end, n) in [(0.2, 2000), (0.6, 2000), (1.0, 2000), (1.5, 2000), (1.5, 400)]) {
        final x = steps(n, end);
        final a = analyzeResearchCurve(
          ResearchCurve(xName: 'Strain', yName: 'Stress', x: x, y: x.map(round).toList()),
        )!;
        final reason = 'to $end in $n points';
        expect(a.peak, closeTo(60, 0.3), reason: reason);
        expect(a.peakX, closeTo(0.04, 0.0015), reason: reason);
        expect(a.softening, closeTo(15, 0.5), reason: reason);
        expect(a.modulus, closeTo(2000, 20), reason: reason);
      }
    });

    test('a break is not softening', () {
      for (final n in [61, 601, 2000]) {
        final x = steps(n, 0.12);
        isKnown(x, [for (final v in x) v < 0.1 ? stress(v) : 0.0], reason: '$n points');
      }
      // Breaks at 50 MPa, on the way up: nothing softened.
      final x = steps(1001, 0.05);
      final a = analyzeResearchCurve(
        ResearchCurve(xName: 'Strain', yName: 'Stress', x: x, y: [for (final v in x) v < 0.025 ? 2000 * v : 0.0]),
      )!;
      expect(a.peak, closeTo(50, 0.6));
      expect(a.softening, 0);
    });

    test('unloading is not softening, by strain or by time', () {
      final x = [...steps(501, 0.1), for (var i = 1; i < 200; i++) 0.1 - 0.027 * i / 200];
      isKnown(x, [for (var i = 0; i < x.length; i++) i <= 500 ? stress(x[i]) : 54 - 54 * (i - 500) / 200]);
      final t = steps(1500, 150);
      final a = analyzeResearchCurve(
        ResearchCurve(
          xName: 'Time (s)',
          yName: 'Stress',
          x: t,
          y: [for (final s in t) s < 100 ? stress(s / 1000) : math.max(0, 54 - 2 * (s - 100))],
        ),
      )!;
      expect(a.peak, closeTo(60, 1));
      expect(a.softening, closeTo(10, 1));
      // Loaded to 40 MPa and back.
      final back = [...steps(200, 0.02), ...steps(200, 0.02).reversed];
      final elastic = analyzeResearchCurve(
        ResearchCurve(xName: 'Strain', yName: 'Stress', x: back, y: [for (final v in back) 2000 * v]),
      )!;
      expect(elastic.peak, closeTo(40, 0.5));
      expect(elastic.softening, 0);
    });

    test('a preload that relaxes, wobbles or is taken off again is not the yield point', () {
      isKnown(
        [...steps(50, 0.0025), for (var i = 0; i < 50; i++) 0.0025, for (final v in steps(800, 0.2)) v + 0.0025],
        [
          for (final v in steps(50, 0.0025)) 2000 * v,
          for (var i = 0; i < 50; i++) 5 - i / 50,
          for (final v in steps(800, 0.2)) stress(v + 0.002),
        ],
        at: 0.0305,
        reason: 'relaxes',
      );
      final e = noise(1, 0.3), x = steps(1001, 0.2);
      isKnown(x, [for (final v in x) math.max(5.0, stress(v - 0.0175)) + e()], at: 0.0475, reason: 'wobbles');
      final cycle = [
        ...steps(100, 0.01),
        for (var i = 1; i <= 80; i++) 0.01 - 0.0001 * i,
        for (final v in steps(1000, 0.2)) v + 0.002,
      ];
      isKnown(cycle, cycle.map(stress).toList(), reason: 'taken off again');
    });

    test('compression written as negative numbers', () {
      final x = steps(501, 0.2);
      isKnown([for (final v in x) -v], [for (final v in x) -stress(v)], sign: -1);
    });

    test('yield far below the end, as in compression to large strain or a foam', () {
      final x = steps(1500, 0.6);
      isKnown(x, [for (final v in x) v < 0.05 ? stress(v) : 50 + (v - 0.05) * 182], within: 2);
      final foam = steps(1000, 0.8);
      final a = analyzeResearchCurve(
        ResearchCurve(
          xName: 'Strain',
          yName: 'Stress',
          x: foam,
          y: [
            for (final v in foam)
              v < 0.02 ? 50 * v : (v < 0.05 ? 1 - (v - 0.02) * 10 / 3 : (v < 0.5 ? 0.9 : 0.9 + (v - 0.5) * 50)),
          ],
        ),
      )!;
      expect(a.peak, closeTo(1, 0.02));
      expect(a.peakX, closeTo(0.02, 0.005));
      expect(a.softening, closeTo(0.1, 0.02));
    });

    test('too few points say nothing, or only what they show', () {
      ResearchCurve c(List<double> x, List<double> y) => ResearchCurve(xName: 'Strain', yName: 'Stress', x: x, y: y);
      expect(analyzeResearchCurve(c([0, 0.01, 0.02, 0.03], [0, 20, 40, 60])), isNull);
      final a = analyzeResearchCurve(c([0, 0.01, 0.02, 0.03, 0.05], [0, 20, 40, 60, 50]))!;
      expect((a.peak, a.peakX, a.softening, a.modulus), (60, 0.03, 10, null));
    });
  });

  group('which mark is the decimal one', () {
    test('follows from the rest of the file', () {
      final us = parseResearchCsv('Strain,Load\n0.01,"999.5"\n0.02,"1,234"\n0.03,"1,234.5"');
      expect(us.cols[1], [999.5, 1234, 1234.5]);
      final eu = parseResearchCsv('Strain;Load\n0,01;999,5\n0,02;1.234\n0,03;1.234,5');
      expect(eu.cols[1], [999.5, 1234, 1234.5]);
      expect(eu.cols[0], [0.01, 0.02, 0.03]);
    });

    test('three figures behind it stay decimals when nothing says otherwise', () {
      expect(parseResearchCsv('a;b\n0,123;1,234\n0,456;1,235').cols, [
        [0.123, 0.456],
        [1.234, 1.235],
      ]);
      expect(parseResearchCsv('a;b\n0,1;0.123\n0,2;0.456').cols[1], [0.123, 0.456]);
    });
  });

  group('effective temperature', () {
    test('goes the right way with the rate', () {
      // By hand: 1/T = 1/353.15 + 8.314462618/100000 * ln(10) = 0.00283166 + 0.00019145, so 330.786 K.
      final fast = computeEffectiveTemp(
        testTempC: 80,
        strainRate: 1e-2,
        refStrainRate: 1e-3,
        activationEnergyJ: 100000,
      )!;
      expect(fast, closeTo(57.636, 0.01));
      final slow = computeEffectiveTemp(
        testTempC: 80,
        strainRate: 1e-4,
        refStrainRate: 1e-3,
        activationEnergyJ: 100000,
      )!;
      expect(slow, closeTo(105.607, 0.01));
      expect(
        computeEffectiveTemp(testTempC: 80, strainRate: 1, refStrainRate: 1, activationEnergyJ: 1e5),
        closeTo(80, 1e-9),
      );
      expect(computeEffectiveTemp(testTempC: 80, shiftC: -12.5), 67.5);
    });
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

    test('every unit of stress, strain and force', () {
      final a = _curve();
      double? v(String name, String unit, String xName, String yName) => curveResultFor(
        name,
        unit,
        ResearchCurve(xName: xName, yName: yName, x: a.x, y: a.y),
        analyzeResearchCurve(a)!,
      );
      expect(v('Yield stress', 'MPa', 'Strain', 'Stress [N/mm²]'), closeTo(60, 0.1));
      expect(v('Yield stress', 'kPa', 'Strain', 'Stress_MPa'), closeTo(60000, 100));
      expect(v('Yield stress', 'MPa', 'Strain', 'Stress (Pa)'), closeTo(60e-6, 1e-7));
      expect(v('Yield stress', 'MPa', 'Strain', 'Stress (ksi)'), closeTo(60 * 6.894757, 1));
      expect(v('Modulus', 'GPa', 'Strain (mm/mm)', 'Stress (MPa)'), closeTo(2, 0.01));
      expect(v('Modulus', 'MPa', 'Strain (µε)', 'Stress (MPa)'), closeTo(2000e6, 1e6));
      expect(v('Strain at yield', 'mm/mm', 'Strain (%)', 'Stress (MPa)'), closeTo(0.0003, 1e-5));
      expect(v('Strain at yield', '-', 'Strain (mm/mm)', 'Stress (MPa)'), closeTo(0.03, 1e-3));
      expect(v('Peak load', 'N', 'Displacement (mm)', 'Load (kN)'), closeTo(60000, 100));
      expect(v('Stiffness', 'N/mm', 'Displacement (mm)', 'Load (kN)'), closeTo(2e6, 1e3));
      expect(v('Stiffness', 'kN/m', 'Displacement (mm)', 'Load (N)'), closeTo(2000, 1));
      expect(v('Yield stress (MPa)', '', 'Strain', 'Stress (kPa)'), closeTo(0.06, 0.001));
    });

    test('a load is no stress, and one result is not another', () {
      final load = _curve(xName: 'Displacement (mm)', yName: 'Load (N)');
      for (final (name, unit) in [('Yield stress', 'MPa'), ('Yield stress', ''), ('Strain softening', 'MPa')]) {
        expect(value(name, unit, load), isNull, reason: name);
      }
      final c = _curve(xName: 'True strain', yName: 'True stress (MPa)');
      for (final (name, unit) in [
        ('Yield stress at 0.2% offset', 'MPa'),
        ('Engineering yield stress', 'MPa'),
        ('Strain hardening modulus', 'MPa'),
        ('Peak temperature', '°C'),
        ('Peak load', 'N'),
        ('Strain softening', '%'),
      ]) {
        expect(value(name, unit, c), isNull, reason: name);
      }
      expect(value('True yield stress', 'MPa', c), closeTo(60, 0.1));
    });

    test('leave out what the curve does not say', () {
      final c = _curve(xName: 'Displacement (mm)');
      expect(value('Modulus', 'MPa', c), isNull);
      expect(value('Strain at yield', '%', c), isNull);
      expect(value('Strain at peak', '%', _curve()), closeTo(3, 0.01), reason: 'not the peak stress');
      expect(value('Density', 'g/cm3', c), isNull);
    });
  });

  group('results an earlier version filled in', () {
    List<Map<String, dynamic>> saved(Map<String, (String, String)> rows) => [
      for (final MapEntry(:key, :value) in rows.entries) {'n': key, 'u': value.$1, 'v': value.$2},
    ];

    test('a modulus from strain in percent is found, right ones and typed ones are left alone', () {
      final c = _curve(xName: 'Strain (%)', xScale: 100),
          a = analyzeResearchCurve(_curve(xName: 'Strain (%)', xScale: 100))!;
      // As it was then: the slope per percent, and the rest right.
      final rows = saved({
        'Yield stress': ('MPa', '60'),
        'Strain at yield': ('%', '3'),
        'Strain softening': ('MPa', '10'),
        'Modulus': ('MPa', '20'),
      });
      final found = outdatedResults(rows, c, a);
      expect(found.keys, [3]);
      expect(found[3], closeTo(2000, 1));
      expect(outdatedResults(saved({'Modulus': ('MPa', '1850')}), c, a), isEmpty, reason: 'typed by hand');
      expect(outdatedResults(rows, c, null), isEmpty);
    });

    test('softening down to a break, and a stress from a load', () {
      final x = steps(601, 0.12);
      final c = ResearchCurve(
        xName: 'Strain',
        yName: 'Stress (MPa)',
        x: x,
        y: [for (final v in x) v < 0.1 ? stress(v) : 0.0],
      );
      const then = CurveAnalysis(
        peak: 59.64,
        peakX: 0.0306,
        low: 0,
        lowX: 0.104,
        softening: 59.64,
        fractionalStrain: true,
        pointCount: 601,
        modulus: 2000,
      );
      final found = outdatedResults(
        saved({'Yield stress': ('MPa', '59.64'), 'Strain softening': ('MPa', '59.64')}),
        c,
        then,
      );
      expect(found.keys, [1]);
      expect(found[1], closeTo(10, 1));
      final load = _curve(yName: 'Load (N)');
      expect(outdatedResults(saved({'Yield stress': ('MPa', '60')}), load, analyzeResearchCurve(load)), {0: null});
    });
  });

  test('repeats: mean and sample standard deviation', () {
    final s = RepeatStats.of([60, 62, 64])!;
    expect((s.count, s.mean, s.sd), (3, 62, 2));
    expect('$s', '62 ± 2');
    // Squares 4 + 4 over n - 1 = 2, not over n = 3 (1.63).
    expect('${RepeatStats.of([12340, 12350, 12363])}', '12351 ± 12');
    expect('${RepeatStats.of([0.0301, 0.0304])}', '0.03025 ± 0.00021');
    expect('${RepeatStats.of([5, 5])}', '5 ± 0');
    expect(RepeatStats.of([60])!.sd, isNull);
    expect(RepeatStats.of(const []), isNull);
  });
}
