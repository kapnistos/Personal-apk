/// The one place Hub talks to an open-banking aggregator. Enable Banking implements it today;
/// GoCardless Bank Account Data or Salt Edge can be added as another implementation without
/// touching sync, storage or screens. Read-only: there is no payment method on purpose.
abstract class BankProvider {
  /// Stored in fin_connections.provider and entries.source.
  String get id;

  /// Banks available in [country] (ISO code, e.g. NL, GR, LT).
  Future<List<BankInstitution>> institutions(String country);

  /// Starts the bank's consent screen. Open [BankLinkStart.url] in a browser; the bank sends the
  /// person back to [redirectUrl] with a code (and [state]) to pass to [completeLink].
  Future<BankLinkStart> startLink({
    required BankInstitution institution,
    required String redirectUrl,
    required String state,
    required DateTime validUntil,
  });

  /// Turns the code from the redirect into a session with its accounts.
  Future<BankSession> completeLink(String code);

  /// AUTHORIZED, EXPIRED, REVOKED, CLOSED, ...
  Future<String> sessionStatus(String sessionId);

  /// Ends the consent at the bank.
  Future<void> revoke(String sessionId);

  Future<List<BankBalance>> balances(String accountId);

  /// Booked transactions from [from] (inclusive) up to today, every page.
  Future<List<BankTransaction>> transactions(String accountId, {required DateTime from});
}

class BankInstitution {
  const BankInstitution({required this.name, required this.country, this.logo, this.maxConsentDays});

  final String name;
  final String country;
  final String? logo;

  /// Longest consent this bank allows, in days (often 180).
  final int? maxConsentDays;
}

class BankLinkStart {
  const BankLinkStart(this.url, this.authorizationId);
  final String url;
  final String authorizationId;
}

class BankAccountRef {
  const BankAccountRef({
    required this.id,
    required this.currency,
    this.iban,
    this.name,
    this.product,
    this.cashAccountType,
  });

  final String id;
  final String currency;
  final String? iban;
  final String? name;
  final String? product;

  /// CACC current, SVGS savings, CARD card, ...
  final String? cashAccountType;

  /// current, savings or card, as Hub's accounts.kind.
  String get kind => switch (cashAccountType) {
    'SVGS' => 'savings',
    'CARD' => 'card',
    _ => 'current',
  };
}

class BankSession {
  const BankSession({
    required this.id,
    required this.institution,
    required this.country,
    required this.validUntil,
    required this.accounts,
  });

  final String id;
  final String institution;
  final String country;
  final DateTime validUntil;
  final List<BankAccountRef> accounts;
}

class BankBalance {
  const BankBalance({required this.cents, required this.currency, required this.type, this.date});
  final int cents;
  final String currency;

  /// ISO 20022 balance type: CLAV, ITAV, CLBD, XPCD, ...
  final String type;
  final DateTime? date;
}

class BankTransaction {
  const BankTransaction({
    required this.id,
    required this.date,
    required this.cents,
    required this.currency,
    required this.description,
    this.counterparty = '',
    this.counterpartyIban = '',
    this.mcc,
    this.booked = true,
  });

  BankTransaction withId(String id) => BankTransaction(
    id: id,
    date: date,
    cents: cents,
    currency: currency,
    description: description,
    counterparty: counterparty,
    counterpartyIban: counterpartyIban,
    mcc: mcc,
    booked: booked,
  );

  /// Stable id within the account (the bank's reference, or a hash of the fields when it gives none).
  final String id;
  final DateTime date;

  /// Signed in [currency]: negative is money out.
  final int cents;
  final String currency;
  final String description;
  final String counterparty;
  final String counterpartyIban;
  final String? mcc;
  final bool booked;
}

class BankException implements Exception {
  BankException(this.status, this.message, {this.code, this.retryAfter});

  final int status;
  final String message;

  /// The aggregator's error code, e.g. EXPIRED_SESSION or ASPSP_RATE_LIMIT_EXCEEDED.
  final String? code;
  final Duration? retryAfter;

  bool get rateLimited => status == 429 || code == 'ASPSP_RATE_LIMIT_EXCEEDED';

  /// The consent can no longer be used; the person has to reconnect.
  bool get consentGone =>
      !rateLimited &&
      const {'EXPIRED_SESSION', 'CLOSED_SESSION', 'REVOKED_SESSION', 'SESSION_DOES_NOT_EXIST'}.contains(code);

  bool get applicationInactive => status == 403 && message.toLowerCase().contains('not active');

  @override
  String toString() => message;
}

/// Picks the balance a person expects to see: booked/closing first, then available.
BankBalance? pickBalance(List<BankBalance> all) {
  for (final type in const ['CLBD', 'ITBD', 'XPCD', 'CLAV', 'ITAV', 'OPBD', 'PRCD', 'FWAV', 'VALU', 'OTHR']) {
    for (final b in all) {
      if (b.type == type) return b;
    }
  }
  return all.isEmpty ? null : all.first;
}
