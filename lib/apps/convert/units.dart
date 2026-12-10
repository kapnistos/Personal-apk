/// Unit conversion, as plain data so it can be tested.
library;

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
    Unit('kn', 'Knots', 0.514444),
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

/// A number shown without noise: up to 6 significant decimals, no trailing zeros.
String tidyNumber(double v) {
  if (v.isNaN || v.isInfinite) return '–';
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
  final abs = v.abs();
  final digits = abs >= 1000 ? 2 : (abs >= 1 ? 4 : 6);
  var s = v.toStringAsFixed(digits);
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  return s;
}

/// Reads "1,5" or "1.5" or "1 000".
double? parseAmount(String s) => double.tryParse(s.replaceAll(RegExp(r'\s'), '').replaceAll(',', '.'));
