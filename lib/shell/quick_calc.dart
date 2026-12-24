import 'dart:math' as math;

typedef QuickAnswer = ({String title, String subtitle, String copyValue});

final _isoDateRe = RegExp(r'^\d{4}-\d{1,2}-\d{1,2}$');
final _percentOfRe = RegExp(r'^(.+?)%\s+of\s+(.+)$', caseSensitive: false);
final _unitConversionRe = RegExp(
  r'^([+-]?(?:\d[\d.,]*|\.\d+))\s*([a-zA-Z°]+)(?:\s+(?:to|in)\s+|\s*->\s*)([a-zA-Z°]+)$',
  caseSensitive: false,
);

final _percentOffRe = RegExp(r'^(.+?)%\s+off\s+(.+)$', caseSensitive: false);
final _groupedRe = RegExp(r'^\d{1,3}(?:([.,])\d{3})(?:\1\d{3})*$');

/// A number as people type it: "12.5", "12,50", "1,250.50" or "1.250,50". Null when the marks make no sense. One comma
/// is a decimal comma, as in Wallet's amount fields.
double? _number(String s) {
  final comma = s.lastIndexOf(','), dot = s.lastIndexOf('.');
  if (comma < 0 && '.'.allMatches(s).length <= 1) return double.tryParse(s);
  if (dot < 0 && ','.allMatches(s).length == 1) return double.tryParse(s.replaceAll(',', '.'));
  // Both, or one of them more than once: the last is the decimal mark when there are both, the others group by three.
  if (comma < 0 || dot < 0) return _groupedRe.hasMatch(s) ? double.tryParse(s.replaceAll(RegExp('[.,]'), '')) : null;
  final at = comma > dot ? comma : dot;
  final whole = s.substring(0, at), rest = s.substring(at + 1);
  if (whole.contains(s[at]) || !_groupedRe.hasMatch(whole)) return null;
  return double.tryParse('${whole.replaceAll(RegExp('[.,]'), '')}.$rest');
}

/// Evaluates a math expression (e.g. "42 * 1.19", "(120 + 35) / 3", "15% of 240", "20% off 80",
/// "80 + 21%", "€12,50 * 3", "2^10")
/// or unit conversion (e.g. "5 km to mi", "72 f to c", "80 kg in lb").
/// Returns null if [query] is not a calculation or conversion, or if it's just a plain number.
QuickAnswer? tryQuickAnswer(String query) {
  // "12 * 3 =", as on a calculator.
  final trimmed = query.trim().replaceFirst(RegExp(r'\s*=$'), '');
  if (trimmed.isEmpty || trimmed.length > 200) return null;
  if (_isoDateRe.hasMatch(trimmed)) return null;

  final conversion = _tryUnitConversion(trimmed);
  if (conversion != null) return conversion;

  final percent = _tryPercentOf(trimmed);
  if (percent != null) return percent;

  return _tryMathExpression(trimmed);
}

QuickAnswer? _tryPercentOf(String input) {
  final off = _percentOffRe.firstMatch(input);
  final match = off ?? _percentOfRe.firstMatch(input);
  if (match == null) return null;

  final leftExpr = match.group(1)!.trim();
  final rightExpr = match.group(2)!.trim();
  if (leftExpr.isEmpty || rightExpr.isEmpty) return null;

  final left = _evalMath(leftExpr, requireBinaryOp: false);
  final right = _evalMath(rightExpr, requireBinaryOp: false);
  if (left == null || right == null) return null;

  final result = off == null ? (left / 100.0) * right : right * (1 - left / 100.0);
  if (!result.isFinite) return null;

  final formatted = _formatNumber(result);
  return (title: formatted, subtitle: input, copyValue: formatted);
}

QuickAnswer? _tryMathExpression(String input) {
  final result = _evalMath(input, requireBinaryOp: true);
  if (result == null || !result.isFinite) return null;

  final formatted = _formatNumber(result);
  return (title: formatted, subtitle: input, copyValue: formatted);
}

// ---------------------------------------------------------------------------
// Unit conversion
// ---------------------------------------------------------------------------

enum _UnitCategory { length, mass, volume, temperature, data }

class _UnitDef {
  const _UnitDef(this.category, this.label, this.toBase);

  final _UnitCategory category;
  final String label;

  /// Multiplier to the category's base unit (unused for temperature).
  final double toBase;
}

const Map<String, _UnitDef> _units = {
  // Length (base: meter)
  'mm': _UnitDef(_UnitCategory.length, 'mm', 0.001),
  'cm': _UnitDef(_UnitCategory.length, 'cm', 0.01),
  'm': _UnitDef(_UnitCategory.length, 'm', 1.0),
  'meter': _UnitDef(_UnitCategory.length, 'm', 1.0),
  'meters': _UnitDef(_UnitCategory.length, 'm', 1.0),
  'metre': _UnitDef(_UnitCategory.length, 'm', 1.0),
  'metres': _UnitDef(_UnitCategory.length, 'm', 1.0),
  'km': _UnitDef(_UnitCategory.length, 'km', 1000.0),
  'in': _UnitDef(_UnitCategory.length, 'in', 0.0254),
  'inch': _UnitDef(_UnitCategory.length, 'in', 0.0254),
  'inches': _UnitDef(_UnitCategory.length, 'in', 0.0254),
  'ft': _UnitDef(_UnitCategory.length, 'ft', 0.3048),
  'foot': _UnitDef(_UnitCategory.length, 'ft', 0.3048),
  'feet': _UnitDef(_UnitCategory.length, 'ft', 0.3048),
  'yd': _UnitDef(_UnitCategory.length, 'yd', 0.9144),
  'yard': _UnitDef(_UnitCategory.length, 'yd', 0.9144),
  'yards': _UnitDef(_UnitCategory.length, 'yd', 0.9144),
  'mi': _UnitDef(_UnitCategory.length, 'mi', 1609.344),
  'mile': _UnitDef(_UnitCategory.length, 'mi', 1609.344),
  'miles': _UnitDef(_UnitCategory.length, 'mi', 1609.344),

  // Mass (base: gram)
  'mg': _UnitDef(_UnitCategory.mass, 'mg', 0.001),
  'g': _UnitDef(_UnitCategory.mass, 'g', 1.0),
  'gram': _UnitDef(_UnitCategory.mass, 'g', 1.0),
  'grams': _UnitDef(_UnitCategory.mass, 'g', 1.0),
  'kg': _UnitDef(_UnitCategory.mass, 'kg', 1000.0),
  'kilogram': _UnitDef(_UnitCategory.mass, 'kg', 1000.0),
  'kilograms': _UnitDef(_UnitCategory.mass, 'kg', 1000.0),
  'oz': _UnitDef(_UnitCategory.mass, 'oz', 28.349523125),
  'ounce': _UnitDef(_UnitCategory.mass, 'oz', 28.349523125),
  'ounces': _UnitDef(_UnitCategory.mass, 'oz', 28.349523125),
  'lb': _UnitDef(_UnitCategory.mass, 'lb', 453.59237),
  'lbs': _UnitDef(_UnitCategory.mass, 'lb', 453.59237),
  'pound': _UnitDef(_UnitCategory.mass, 'lb', 453.59237),
  'pounds': _UnitDef(_UnitCategory.mass, 'lb', 453.59237),

  // Volume (base: liter)
  'ml': _UnitDef(_UnitCategory.volume, 'ml', 0.001),
  'l': _UnitDef(_UnitCategory.volume, 'L', 1.0),
  'liter': _UnitDef(_UnitCategory.volume, 'L', 1.0),
  'liters': _UnitDef(_UnitCategory.volume, 'L', 1.0),
  'litre': _UnitDef(_UnitCategory.volume, 'L', 1.0),
  'litres': _UnitDef(_UnitCategory.volume, 'L', 1.0),
  'gal': _UnitDef(_UnitCategory.volume, 'gal', 3.785411784),
  'gallon': _UnitDef(_UnitCategory.volume, 'gal', 3.785411784),
  'gallons': _UnitDef(_UnitCategory.volume, 'gal', 3.785411784),
  'cup': _UnitDef(_UnitCategory.volume, 'cup', 0.2365882365),
  'cups': _UnitDef(_UnitCategory.volume, 'cup', 0.2365882365),

  // Temperature (handled via Celsius)
  'c': _UnitDef(_UnitCategory.temperature, '°C', 1.0),
  'celsius': _UnitDef(_UnitCategory.temperature, '°C', 1.0),
  '°c': _UnitDef(_UnitCategory.temperature, '°C', 1.0),
  'f': _UnitDef(_UnitCategory.temperature, '°F', 1.0),
  'fahrenheit': _UnitDef(_UnitCategory.temperature, '°F', 1.0),
  '°f': _UnitDef(_UnitCategory.temperature, '°F', 1.0),
  'k': _UnitDef(_UnitCategory.temperature, 'K', 1.0),
  'kelvin': _UnitDef(_UnitCategory.temperature, 'K', 1.0),

  // Data (1024-based, base: KB)
  'kb': _UnitDef(_UnitCategory.data, 'KB', 1.0),
  'mb': _UnitDef(_UnitCategory.data, 'MB', 1024.0),
  'gb': _UnitDef(_UnitCategory.data, 'GB', 1024.0 * 1024.0),
  'tb': _UnitDef(_UnitCategory.data, 'TB', 1024.0 * 1024.0 * 1024.0),
};

QuickAnswer? _tryUnitConversion(String input) {
  final match = _unitConversionRe.firstMatch(input);
  if (match == null) return null;

  final typed = match.group(1)!, sign = typed.startsWith('-') ? -1 : 1;
  final size = _number(typed.replaceFirst(RegExp('^[+-]'), ''));
  final value = size == null ? null : size * sign;
  if (value == null || !value.isFinite) return null;

  final fromKey = match.group(2)!.toLowerCase();
  final toKey = match.group(3)!.toLowerCase();
  final fromUnit = _units[fromKey];
  final toUnit = _units[toKey];
  if (fromUnit == null || toUnit == null) return null;
  if (fromUnit.category != toUnit.category) return null;

  final double result;
  if (fromUnit.category == _UnitCategory.temperature) {
    result = _convertTemperature(value, fromUnit.label, toUnit.label);
  } else {
    result = value * (fromUnit.toBase / toUnit.toBase);
  }
  if (!result.isFinite) return null;

  final formattedResult = _formatNumber(result);
  final formattedInput = _formatNumber(value);
  return (
    title: '$formattedResult ${toUnit.label}',
    subtitle: '$formattedInput ${fromUnit.label} → ${toUnit.label}',
    copyValue: formattedResult,
  );
}

double _convertTemperature(double value, String fromLabel, String toLabel) {
  if (fromLabel == toLabel) return value;
  final double celsius = switch (fromLabel) {
    '°C' => value,
    '°F' => (value - 32.0) * 5.0 / 9.0,
    'K' => value - 273.15,
    _ => double.nan,
  };
  return switch (toLabel) {
    '°C' => celsius,
    '°F' => celsius * 9.0 / 5.0 + 32.0,
    'K' => celsius + 273.15,
    _ => double.nan,
  };
}

// ---------------------------------------------------------------------------
// Recursive-descent math parser
// ---------------------------------------------------------------------------

enum _TokenKind { number, percent, plus, minus, multiply, divide, power, lParen, rParen }

class _Token {
  const _Token(this.kind, [this.numberValue = 0]);

  final _TokenKind kind;
  final double numberValue;
}

List<_Token>? _tokenize(String input) {
  final tokens = <_Token>[];
  var i = 0;
  final len = input.length;

  while (i < len) {
    final ch = input[i];
    if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
      i++;
      continue;
    }

    // The sign of an amount says nothing about the sum.
    if ((ch == '€' || ch == r'$' || ch == '£') && RegExp(r'^\s*\d').hasMatch(input.substring(i + 1))) {
      i++;
      continue;
    }

    if (_isDigit(ch) || ch == '.') {
      final start = i;
      while (i < len && (_isDigit(input[i]) || input[i] == '.' || input[i] == ',')) {
        i++;
      }
      final value = _number(input.substring(start, i));
      if (value == null || !value.isFinite) return null;
      tokens.add(_Token(_TokenKind.number, value));
      continue;
    }

    switch (ch) {
      case '%':
        tokens.add(const _Token(_TokenKind.percent));
        i++;
      case '+':
        tokens.add(const _Token(_TokenKind.plus));
        i++;
      case '-':
        tokens.add(const _Token(_TokenKind.minus));
        i++;
      case '*':
      case '×':
        tokens.add(const _Token(_TokenKind.multiply));
        i++;
      case '/':
      case '÷':
        tokens.add(const _Token(_TokenKind.divide));
        i++;
      case '^':
        tokens.add(const _Token(_TokenKind.power));
        i++;
      case '(':
        tokens.add(const _Token(_TokenKind.lParen));
        i++;
      case ')':
        tokens.add(const _Token(_TokenKind.rParen));
        i++;
      case 'x':
      case 'X':
        if (!_isMultiplyX(tokens, input, i)) return null;
        tokens.add(const _Token(_TokenKind.multiply));
        i++;
      default:
        return null;
    }
  }

  return tokens;
}

bool _isMultiplyX(List<_Token> tokens, String input, int index) {
  if (tokens.isEmpty) return false;
  final prev = tokens.last.kind;
  if (prev != _TokenKind.number && prev != _TokenKind.rParen) return false;

  var j = index + 1;
  while (j < input.length && (input[j] == ' ' || input[j] == '\t')) {
    j++;
  }
  if (j >= input.length) return false;
  final next = input[j];
  return _isDigit(next) || next == '.' || next == '(' || next == '+' || next == '-';
}

bool _isDigit(String ch) {
  final code = ch.codeUnitAt(0);
  return code >= 0x30 && code <= 0x39;
}

double? _evalMath(String input, {required bool requireBinaryOp}) {
  final tokens = _tokenize(input);
  if (tokens == null || tokens.isEmpty) return null;

  final parser = _MathParser(tokens);
  final value = parser.parse();
  if (value == null || !value.isFinite) return null;
  if (requireBinaryOp && !parser.hasBinaryOp) return null;
  return value;
}

class _MathParser {
  _MathParser(this._tokens);

  static const int _maxDepth = 64;

  final List<_Token> _tokens;
  int _pos = 0;
  int _depth = 0;
  bool hasBinaryOp = false;

  double? parse() {
    final result = _parseExpression();
    if (result == null || _pos != _tokens.length) return null;
    return result;
  }

  _Token? get _current => _pos < _tokens.length ? _tokens[_pos] : null;

  double? _parseExpression() {
    final first = _parseTerm();
    if (first == null) return null;
    double left = first;

    while (_current != null && (_current!.kind == _TokenKind.plus || _current!.kind == _TokenKind.minus)) {
      final op = _current!.kind;
      _pos++;
      hasBinaryOp = true;
      final start = _pos;
      var right = _parseTerm();
      if (right == null) return null;
      // "80 + 21%" is 21% of the 80, as on every pocket calculator.
      if (_pos == start + 2 && _tokens[start + 1].kind == _TokenKind.percent) right *= left;
      left = op == _TokenKind.plus ? left + right : left - right;
      if (!left.isFinite) return null;
    }
    return left;
  }

  double? _parseTerm() {
    final first = _parseUnary();
    if (first == null) return null;
    double left = first;

    while (_current != null && (_current!.kind == _TokenKind.multiply || _current!.kind == _TokenKind.divide)) {
      final op = _current!.kind;
      _pos++;
      hasBinaryOp = true;
      final right = _parseUnary();
      if (right == null) return null;
      if (op == _TokenKind.divide) {
        if (right == 0) return null;
        left = left / right;
      } else {
        left = left * right;
      }
      if (!left.isFinite) return null;
    }
    return left;
  }

  double? _parseUnary() {
    if (_depth >= _maxDepth) return null;
    if (_current != null && (_current!.kind == _TokenKind.plus || _current!.kind == _TokenKind.minus)) {
      final op = _current!.kind;
      _pos++;
      _depth++;
      final operand = _parseUnary();
      _depth--;
      if (operand == null) return null;
      return op == _TokenKind.minus ? -operand : operand;
    }
    return _parsePower();
  }

  double? _parsePower() {
    final base = _parsePrimary();
    if (base == null) return null;

    if (_current != null && _current!.kind == _TokenKind.power) {
      _pos++;
      hasBinaryOp = true;
      if (_depth >= _maxDepth) return null;
      _depth++;
      final exp = _parseUnary();
      _depth--;
      if (exp == null) return null;
      final result = math.pow(base, exp).toDouble();
      if (!result.isFinite) return null;
      return result;
    }
    return base;
  }

  double? _parsePrimary() {
    final tok = _current;
    if (tok == null) return null;

    if (tok.kind == _TokenKind.number) {
      _pos++;
      if (_current?.kind == _TokenKind.percent) {
        _pos++;
        return tok.numberValue / 100;
      }
      return tok.numberValue;
    }

    if (tok.kind == _TokenKind.lParen) {
      if (_depth >= _maxDepth) return null;
      _pos++;
      _depth++;
      final inner = _parseExpression();
      _depth--;
      if (inner == null) return null;
      if (_current == null || _current!.kind != _TokenKind.rParen) return null;
      _pos++;
      return inner;
    }

    return null;
  }
}

// ---------------------------------------------------------------------------
// Number formatting
// ---------------------------------------------------------------------------

String _formatNumber(double value) {
  if (value == 0) return '0';

  if (value.abs() < 0.0001) {
    return _cleanDecimalString(value.toStringAsPrecision(4));
  }

  final fixed = value.toStringAsFixed(4);
  final cleaned = _cleanDecimalString(fixed);
  return cleaned == '-0' ? '0' : cleaned;
}

String _cleanDecimalString(String raw) {
  final expIdx = raw.indexOf(RegExp(r'[eE]'));
  if (expIdx != -1) {
    final mantissa = _stripTrailingZeros(raw.substring(0, expIdx));
    final exponent = raw.substring(expIdx);
    return '$mantissa$exponent';
  }
  return _stripTrailingZeros(raw);
}

String _stripTrailingZeros(String s) {
  if (!s.contains('.')) return s;
  var end = s.length;
  while (end > 0 && s[end - 1] == '0') {
    end--;
  }
  if (end > 0 && s[end - 1] == '.') {
    end--;
  }
  return s.substring(0, end);
}
