import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../db/database.dart';

/// Euro foreign exchange reference rates from the European Central Bank: free, no key,
/// published on working days around 16:00 CET. 1 EUR = rate units of the currency.
class EcbRates {
  EcbRates(this.db, {http.Client? client}) : _client = client ?? http.Client();

  final AppDatabase db;
  final http.Client _client;

  static const dailyUrl = 'https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml';
  static const last90Url = 'https://www.ecb.europa.eu/stats/eurofxref/eurofxref-hist-90d.xml';
  static const historyUrl = 'https://www.ecb.europa.eu/stats/eurofxref/eurofxref-hist.zip';

  /// Reads an ECB XML file into {day: {currency: rate}}.
  static Map<String, Map<String, double>> parse(String body) {
    final out = <String, Map<String, double>>{};
    for (final day in XmlDocument.parse(body).descendants.whereType<XmlElement>()) {
      if (day.name.local != 'Cube') continue;
      final time = day.getAttribute('time');
      if (time == null) continue;
      final rates = <String, double>{};
      for (final c in day.childElements) {
        final cur = c.getAttribute('currency');
        final rate = double.tryParse(c.getAttribute('rate') ?? '');
        if (cur != null && rate != null && rate > 0) rates[cur] = rate;
      }
      out[time] = rates;
    }
    return out;
  }

  /// Downloads the last 90 days (or only today's file when [daily]) and stores them. Returns days stored.
  Future<int> refresh({bool daily = false}) async {
    final res = await _client.get(Uri.parse(daily ? dailyUrl : last90Url));
    if (res.statusCode != 200) throw Exception('ECB rates: HTTP ${res.statusCode}');
    final days = parse(res.body);
    await db.batch((b) {
      for (final MapEntry(key: day, value: rates) in days.entries) {
        for (final MapEntry(key: cur, value: rate) in rates.entries) {
          b.insert(
            db.fxRates,
            FxRatesCompanion.insert(day: day, currency: cur, rate: rate),
            mode: InsertMode.insertOrReplace,
          );
        }
      }
    });
    return days.length;
  }

  /// Newest stored day, or null when nothing is stored.
  Future<String?> newestDay() async {
    final row = await db.customSelect('SELECT MAX(day) AS d FROM fx_rates').getSingleOrNull();
    return row?.read<String?>('d');
  }

  /// The rate for [currency] on [day] or the closest working day before it
  /// (ECB publishes nothing on weekends and holidays). Null when unknown.
  Future<double?> rateOn(String currency, DateTime day) async {
    if (currency == 'EUR') return 1;
    final key = dayKey(day);
    final before = await db
        .customSelect(
          'SELECT rate FROM fx_rates WHERE currency = ? AND day <= ? ORDER BY day DESC LIMIT 1',
          variables: [Variable(currency), Variable(key)],
        )
        .getSingleOrNull();
    if (before != null) return before.read<double>('rate');
    // Older than anything stored: use the earliest known rate rather than nothing.
    final after = await db
        .customSelect(
          'SELECT rate FROM fx_rates WHERE currency = ? ORDER BY day ASC LIMIT 1',
          variables: [Variable(currency)],
        )
        .getSingleOrNull();
    return after?.read<double>('rate');
  }

  /// [cents] in [currency] as euro cents on [day]. Null when the rate is unknown.
  Future<int?> toEur(int cents, String currency, DateTime day) async {
    final rate = await rateOn(currency, day);
    if (rate == null) return null;
    return convertToEur(cents, rate);
  }
}

/// [cents] in a currency whose rate is [rate] per euro, as euro cents (rounded half away from zero).
int convertToEur(int cents, double rate) => (cents / rate).round();

/// yyyy-mm-dd of the local date.
String dayKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Parses a decimal amount as the APIs send it ("12.3", "-1250.00", 12.345) into cents.
int toCents(Object? v) {
  if (v == null) return 0;
  if (v is num) return (v * 100).round();
  final s = v.toString().trim();
  if (s.isEmpty) return 0;
  final neg = s.startsWith('-');
  final body = neg || s.startsWith('+') ? s.substring(1) : s;
  final parts = body.split('.');
  final whole = int.tryParse(parts[0].isEmpty ? '0' : parts[0]) ?? 0;
  var frac = 0;
  if (parts.length > 1) {
    final f = parts[1];
    final two = '${f}00'.substring(0, 2);
    frac = int.tryParse(two) ?? 0;
    // Round on the third decimal.
    if (f.length > 2 && (int.tryParse(f[2]) ?? 0) >= 5) frac++;
  }
  final c = whole * 100 + frac;
  return neg ? -c : c;
}
