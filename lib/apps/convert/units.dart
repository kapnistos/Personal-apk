/// Unit conversion, as plain data so it can be tested.
library;

import 'dart:math' as math;

class Unit {
  const Unit(this.id, this.name, this.factor, {this.offset = 0});
  final String id;
  final String name;

  /// Value in the base unit = (value + [offset]) * [factor].
  final double factor;
  final double offset;

  double toBase(double v) => (v + offset) * factor;
  double fromBase(double b) => b / factor - offset;
}

class UnitKind {
  const UnitKind(this.id, this.name, this.units);
  final String id;
  final String name;
  final List<Unit> units;

  Unit unit(String id) => units.firstWhere((u) => u.id == id, orElse: () => units.first);
}

const unitKinds = [
  UnitKind('length', 'Length', [
    Unit('km', 'Kilometres', 1000),
    Unit('m', 'Metres', 1),
    Unit('cm', 'Centimetres', 0.01),
    Unit('mm', 'Millimetres', 0.001),
    Unit('mi', 'Miles', 1609.344),
    Unit('yd', 'Yards', 0.9144),
    Unit('ft', 'Feet', 0.3048),
    Unit('in', 'Inches', 0.0254),
  ]),
  UnitKind('weight', 'Weight', [
    Unit('kg', 'Kilograms', 1),
    Unit('g', 'Grams', 0.001),
    Unit('lb', 'Pounds', 0.45359237),
    Unit('oz', 'Ounces', 0.028349523125),
    Unit('st', 'Stone', 6.35029318),
  ]),
  UnitKind('temperature', 'Temperature', [
    // Base is kelvin.
    Unit('c', 'Celsius', 1, offset: 273.15),
    Unit('f', 'Fahrenheit', 5 / 9, offset: 459.67),
    Unit('k', 'Kelvin', 1),
  ]),
  UnitKind('volume', 'Volume', [
    Unit('l', 'Litres', 1),
    Unit('ml', 'Millilitres', 0.001),
    Unit('cup', 'Cups (US)', 0.2365882365),
    Unit('floz', 'Fluid ounces (US)', 0.0295735295625),
    Unit('gal', 'Gallons (US)', 3.785411784),
    Unit('tbsp', 'Tablespoons', 0.01478676478125),
    Unit('tsp', 'Teaspoons', 0.00492892159375),
  ]),
  UnitKind('speed', 'Speed', [
    Unit('kmh', 'km/h', 1 / 3.6),
    Unit('ms', 'm/s', 1),
    Unit('mph', 'mph', 0.44704),
    Unit('kn', 'Knots', 1852 / 3600),
  ]),
  UnitKind('area', 'Area', [
    Unit('m2', 'Square metres', 1),
    Unit('km2', 'Square kilometres', 1e6),
    Unit('ha', 'Hectares', 1e4),
    Unit('ft2', 'Square feet', 0.09290304),
    Unit('ac', 'Acres', 4046.8564224),
  ]),
  UnitKind('data', 'Data', [
    Unit('B', 'Bytes', 1),
    Unit('KB', 'Kilobytes', 1e3),
    Unit('MB', 'Megabytes', 1e6),
    Unit('GB', 'Gigabytes', 1e9),
    Unit('TB', 'Terabytes', 1e12),
    Unit('GiB', 'Gibibytes', 1073741824),
  ]),
];

double convertUnit(UnitKind kind, String from, String to, double v) =>
    kind.unit(to).fromBase(kind.unit(from).toBase(v));

/// [value] in a currency worth [fromPerEur] per euro, as one worth [toPerEur] per euro.
double convertCurrency(double value, double fromPerEur, double toPerEur) => value / fromPerEur * toPerEur;

/// A number shown without noise: fewer decimals the larger it is, no trailing zeros. A small one keeps its first
/// digits (0.0000000929) instead of ending up as 0.
String tidyNumber(double v) {
  if (v.isNaN || v.isInfinite) return '–';
  final abs = v.abs();
  if (abs >= 1e15 || (abs > 0 && abs < 1e-12)) {
    // Too long to read written out: 1.5e+21.
    final parts = v.toStringAsExponential(5).split('e');
    return '${_trimZeros(parts[0])}e${parts[1]}';
  }
  if (v == v.roundToDouble()) return v.toInt().toString();
  final digits = abs >= 1000
      ? 2
      : abs >= 1
      ? 4
      : abs >= 0.001
      ? 6
      // Four digits after the leading zeros.
      : 3 - (math.log(abs) / math.ln10).floor();
  return _trimZeros(v.toStringAsFixed(digits));
}

String _trimZeros(String s) =>
    s.contains('.') ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '') : s;

/// Reads "1,5", "1.5", "1 000", "1,234.56" and "1.234,56": with both signs the last one is the decimal sign, and
/// one that appears twice only groups thousands.
double? parseAmount(String s) {
  var t = s.replaceAll(RegExp(r'\s'), '');
  final comma = t.lastIndexOf(','), dot = t.lastIndexOf('.');
  if (comma >= 0 && dot >= 0) {
    final grouping = comma > dot ? '.' : ',';
    t = t.replaceAll(grouping, '');
  }
  for (final sign in [',', '.']) {
    if (sign.allMatches(t).length > 1) t = t.replaceAll(sign, '');
  }
  return double.tryParse(t.replaceAll(',', '.'));
}

/// Whether the ECB has published newer rates than those of [newest] (yyyy-mm-dd): it does so on working days
/// around 16:00 Central European time, 15:00 UTC at the latest. On its few holidays this asks once for nothing.
bool ratesAreOld(String? newest, DateTime now) {
  if (newest == null) return true;
  final utc = now.toUtc();
  var day = DateTime.utc(utc.year, utc.month, utc.day);
  if (utc.hour < 15) day = DateTime.utc(day.year, day.month, day.day - 1);
  while (day.weekday > DateTime.friday) {
    day = DateTime.utc(day.year, day.month, day.day - 1);
  }
  return newest.compareTo(day.toIso8601String().substring(0, 10)) < 0;
}
