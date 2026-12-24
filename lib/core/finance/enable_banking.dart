import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';

import 'bank_provider.dart';
import 'fx.dart';

/// Enable Banking (https://enablebanking.com) as a [BankProvider]. Every request carries a
/// short-lived RS256 token signed with the application's private key, which never leaves this device.
///
/// In restricted mode (free, for your own accounts) only accounts linked to the application in
/// Enable Banking's Control Panel can be read.
///
/// The request flow and error handling follow BankMCP's Enable Banking client
/// (https://github.com/noskillish/bankmcp, MIT licence, Copyright (c) 2026 Nils Smed).
class EnableBanking implements BankProvider {
  EnableBanking({
    required this.appId,
    required String privateKeyPem,
    http.Client? client,
    this.apiBase = 'https://api.enablebanking.com',
    DateTime Function()? now,
  }) : _key = parseRsaPrivateKey(privateKeyPem),
       _client = client ?? http.Client(),
       _now = now ?? DateTime.now;

  final String appId;
  final RSAPrivateKey _key;
  final http.Client _client;
  final String apiBase;
  final DateTime Function() _now;

  /// How long one request may take. Banks can be slow, but a connection that hangs must not stop syncing for good.
  static const patience = Duration(seconds: 60);

  (String, int)? _token;

  @override
  String get id => 'enablebanking';

  /// A token valid for an hour, reused until five minutes before it runs out.
  String jwt() {
    final now = _now().millisecondsSinceEpoch ~/ 1000;
    final t = _token;
    if (t != null && t.$2 - now > 300) return t.$1;
    final value = signJwt(appId, _key, now);
    _token = (value, now + 3600);
    return value;
  }

  Future<Object?> _api(String method, String path, {Object? body, Map<String, String?>? query}) async {
    final q = {
      for (final MapEntry(:key, :value) in (query ?? const <String, String?>{}).entries)
        if (value != null && value.isNotEmpty) key: value,
    };
    final uri = Uri.parse('$apiBase$path').replace(queryParameters: q.isEmpty ? null : q);
    final req = http.Request(method, uri)
      ..headers['Authorization'] = 'Bearer ${jwt()}'
      ..headers['Accept'] = 'application/json';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final res = await _client.send(req).then(http.Response.fromStream).timeout(patience);
    if (res.statusCode < 200 || res.statusCode >= 300) throw _error(res);
    return res.body.isEmpty ? null : jsonDecode(res.body);
  }

  static BankException _error(http.Response res) {
    String? code;
    try {
      final j = jsonDecode(res.body);
      if (j is Map && j['error'] is String) code = j['error'] as String;
    } catch (_) {}
    final retry = int.tryParse((res.headers['retry-after'] ?? '').trim());
    final message = switch ((res.statusCode, code)) {
      (_, 'EXPIRED_SESSION' || 'CLOSED_SESSION' || 'REVOKED_SESSION' || 'SESSION_DOES_NOT_EXIST') =>
        'The bank consent has ended. Reconnect the bank.',
      (429, _) || (_, 'ASPSP_RATE_LIMIT_EXCEEDED') =>
        'The bank allows only a few refreshes a day without you. It will be tried again later.',
      (401, _) => 'Enable Banking did not accept the application id or key.',
      (400 || 422, _) when res.body.toLowerCase().contains('redirect') =>
        'Enable Banking does not accept the return address. Add https://kapnistos.github.io/Personal-apk/eb-callback '
            'under Redirect URLs of your application in the Control Panel.',
      (403, _) when res.body.toLowerCase().contains('not active') =>
        'The Enable Banking application is not active yet. Link your accounts in its Control Panel.',
      _ => 'Enable Banking answered with an error (HTTP ${res.statusCode}${code == null ? '' : ', $code'}).',
    };
    return BankException(
      res.statusCode,
      message,
      code: code,
      retryAfter: retry != null && retry > 0 && retry <= 7 * 86400 ? Duration(seconds: retry) : null,
    );
  }

  /// The application as Enable Banking knows it: name, environment, redirect URLs, active.
  Future<Map<String, dynamic>> application() async => (await _api('GET', '/application')) as Map<String, dynamic>;

  @override
  Future<List<BankInstitution>> institutions(String country) async {
    final j = (await _api('GET', '/aspsps', query: {'country': country})) as Map<String, dynamic>;
    return [
      for (final a in (j['aspsps'] as List? ?? const []))
        BankInstitution(
          name: (a as Map)['name'] as String,
          country: a['country'] as String? ?? country,
          logo: a['logo'] as String?,
          maxConsentDays: a['maximum_consent_validity'] is num ? (a['maximum_consent_validity'] as num) ~/ 86400 : null,
        ),
    ];
  }

  @override
  Future<BankLinkStart> startLink({
    required BankInstitution institution,
    required String redirectUrl,
    required String state,
    required DateTime validUntil,
  }) async {
    final j = (await _api(
      'POST',
      '/auth',
      body: {
        'access': {'valid_until': validUntil.toUtc().toIso8601String()},
        'aspsp': {'name': institution.name, 'country': institution.country},
        'state': state,
        'redirect_url': redirectUrl,
        'psu_type': 'personal',
      },
    )) as Map<String, dynamic>;
    return BankLinkStart(j['url'] as String, (j['authorization_id'] ?? '') as String);
  }

  @override
  Future<BankSession> completeLink(String code) async {
    final j = (await _api('POST', '/sessions', body: {'code': code})) as Map<String, dynamic>;
    final aspsp = (j['aspsp'] as Map?) ?? const {};
    return BankSession(
      id: j['session_id'] as String,
      institution: (aspsp['name'] ?? '') as String,
      country: (aspsp['country'] ?? '') as String,
      validUntil: DateTime.parse(((j['access'] as Map?)?['valid_until'] ?? '') as String),
      accounts: [for (final a in (j['accounts'] as List? ?? const [])) _account(a as Map)],
    );
  }

  static BankAccountRef _account(Map a) {
    final accountId = (a['account_id'] as Map?) ?? const {};
    return BankAccountRef(
      id: a['uid'] as String,
      currency: (a['currency'] ?? 'EUR') as String,
      iban: accountId['iban'] as String?,
      name: a['name'] as String?,
      product: a['product'] as String?,
      cashAccountType: a['cash_account_type'] as String?,
    );
  }

  @override
  Future<String> sessionStatus(String sessionId) async =>
      (((await _api('GET', '/sessions/$sessionId')) as Map)['status'] ?? 'UNKNOWN') as String;

  @override
  Future<void> revoke(String sessionId) => _api('DELETE', '/sessions/$sessionId');

  @override
  Future<List<BankBalance>> balances(String accountId) async {
    final j = (await _api('GET', '/accounts/$accountId/balances')) as Map<String, dynamic>;
    return [
      for (final b in (j['balances'] as List? ?? const []))
        BankBalance(
          cents: toCents(((b as Map)['balance_amount'] as Map)['amount']),
          currency: ((b['balance_amount'] as Map)['currency'] ?? 'EUR') as String,
          type: (b['balance_type'] ?? '') as String,
          date: DateTime.tryParse('${b['reference_date'] ?? b['last_change_date_time'] ?? ''}'),
        ),
    ];
  }

  @override
  Future<List<BankTransaction>> transactions(String accountId, {required DateTime from}) async {
    final raw = <Map<String, dynamic>>[];
    String? cont;
    var pages = 0;
    do {
      final j = (await _api(
        'GET',
        '/accounts/$accountId/transactions',
        query: {'date_from': dayKey(from), 'continuation_key': cont},
      )) as Map<String, dynamic>;
      for (final t in (j['transactions'] as List? ?? const [])) {
        raw.add((t as Map).cast<String, dynamic>());
      }
      cont = j['continuation_key'] as String?;
      pages++;
    } while (cont != null && cont.isNotEmpty && pages < 200);
    return parseAll(raw);
  }

  /// All of [raw]. Two equal payments on one day that the bank gave no reference are two payments: the second gets an
  /// id of its own, and the first keeps the one it always had.
  static List<BankTransaction> parseAll(Iterable<Map<String, dynamic>> raw) {
    final seen = <String, int>{};
    return [
      for (final t in raw)
        if (parseTransaction(t) case final tx)
          switch (tx.booked && !_hasReference(t) ? seen[tx.id] = (seen[tx.id] ?? 0) + 1 : 1) {
            1 => tx,
            final n => tx.withId('${tx.id}-$n'),
          },
    ];
  }

  static bool _hasReference(Map t) => '${t['entry_reference'] ?? t['transaction_id'] ?? ''}'.isNotEmpty;

  /// One Enable Banking transaction as Hub sees it.
  static BankTransaction parseTransaction(Map<String, dynamic> t) {
    final amount = (t['transaction_amount'] as Map?) ?? const {};
    final debit = t['credit_debit_indicator'] == 'DBIT';
    final cents = toCents(amount['amount']).abs() * (debit ? -1 : 1);
    final date = DateTime.tryParse('${t['booking_date'] ?? t['value_date'] ?? t['transaction_date'] ?? ''}');
    final other = debit ? t['creditor'] : t['debtor'];
    final otherAccount = debit ? t['creditor_account'] : t['debtor_account'];
    final name = ((other is Map ? other['name'] : null) ?? '') as String;
    final iban =
        ((otherAccount is Map ? (otherAccount['iban'] ?? (otherAccount['other'] as Map?)?['identification']) : null) ??
                '')
            as String;
    final remittance = [for (final r in (t['remittance_information'] as List? ?? const [])) '$r'].join(' ').trim();
    final description = remittance.isNotEmpty
        ? remittance
        : name.isNotEmpty
        ? name
        : ((t['bank_transaction_code'] as Map?)?['description'] ?? t['note'] ?? '') as String;
    final ref = (t['entry_reference'] ?? t['transaction_id']) as String?;
    final day = date == null ? '' : dayKey(date);
    return BankTransaction(
      id: ref != null && ref.isNotEmpty ? ref : 'h${_hash('$day|$cents|$description|$name')}',
      date: date == null ? DateTime.now() : DateTime(date.year, date.month, date.day),
      cents: cents,
      currency: (amount['currency'] ?? 'EUR') as String,
      description: description.replaceAll(RegExp(r'\s+'), ' '),
      counterparty: name,
      counterpartyIban: iban,
      mcc: t['merchant_category_code'] as String?,
      booked: (t['status'] ?? 'BOOK') == 'BOOK',
    );
  }

  static String _hash(String s) {
    final d = SHA256Digest().process(Uint8List.fromList(utf8.encode(s)));
    return [for (final b in d.take(10)) b.toRadixString(16).padLeft(2, '0')].join();
  }
}

String _b64url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// The token Enable Banking expects: RS256, kid = application id.
String signJwt(String appId, RSAPrivateKey key, int nowSeconds) {
  final header = _b64url(utf8.encode(jsonEncode({'typ': 'JWT', 'alg': 'RS256', 'kid': appId})));
  final payload = _b64url(
    utf8.encode(
      jsonEncode({
        'iss': 'enablebanking.com',
        'aud': 'api.enablebanking.com',
        'iat': nowSeconds,
        'exp': nowSeconds + 3600,
      }),
    ),
  );
  final signer = RSASigner(SHA256Digest(), '0609608648016503040201')
    ..init(true, PrivateKeyParameter<RSAPrivateKey>(key));
  final sig = signer.generateSignature(Uint8List.fromList(utf8.encode('$header.$payload')));
  return '$header.$payload.${_b64url(sig.bytes)}';
}

/// Reads a PEM RSA private key: PKCS#8 ("BEGIN PRIVATE KEY", what Enable Banking's Control Panel
/// downloads) or PKCS#1 ("BEGIN RSA PRIVATE KEY").
RSAPrivateKey parseRsaPrivateKey(String pem) {
  final body = pem.replaceAll(RegExp(r'-----[^-]+-----'), '').replaceAll(r'\n', '').replaceAll(RegExp(r'\s+'), '');
  if (body.isEmpty) throw const FormatException('The key file is empty.');
  final der = base64.decode(body);
  var seq = ASN1Parser(der).nextObject() as ASN1Sequence;
  final els = seq.elements!;
  // PKCS#8 wraps the PKCS#1 key in an octet string after the algorithm identifier.
  if (els.length == 3 && els[2] is ASN1OctetString) {
    seq = ASN1Parser((els[2] as ASN1OctetString).octets!).nextObject() as ASN1Sequence;
  }
  final k = seq.elements!;
  if (k.length < 6) throw const FormatException('This is not an RSA private key.');
  BigInt n(int i) => (k[i] as ASN1Integer).integer!;
  return RSAPrivateKey(n(1), n(3), n(4), n(5));
}
