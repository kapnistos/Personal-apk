import 'package:flutter_test/flutter_test.dart';
import 'package:hub/shell/quick_calc.dart';

void main() {
  group('tryQuickAnswer — math expressions', () {
    test('basic arithmetic operators', () {
      expect(tryQuickAnswer('42 * 1.19')?.title, '49.98');
      expect(tryQuickAnswer('42 * 1.19')?.copyValue, '49.98');
      expect(tryQuickAnswer('10 + 25')?.title, '35');
      expect(tryQuickAnswer('100 - 37')?.title, '63');
      expect(tryQuickAnswer('12 / 5')?.title, '2.4');
      expect(tryQuickAnswer('12 ÷ 4')?.title, '3');
      expect(tryQuickAnswer('6 × 7')?.title, '42');
      expect(tryQuickAnswer('6 x 7')?.title, '42');
      expect(tryQuickAnswer('6x7')?.title, '42');
      expect(tryQuickAnswer('6 X 7')?.title, '42');
      expect(tryQuickAnswer('2^10')?.title, '1024');
    });

    test('operator precedence and associativity', () {
      expect(tryQuickAnswer('2 + 3 * 4')?.title, '14');
      expect(tryQuickAnswer('20 - 12 / 3')?.title, '16');
      expect(tryQuickAnswer('10 - 3 - 2')?.title, '5');
      expect(tryQuickAnswer('20 / 4 / 2')?.title, '2.5');
      expect(tryQuickAnswer('2^3^2')?.title, '512');
      expect(tryQuickAnswer('2 * 3^2')?.title, '18');
    });

    test('parentheses and unary minus', () {
      expect(tryQuickAnswer('(120 + 35) / 3')?.title, '51.6667');
      expect(tryQuickAnswer('(2 + 3) * 4')?.title, '20');
      expect(tryQuickAnswer('((1 + 2) * (3 + 4)) - 1')?.title, '20');
      expect(tryQuickAnswer('(2 + 3) x (4 + 1)')?.title, '25');
      expect(tryQuickAnswer('-5 + 12')?.title, '7');
      expect(tryQuickAnswer('10 - -3')?.title, '13');
      expect(tryQuickAnswer('-(2 + 3) * 4')?.title, '-20');
      expect(tryQuickAnswer('2 * -3')?.title, '-6');
      expect(tryQuickAnswer('2^-3')?.title, '0.125');
      expect(tryQuickAnswer('(-2)^2')?.title, '4');
      expect(tryQuickAnswer('-2^2')?.title, '-4');
    });

    test('percentages (X% of Y)', () {
      final res = tryQuickAnswer('15% of 240');
      expect(res, isNotNull);
      expect(res!.title, '36');
      expect(res.copyValue, '36');
      expect(res.subtitle, '15% of 240');

      expect(tryQuickAnswer('12.5% of 80')?.title, '10');
      expect(tryQuickAnswer('25% OF 200')?.title, '50');
      expect(tryQuickAnswer('10% of (50 + 50)')?.title, '10');
      expect(tryQuickAnswer('15% of foo'), isNull);
    });

    test('clean number formatting without floating-point artifacts', () {
      expect(tryQuickAnswer('0.1 + 0.2')?.title, '0.3');
      expect(tryQuickAnswer('0.3 - 0.1')?.title, '0.2');
      expect(tryQuickAnswer('1.005 * 2')?.title, '2.01');
      expect(tryQuickAnswer('0 * -5')?.title, '0');
    });
  });

  group('tryQuickAnswer — returns null when not a valid calculation', () {
    test('plain numbers with no operator', () {
      expect(tryQuickAnswer('2026'), isNull);
      expect(tryQuickAnswer('42'), isNull);
      expect(tryQuickAnswer('12.50'), isNull);
      expect(tryQuickAnswer('-42'), isNull);
      expect(tryQuickAnswer('(42)'), isNull);
      expect(tryQuickAnswer('  100  '), isNull);
    });

    test('ISO dates return null', () {
      expect(tryQuickAnswer('2026-12-23'), isNull);
      expect(tryQuickAnswer('2026-1-5'), isNull);
      expect(tryQuickAnswer('1999-01-01'), isNull);
    });

    test('division by zero, NaN, and overflow return null', () {
      expect(tryQuickAnswer('10 / 0'), isNull);
      expect(tryQuickAnswer('0 / 0'), isNull);
      expect(tryQuickAnswer('5 / (3 - 3)'), isNull);
      expect(tryQuickAnswer('10 ÷ 0'), isNull);
      expect(tryQuickAnswer('10^1000'), isNull);
      expect(tryQuickAnswer('(-1)^0.5'), isNull);
    });

    test('invalid expressions and plain words return null', () {
      expect(tryQuickAnswer(''), isNull);
      expect(tryQuickAnswer('   '), isNull);
      expect(tryQuickAnswer('hello'), isNull);
      expect(tryQuickAnswer('box'), isNull);
      expect(tryQuickAnswer('2x'), isNull);
      expect(tryQuickAnswer('x2'), isNull);
      expect(tryQuickAnswer('1 +'), isNull);
      expect(tryQuickAnswer('* 5'), isNull);
      expect(tryQuickAnswer('(1 + 2'), isNull);
      expect(tryQuickAnswer('1 + 2)'), isNull);
      expect(tryQuickAnswer('()'), isNull);
      expect(tryQuickAnswer('1.2.3 + 4'), isNull);
    });
  });

  group('tryQuickAnswer — unit conversions', () {
    test('length conversions', () {
      final kmToMi = tryQuickAnswer('5 km to mi');
      expect(kmToMi, isNotNull);
      expect(kmToMi!.title, '3.1069 mi');
      expect(kmToMi.copyValue, '3.1069');

      expect(tryQuickAnswer('1000 mm to m')?.title, '1 m');
      expect(tryQuickAnswer('100 cm in m')?.title, '1 m');
      expect(tryQuickAnswer('1 in to cm')?.title, '2.54 cm');
      expect(tryQuickAnswer('12 inches -> ft')?.title, '1 ft');
      expect(tryQuickAnswer('12 in in ft')?.title, '1 ft');
      expect(tryQuickAnswer('1 ft to in')?.title, '12 in');
      expect(tryQuickAnswer('3 feet to yd')?.title, '1 yd');
      expect(tryQuickAnswer('1 mile to km')?.title, '1.6093 km');
      expect(tryQuickAnswer('2 KM TO M')?.title, '2000 m');
    });

    test('mass conversions', () {
      final kgToLb = tryQuickAnswer('80 kg in lb');
      expect(kgToLb, isNotNull);
      expect(kgToLb!.title, '176.3698 lb');
      expect(kgToLb.copyValue, '176.3698');

      expect(tryQuickAnswer('1000 mg to g')?.title, '1 g');
      expect(tryQuickAnswer('2.5 kg to g')?.title, '2500 g');
      expect(tryQuickAnswer('1 lb to oz')?.title, '16 oz');
      expect(tryQuickAnswer('16 oz -> lbs')?.title, '1 lb');
    });

    test('volume conversions', () {
      expect(tryQuickAnswer('1000 ml to l')?.title, '1 L');
      expect(tryQuickAnswer('2.5 liters to ml')?.title, '2500 ml');
      expect(tryQuickAnswer('1 litre in ml')?.title, '1000 ml');
      expect(tryQuickAnswer('1 gal to cups')?.title, '16 cup');
      expect(tryQuickAnswer('1 gallon to l')?.title, '3.7854 L');
      expect(tryQuickAnswer('8 cups -> gal')?.title, '0.5 gal');
    });

    test('temperature conversions', () {
      final fToC = tryQuickAnswer('72 f to c');
      expect(fToC, isNotNull);
      expect(fToC!.title, '22.2222 °C');
      expect(fToC.copyValue, '22.2222');

      expect(tryQuickAnswer('0 c to f')?.title, '32 °F');
      expect(tryQuickAnswer('100 celsius in fahrenheit')?.title, '212 °F');
      expect(tryQuickAnswer('-40 °c -> °f')?.title, '-40 °F');
      expect(tryQuickAnswer('0 c to k')?.title, '273.15 K');
      expect(tryQuickAnswer('273.15 kelvin to c')?.title, '0 °C');
    });

    test('data conversions (1024-based)', () {
      expect(tryQuickAnswer('1 gb to mb')?.title, '1024 MB');
      expect(tryQuickAnswer('2048 kb in mb')?.title, '2 MB');
      expect(tryQuickAnswer('1 tb -> gb')?.title, '1024 GB');
      expect(tryQuickAnswer('512 MB to GB')?.title, '0.5 GB');
    });

    test('incompatible or unknown units return null', () {
      expect(tryQuickAnswer('5 km to kg'), isNull);
      expect(tryQuickAnswer('10 c to lb'), isNull);
      expect(tryQuickAnswer('5 apples to oranges'), isNull);
    });
  });

  group('tryQuickAnswer — amounts as they are written here', () {
    test('decimal commas, grouped thousands and money signs', () {
      expect(tryQuickAnswer('12,50 * 3')?.title, '37.5');
      expect(tryQuickAnswer('€12,50 * 3')?.title, '37.5');
      expect(tryQuickAnswer('€ 12,50 + 1')?.title, '13.5');
      expect(tryQuickAnswer('1.250,50 + 1')?.title, '1251.5');
      expect(tryQuickAnswer('1,250.50 + 1')?.title, '1251.5');
      expect(tryQuickAnswer('1.000.000 / 4')?.title, '250000');
      expect(tryQuickAnswer('1,2,3 + 4'), isNull);
      expect(tryQuickAnswer('12 * 3 =')?.title, '36');
      expect(tryQuickAnswer('12,50'), isNull);
      expect(tryQuickAnswer('2,5 kg to g')?.title, '2500 g');
    });

    test('percentages added, taken off and multiplied', () {
      expect(tryQuickAnswer('20% off 80')?.title, '64');
      expect(tryQuickAnswer('80 + 21%')?.title, '96.8');
      expect(tryQuickAnswer('100 + 20 - 50%')?.title, '60');
      expect(tryQuickAnswer('200 * 15%')?.title, '30');
      expect(tryQuickAnswer('80 + 10% * 5')?.title, '80.5');
      expect(tryQuickAnswer('15%'), isNull);
      expect(tryQuickAnswer('20 % 3'), isNull);
    });
  });
}
