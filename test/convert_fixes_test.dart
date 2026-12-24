import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/convert/convert_page.dart';
import 'package:hub/apps/convert/units.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';

import 'flows_test.dart' show done, pumpPage, settle;

/// A network that never answers.
class _DeadHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _DeadClient();
}

class _DeadClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => Completer<HttpClientRequest>().future;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  personalEdition = false;

  double conv(String kind, String from, String to, double v) =>
      convertUnit(unitKinds.firstWhere((k) => k.id == kind), from, to, v);

  test('a small result keeps its digits instead of showing 0', () {
    expect(tidyNumber(conv('area', 'ft2', 'km2', 1)), '0.0000000929');
    expect(tidyNumber(conv('data', 'B', 'TB', 1)), '0.000000000001');
    expect(tidyNumber(conv('length', 'mm', 'km', 1)), '0.000001');
    expect(tidyNumber(-0.00001234), '-0.00001234');
    expect(tidyNumber(0), '0');
  });

  test('a huge result is still the right number', () {
    expect(tidyNumber(1e30), '1e+30');
    expect(tidyNumber(1.5e21), '1.5e+21');
    expect(tidyNumber(1234567.891), '1234567.89');
  });

  test('knots are exact: 100 knots is 185.2 km/h', () {
    expect(tidyNumber(conv('speed', 'kn', 'kmh', 100)), '185.2');
  });

  test('amounts with thousands signs are read, in both styles', () {
    expect(parseAmount('1,234.56'), 1234.56);
    expect(parseAmount('1.234,56'), 1234.56);
    expect(parseAmount('1.234.567'), 1234567);
    expect(parseAmount('1,234,567.8'), 1234567.8);
    expect(parseAmount('1,5'), 1.5);
    expect(parseAmount('-3.5'), -3.5);
    expect(parseAmount('1-2'), isNull);
  });

  test('rates are old once the ECB has published newer ones', () {
    // Thursday 17 December 2026.
    expect(ratesAreOld(null, DateTime.utc(2026, 12, 17)), isTrue);
    expect(ratesAreOld('2026-12-16', DateTime.utc(2026, 12, 17, 9)), isFalse);
    expect(ratesAreOld('2026-12-16', DateTime.utc(2026, 12, 17, 16)), isTrue);
    expect(ratesAreOld('2026-12-14', DateTime.utc(2026, 12, 17, 9)), isTrue);
    // Friday's rates last until Monday afternoon.
    expect(ratesAreOld('2026-12-18', DateTime.utc(2026, 12, 20, 18)), isFalse);
    expect(ratesAreOld('2026-12-18', DateTime.utc(2026, 12, 21, 9)), isFalse);
    expect(ratesAreOld('2026-12-18', DateTime.utc(2026, 12, 21, 16)), isTrue);
  });

  testWidgets('converts with the saved rates while the internet does not answer', (t) async {
    final before = HttpOverrides.current;
    HttpOverrides.global = _DeadHttp();
    addTearDown(() => HttpOverrides.global = before);
    final db = await pumpPage(
      t,
      (const Size(360, 740), true, 1.3),
      () => const ConvertPage(),
      demo: false,
    );
    await t.runAsync(
      () => db.into(db.fxRates).insert(FxRatesCompanion.insert(day: '2026-01-05', currency: 'USD', rate: 1.25)),
    );
    // Open it again now that a rate is saved.
    final ctx = t.element(find.byType(ConvertPage));
    unawaited(Navigator.of(ctx).push(MaterialPageRoute<void>(builder: (_) => const ConvertPage())));
    await settle(t, 6);
    expect(find.text('1.25'), findsOneWidget);
    expect(find.text('1 EUR = 1.25 USD · 1 USD = 0.8 EUR'), findsOneWidget);
    expect(find.textContaining("Getting today's rates"), findsWidgets);
    // It gives up in the end, and says so.
    await t.pump(const Duration(seconds: 21));
    await settle(t);
    expect(find.textContaining('Offline: showing the last rates.'), findsOneWidget);
    expect(find.textContaining('Mon 5 Jan'), findsOneWidget);
    // The request itself also tries a second source before it gives up, a little after the page has.
    await t.pump(const Duration(seconds: 21));
    await settle(t);
    expect(t.takeException(), isNull);
    await done(t, db);
  });
}
