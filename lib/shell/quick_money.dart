import 'package:intl/intl.dart';

import '../core/db/database.dart';
import '../core/format.dart' show parseMoney;
import 'quick_calc.dart' show QuickAnswer;

final _ask = RegExp(
  r'^([€$£])?\s*(\d[\d.,]*)\s*([a-z]{3}|[€$£])?(?:\s+(?:to|in)\s+([a-z]{3}|[€$£]))?$',
  caseSensitive: false,
);
const _signs = {'€': 'EUR', r'$': 'USD', '£': 'GBP'};

/// "20 usd to eur", "$20" or "350 dkk" (then in [own], the owner's currency), worked out with the newest rates kept on
/// this device. Null when it is not a question about money or no rate is known; never goes online.
Future<QuickAnswer?> tryQuickMoney(AppDatabase db, String query, {String own = 'EUR'}) async {
  final m = _ask.firstMatch(query.trim());
  if (m == null) return null;
  String? code(String? s) => s == null ? null : _signs[s] ?? s.toUpperCase();
  final from = code(m[1] ?? m[3]), to = code(m[4]) ?? own;
  // "€20 usd" says two things at once.
  if (from == null || from == to || (m[1] != null && m[3] != null)) return null;
  final cents = parseMoney(m[2]!);
  if (cents == null) return null;
  final rows = await db
      .customSelect('SELECT day, currency, rate FROM fx_rates WHERE day = (SELECT MAX(day) FROM fx_rates)')
      .get();
  final rates = {'EUR': 1.0, for (final r in rows) r.read<String>('currency'): r.read<double>('rate')};
  final a = rates[from], b = rates[to];
  if (rows.isEmpty || a == null || b == null || a <= 0) return null;
  // Asked for by the owner just now, so it shows even while their own amounts are hidden.
  String show(double v, String c) => NumberFormat.simpleCurrency(name: c).format(v);
  final value = cents / 100 / a * b;
  final day = DateTime.tryParse(rows.first.read<String>('day'));
  return (
    title: show(value, to),
    subtitle:
        '${show(cents / 100, from)} → $to${day == null ? '' : ' · ECB rate of ${DateFormat('d MMM').format(day)}'}',
    copyValue: value.toStringAsFixed(2),
  );
}
