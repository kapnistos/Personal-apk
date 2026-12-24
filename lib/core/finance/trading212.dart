import 'dart:convert';

import 'package:http/http.dart' as http;

/// Read-only client for the Trading 212 Public API (v0, beta): https://docs.trading212.com/api
///
/// Authenticates with an API key and secret (HTTP Basic). Only GET endpoints are used, so a
/// key with read-only permissions (account data, portfolio, history) is all it needs; a key
/// that can place orders is never required. Works for Invest and Stocks ISA accounts.
///
/// Limits are per account and per endpoint; the client spaces its own calls to stay inside them,
/// caches the two snapshot endpoints briefly, and backs off on HTTP 429.
class Trading212Client {
  Trading212Client({
    required this.apiKey,
    required this.apiSecret,
    this.demo = false,
    http.Client? client,
    Future<void> Function(Duration)? sleep,
    DateTime Function()? now,
  }) : _client = client ?? http.Client(),
       _sleep = sleep ?? Future.delayed,
       _now = now ?? DateTime.now;

  final String apiKey;
  final String apiSecret;
  final bool demo;
  final http.Client _client;
  final Future<void> Function(Duration) _sleep;
  final DateTime Function() _now;

  String get base => demo ? 'https://demo.trading212.com' : 'https://live.trading212.com';

  /// Minimum time between two calls to the same endpoint, from the published limits.
  static const spacing = {
    '/api/v0/equity/account/summary': Duration(seconds: 5),
    '/api/v0/equity/positions': Duration(seconds: 1),
    '/api/v0/equity/history/orders': Duration(seconds: 3),
    '/api/v0/equity/history/dividends': Duration(seconds: 3),
    '/api/v0/equity/history/transactions': Duration(seconds: 3),
  };

  final _lastCall = <String, DateTime>{};
  final _cache = <String, (DateTime, Object?)>{};

  /// Snapshots younger than this are served from memory.
  static const cacheFor = Duration(seconds: 30);

  /// How long one request may take; a connection that hangs must not stop syncing for good.
  static const patience = Duration(seconds: 30);

  /// How many times a 429 is retried before giving up.
  static const maxRetries = 4;

  Future<Object?> _get(String pathAndQuery, {bool cache = false}) async {
    final path = Uri.parse(pathAndQuery).path;
    if (cache) {
      final hit = _cache[pathAndQuery];
      if (hit != null && _now().difference(hit.$1) < cacheFor) return hit.$2;
    }
    var attempt = 0;
    while (true) {
      final gap = spacing[path];
      final last = _lastCall[path];
      if (gap != null && last != null) {
        final wait = gap - _now().difference(last);
        if (wait > Duration.zero) await _sleep(wait);
      }
      _lastCall[path] = _now();
      final res = await _client
          .get(
            Uri.parse('$base$pathAndQuery'),
            headers: {
              'Authorization': 'Basic ${base64.encode(utf8.encode('$apiKey:$apiSecret'))}',
              'Accept': 'application/json',
            },
          )
          .timeout(patience);
      if (res.statusCode == 429 && attempt < maxRetries) {
        attempt++;
        await _sleep(_retryAfter(res, attempt));
        // The back-off already waited longer than the endpoint's spacing.
        _lastCall.remove(path);
        continue;
      }
      if (res.statusCode != 200) throw Trading212Exception.fromResponse(res);
      final body = res.body.isEmpty ? null : jsonDecode(res.body);
      if (cache) _cache[pathAndQuery] = (_now(), body);
      return body;
    }
  }

  /// Waits until the window resets when the server says when (x-ratelimit-reset, unix seconds),
  /// otherwise 2, 4, 8, 16 seconds.
  Duration _retryAfter(http.Response res, int attempt) {
    final reset = int.tryParse(res.headers['x-ratelimit-reset'] ?? '');
    if (reset != null) {
      final at = DateTime.fromMillisecondsSinceEpoch(reset * 1000);
      final d = at.difference(_now());
      if (d > Duration.zero && d < const Duration(minutes: 2)) return d + const Duration(milliseconds: 200);
    }
    final retry = int.tryParse(res.headers['retry-after'] ?? '');
    if (retry != null && retry > 0 && retry < 120) return Duration(seconds: retry);
    return Duration(seconds: 1 << attempt);
  }

  /// Cash, invested value, profit and loss of the whole account.
  Future<T212Summary> summary() async =>
      T212Summary.fromJson((await _get('/api/v0/equity/account/summary', cache: true)) as Map<String, dynamic>);

  /// Every open position.
  Future<List<T212Position>> positions() async => [
    for (final p in (await _get('/api/v0/equity/positions', cache: true)) as List)
      T212Position.fromJson(p as Map<String, dynamic>),
  ];

  /// Pages through a history endpoint, newest first, until [stop] says an item is already known
  /// (so later syncs only read what is new) or there are no more pages.
  Future<List<Map<String, dynamic>>> _history(String path, {bool Function(Map<String, dynamic>)? stop}) async {
    final out = <Map<String, dynamic>>[];
    String? next = '$path?limit=50';
    var pages = 0;
    while (next != null && pages < 400) {
      pages++;
      final body = (await _get(next)) as Map<String, dynamic>;
      var hitKnown = false;
      for (final item in (body['items'] as List? ?? const [])) {
        final m = item as Map<String, dynamic>;
        if (stop != null && stop(m)) {
          hitKnown = true;
          break;
        }
        out.add(m);
      }
      if (hitKnown) break;
      final np = body['nextPagePath'] as String?;
      next = np == null || np.isEmpty ? null : (np.startsWith('/') ? np : '/$np');
    }
    return out;
  }

  Future<List<Map<String, dynamic>>> orders({bool Function(Map<String, dynamic>)? stop}) =>
      _history('/api/v0/equity/history/orders', stop: stop);

  Future<List<Map<String, dynamic>>> dividends({bool Function(Map<String, dynamic>)? stop}) =>
      _history('/api/v0/equity/history/dividends', stop: stop);

  Future<List<Map<String, dynamic>>> transactions({bool Function(Map<String, dynamic>)? stop}) =>
      _history('/api/v0/equity/history/transactions', stop: stop);
}

class Trading212Exception implements Exception {
  Trading212Exception(this.status, this.message);

  factory Trading212Exception.fromResponse(http.Response res) {
    final msg = switch (res.statusCode) {
      401 => 'Trading 212 did not accept the API key and secret.',
      403 => 'This API key lacks a permission this app needs (account data, portfolio and history, all read-only).',
      408 || 502 || 503 || 504 => 'Trading 212 did not answer in time. It will be tried again later.',
      429 => 'Trading 212 asked to slow down. It will be tried again later.',
      _ => 'Trading 212 answered with an error (HTTP ${res.statusCode}).',
    };
    return Trading212Exception(res.statusCode, msg);
  }

  final int status;
  final String message;

  @override
  String toString() => message;
}

double _d(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
int _c(Object? v) => (_d(v) * 100).round();

class T212Summary {
  T212Summary({
    required this.currency,
    required this.cashCents,
    required this.totalCents,
    required this.investedValueCents,
    required this.costCents,
    required this.unrealisedCents,
    required this.realisedCents,
  });

  factory T212Summary.fromJson(Map<String, dynamic> j) {
    final cash = (j['cash'] as Map?)?.cast<String, dynamic>() ?? const {};
    final inv = (j['investments'] as Map?)?.cast<String, dynamic>() ?? const {};
    return T212Summary(
      currency: (j['currency'] as String?) ?? 'EUR',
      cashCents: _c(cash['availableToTrade']) + _c(cash['inPies']) + _c(cash['reservedForOrders']),
      totalCents: _c(j['totalValue']),
      investedValueCents: _c(inv['currentValue']),
      costCents: _c(inv['totalCost']),
      unrealisedCents: _c(inv['unrealizedProfitLoss']),
      realisedCents: _c(inv['realizedProfitLoss']),
    );
  }

  final String currency;
  final int cashCents;
  final int totalCents;
  final int investedValueCents;
  final int costCents;
  final int unrealisedCents;
  final int realisedCents;
}

class T212Position {
  T212Position({
    required this.ticker,
    required this.isin,
    required this.name,
    required this.currency,
    required this.quantity,
    required this.averagePrice,
    required this.currentPrice,
    required this.valueCents,
    required this.costCents,
    required this.unrealisedCents,
    required this.fxImpactCents,
    this.openedAt,
  });

  factory T212Position.fromJson(Map<String, dynamic> j) {
    final ins = (j['instrument'] as Map?)?.cast<String, dynamic>() ?? const {};
    final w = (j['walletImpact'] as Map?)?.cast<String, dynamic>() ?? const {};
    return T212Position(
      ticker: (ins['ticker'] ?? j['ticker'] ?? '') as String,
      isin: (ins['isin'] ?? '') as String,
      name: (ins['name'] ?? '') as String,
      currency: (ins['currency'] ?? 'EUR') as String,
      quantity: _d(j['quantity']),
      averagePrice: _d(j['averagePricePaid']),
      currentPrice: _d(j['currentPrice']),
      valueCents: _c(w['currentValue']),
      costCents: _c(w['totalCost']),
      unrealisedCents: _c(w['unrealizedProfitLoss']),
      fxImpactCents: _c(w['fxImpact']),
      openedAt: DateTime.tryParse('${j['createdAt']}'),
    );
  }

  final String ticker;
  final String isin;
  final String name;
  final String currency;
  final double quantity;
  final double averagePrice;
  final double currentPrice;
  final int valueCents;
  final int costCents;
  final int unrealisedCents;
  final int fxImpactCents;
  final DateTime? openedAt;
}

/// One history item, normalised for the invest_activity table.
class T212Activity {
  T212Activity({
    required this.externalId,
    required this.kind,
    required this.date,
    required this.amountCents,
    required this.currency,
    this.ticker = '',
    this.name = '',
    this.quantity = 0,
    this.price = 0,
    this.realisedCents,
    this.feeCents = 0,
  });

  final String externalId;
  final String kind;
  final DateTime date;
  final int amountCents;
  final String currency;
  final String ticker;
  final String name;
  final double quantity;
  final double price;
  final int? realisedCents;
  final int feeCents;

  /// A filled order (buy or sell). Null for orders that never filled.
  static T212Activity? fromOrder(Map<String, dynamic> j) {
    final o = (j['order'] as Map?)?.cast<String, dynamic>() ?? const {};
    final f = (j['fill'] as Map?)?.cast<String, dynamic>();
    if (f == null) return null;
    final w = (f['walletImpact'] as Map?)?.cast<String, dynamic>() ?? const {};
    final ins = (o['instrument'] as Map?)?.cast<String, dynamic>() ?? const {};
    final sell = o['side'] == 'SELL';
    final net = _c(w['netValue']).abs();
    var fees = 0;
    for (final t in (w['taxes'] as List? ?? const [])) {
      fees += _c((t as Map)['quantity']).abs();
    }
    final type = f['type'] as String? ?? 'TRADE';
    return T212Activity(
      externalId: 't212:fill:${f['id'] ?? o['id']}',
      kind: type == 'TRADE' ? (sell ? 'sell' : 'buy') : 'other',
      date: DateTime.tryParse('${f['filledAt'] ?? o['createdAt']}') ?? DateTime.now(),
      amountCents: sell ? net : -net,
      currency: (w['currency'] ?? o['currency'] ?? 'EUR') as String,
      ticker: (o['ticker'] ?? ins['ticker'] ?? '') as String,
      name: (ins['name'] ?? '') as String,
      quantity: _d(f['quantity']).abs(),
      price: _d(f['price']),
      realisedCents: w['realisedProfitLoss'] == null ? null : _c(w['realisedProfitLoss']),
      feeCents: fees,
    );
  }

  static T212Activity fromDividend(Map<String, dynamic> j) {
    final ins = (j['instrument'] as Map?)?.cast<String, dynamic>() ?? const {};
    return T212Activity(
      externalId: 't212:div:${j['reference'] ?? '${j['ticker']}-${j['paidOn']}'}',
      kind: 'dividend',
      date: DateTime.tryParse('${j['paidOn']}') ?? DateTime.now(),
      // amountInEuro is the account-currency figure for euro accounts; amount otherwise.
      amountCents: _c(j['amount']),
      currency: 'EUR',
      ticker: (j['ticker'] ?? ins['ticker'] ?? '') as String,
      name: (ins['name'] ?? '') as String,
      quantity: _d(j['quantity']),
      price: _d(j['grossAmountPerShare']),
    );
  }

  static T212Activity fromTransaction(Map<String, dynamic> j) {
    final type = j['type'] as String? ?? '';
    final amount = _c(j['amount']);
    return T212Activity(
      externalId: 't212:tx:${j['reference'] ?? '$type-${j['dateTime']}-$amount'}',
      kind: switch (type) {
        'DEPOSIT' => 'deposit',
        'WITHDRAW' => 'withdrawal',
        'FEE' => 'fee',
        'INTEREST_ON_FREE_CASH' || 'LENDING_INTEREST' => 'interest',
        'TRANSFER' => 'transfer',
        _ => 'other',
      },
      date: DateTime.tryParse('${j['dateTime']}') ?? DateTime.now(),
      amountCents: switch (type) {
        'WITHDRAW' || 'FEE' => -amount.abs(),
        'DEPOSIT' || 'INTEREST_ON_FREE_CASH' || 'LENDING_INTEREST' => amount.abs(),
        _ => amount,
      },
      currency: (j['currency'] as String?) ?? 'EUR',
    );
  }
}
