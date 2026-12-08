import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../db/database.dart';
import 'bank_provider.dart';
import 'finance_sync.dart';
import 'secrets.dart';

/// Linking a bank: pick it, approve read-only access at the bank, come back with a code, and turn
/// the code into a consent (session) whose accounts land on the Wallet's account cards.
///
/// The bank sends the person to [redirectUrl], a static page on the project's GitHub site that
/// hands the code to the app: on phones it opens `ember://eb-callback?code=…`, on a computer it
/// shows the code to paste. The code is useless without the private key on this device.
class BankLinker {
  BankLinker(
    this.db, {
    FinanceSecrets? secrets,
    BankProvider Function(String, String)? providerFactory,
    DateTime Function()? now,
  }) : secrets = secrets ?? FinanceSecrets(),
       _factory = providerFactory,
       _now = now ?? DateTime.now;

  final AppDatabase db;
  final FinanceSecrets secrets;
  final BankProvider Function(String, String)? _factory;
  final DateTime Function() _now;

  static const redirectUrl = 'https://kapnistos.github.io/Personal-apk/eb-callback';

  /// Longest consent asked for; most banks allow 180 days.
  static const maxConsentDays = 180;

  /// Countries offered first: the Netherlands, Lithuania (Revolut's bank) and Greece.
  static const countries = {'NL': 'Netherlands', 'LT': 'Lithuania', 'GR': 'Greece'};

  /// The result of the last link, for screens to show. Null while nothing happened.
  static final lastResult = ValueNotifier<String?>(null);

  Future<BankProvider> _provider() async {
    final keys = await secrets.enableBanking();
    if (keys == null) throw BankException(0, 'Set up the Enable Banking key first.');
    return (_factory ?? FinanceSync.defaultBank)(keys.$1, keys.$2);
  }

  Future<List<BankInstitution>> institutions(String country) async {
    final list = await (await _provider()).institutions(country);
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  /// Starts the consent and returns the bank's page to open. [reconnect] is the connection being renewed.
  Future<Uri> start(BankInstitution bank, {int? reconnect}) async {
    final days = min(bank.maxConsentDays ?? maxConsentDays, maxConsentDays);
    final state = _randomState();
    final link = await (await _provider()).startLink(
      institution: bank,
      redirectUrl: redirectUrl,
      state: state,
      validUntil: _now().add(Duration(days: days)),
    );
    await secrets.setPendingLink(
      jsonEncode({'state': state, 'bank': bank.name, 'country': bank.country, 'reconnect': reconnect}),
    );
    return Uri.parse(link.url);
  }

  static String _randomState() {
    final r = Random.secure();
    return [for (var i = 0; i < 16; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  }

  /// Pulls the code (and state) out of whatever came back: the ember:// link, the GitHub page's
  /// address, or the bare code pasted by hand.
  static (String, String?)? parseReturn(String input) {
    final text = input.trim();
    if (text.isEmpty) return null;
    final uri = Uri.tryParse(text);
    if (uri != null && uri.hasScheme && uri.queryParameters['code'] != null) {
      return (uri.queryParameters['code']!, uri.queryParameters['state']);
    }
    if (RegExp(r'^[A-Za-z0-9._~\-]{8,}$').hasMatch(text)) return (text, null);
    return null;
  }

  /// Finishes a link with the code from the bank, files its accounts and runs a first sync.
  /// Returns a sentence for the person.
  Future<String> complete(String code, {String? state}) async {
    final raw = await secrets.pendingLink();
    final pending = raw == null ? const <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
    if (state != null && pending['state'] != null && state != pending['state']) {
      throw BankException(0, 'This approval belongs to an older attempt. Start the link again.');
    }
    final provider = await _provider();
    final session = await provider.completeLink(code);
    final conn = await applySession(session, reconnect: pending['reconnect'] as int?);
    await secrets.setPendingLink(null);
    final row = await (db.select(db.finConnections)..where((c) => c.id.equals(conn))).getSingle();
    var added = 0;
    try {
      added = await FinanceSync(db, secrets: secrets).syncBank(provider, row);
    } on BankException catch (e) {
      return '${session.institution} is linked, but the first sync failed: ${e.message}';
    }
    final n = session.accounts.length;
    return '${session.institution} is linked: $n ${n == 1 ? 'account' : 'accounts'}, $added transactions.';
  }

  /// Stores a consent: one connection row, and every account on a Wallet card. Existing cards are
  /// reused when they match (same last four digits, or the card named after the bank), otherwise a
  /// new card is made. Returns the connection id.
  Future<int> applySession(BankSession s, {int? reconnect}) async {
    return db.transaction(() async {
      final now = _now();
      final row = FinConnectionsCompanion(
        provider: const Value('enablebanking'),
        institution: Value(s.institution),
        country: Value(s.country),
        externalId: Value(s.id),
        validUntil: Value(s.validUntil),
        status: const Value('active'),
        lastError: const Value(''),
      );
      var connId = reconnect;
      if (connId == null) {
        final same = await (db.select(
          db.finConnections,
        )..where((c) => c.provider.equals('enablebanking') & c.institution.equals(s.institution))).getSingleOrNull();
        connId = same?.id;
      }
      if (connId == null) {
        connId = await db.into(db.finConnections).insert(row.copyWith(createdAt: Value(now)));
      } else {
        await (db.update(db.finConnections)..where((c) => c.id.equals(connId!))).write(row);
      }

      final all = await db.select(db.accounts).get();
      final used = <int>{};
      final bankWord = s.institution.toLowerCase().split(RegExp(r'[\s\-]+')).first;
      for (final (i, ref) in s.accounts.indexed) {
        final last4 = _last4(ref.iban);
        Account? hit;
        // 1. Same account linked before (a reconnect), or same last four digits.
        hit = all
            .where((a) => !used.contains(a.id) && a.connectionId == connId && last4.isNotEmpty && a.number == last4)
            .firstOrNull;
        hit ??= all
            .where((a) => !used.contains(a.id) && last4.isNotEmpty && a.number == last4 && a.provider != 'trading212')
            .firstOrNull;
        // 2. The first current account goes on the card named after the bank, if that card is kept by hand.
        if (hit == null && ref.kind == 'current') {
          hit = all
              .where(
                (a) =>
                    !used.contains(a.id) &&
                    (a.provider.isEmpty || a.connectionId == connId) &&
                    a.name.toLowerCase().contains(bankWord),
              )
              .firstOrNull;
        }
        final values = AccountsCompanion(
          provider: const Value('enablebanking'),
          externalId: Value(ref.id),
          currency: Value(ref.currency),
          kind: Value(ref.kind),
          connectionId: Value(connId),
        );
        if (hit != null) {
          used.add(hit.id);
          await (db.update(db.accounts)..where((a) => a.id.equals(hit!.id))).write(
            hit.number.isEmpty && last4.isNotEmpty ? values.copyWith(number: Value(last4)) : values,
          );
        } else {
          final names = {for (final a in await db.select(db.accounts).get()) a.name.toLowerCase()};
          var name = _newName(s.institution, ref, i);
          for (var k = 2; names.contains(name.toLowerCase()); k++) {
            name = '${_newName(s.institution, ref, i)} $k';
          }
          final id = await db
              .into(db.accounts)
              .insert(
                values.copyWith(
                  name: Value(name),
                  color: Value(colorFor(s.institution)),
                  number: Value(last4),
                  position: Value(all.length + i),
                ),
              );
          used.add(id);
        }
      }
      return connId;
    });
  }

  static String _last4(String? iban) {
    final d = (iban ?? '').replaceAll(' ', '');
    return d.length >= 4 ? d.substring(d.length - 4) : '';
  }

  static String _newName(String bank, BankAccountRef ref, int i) {
    final label = switch (ref.kind) {
      'savings' => 'Savings',
      'card' => 'Card',
      _ => (ref.name?.trim().isNotEmpty ?? false) ? ref.name!.trim() : (ref.currency == 'EUR' ? '' : ref.currency),
    };
    final base = label.isEmpty || label.toLowerCase() == bank.toLowerCase() ? bank : '$bank $label';
    return base.length > 32 ? base.substring(0, 32) : base;
  }

  static int colorFor(String bank) {
    final b = bank.toLowerCase();
    if (b.contains('abn')) return 0xFF00716B;
    if (b.contains('revolut')) return 0xFF2F55D4;
    if (b.contains('eurobank')) return 0xFFB3122E;
    return 0xFF6F6A60;
  }

  /// Ends a consent at the bank and turns its cards back into cards kept by hand.
  Future<void> disconnect(FinConnection c) async {
    try {
      if (c.externalId.isNotEmpty) await (await _provider()).revoke(c.externalId);
    } catch (_) {
      // Already gone at the bank, or no key here: still forget it locally.
    }
    await db.transaction(() async {
      await (db.update(db.accounts)..where((a) => a.connectionId.equals(c.id))).write(
        const AccountsCompanion(provider: Value(''), externalId: Value(null), connectionId: Value(null)),
      );
      await (db.delete(db.finConnections)..where((x) => x.id.equals(c.id))).go();
    });
  }
}

/// Handles ember://eb-callback?code=...&state=... when the bank's return page opens the app.
Future<void> finishBankLink(AppDatabase db, Uri uri) async {
  if (uri.scheme != 'ember' || uri.host != 'eb-callback') return;
  final parsed = BankLinker.parseReturn(uri.toString());
  if (parsed == null) {
    BankLinker.lastResult.value = 'The bank did not send an approval. Try again.';
    return;
  }
  try {
    BankLinker.lastResult.value = await BankLinker(db).complete(parsed.$1, state: parsed.$2);
  } catch (e) {
    BankLinker.lastResult.value = e is BankException ? e.message : 'Linking failed: $e';
  }
}
