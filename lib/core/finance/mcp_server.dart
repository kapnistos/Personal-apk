import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';

import '../ai_access.dart';
import '../db/database.dart';
import '../format.dart';
import 'forecast.dart';
import 'fx.dart' show dayKey;
import 'own_transfers.dart';
import 'planner.dart';
import 'wallet_currency.dart';
import 'your_share.dart';

/// Read-only JSON-RPC 2.0 Model Context Protocol (MCP) server exposing Ember's
/// local finance database (`entries`, `accounts`, `subscriptions`, `budgets`,
/// `broker_positions`, `invest_activity`, `portfolio_snapshots`, `fin_connections`,
/// `sync_runs`, and `settings`).
///
/// Strictly read-only: makes no bank/broker network calls, performs no writes, and
/// never accesses or returns API keys, PEM files, or session tokens.
class EmberFinanceMcpServer {
  EmberFinanceMcpServer(this.db, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final AppDatabase db;
  final DateTime Function() _now;

  static const serverName = 'ember-finance';
  static const serverVersion = '1.0.0';
  static const defaultProtocolVersion = '2024-11-05';

  static final List<Map<String, dynamic>> _toolDefinitions = [
    {
      'name': 'get_overview',
      'description':
          'Get monthly income, transfer-adjusted spending, net cash flow, account balances, '
          'savings, investments, and spending target progress.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'month': {'type': 'string', 'description': 'Optional month in YYYY-MM format (defaults to current month).'},
        },
        'additionalProperties': false,
      },
    },
    {
      'name': 'list_accounts',
      'description': 'List all bank, savings, card, and broker accounts with current balances and currencies.',
      'inputSchema': {
        'type': 'object',
        'properties': <String, dynamic>{},
        'additionalProperties': false,
      },
    },
    {
      'name': 'list_transactions',
      'description': 'Search and filter wallet transactions across all accounts.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'from': {'type': 'string', 'description': 'Inclusive start date (YYYY-MM-DD).'},
          'to': {'type': 'string', 'description': 'Inclusive end date (YYYY-MM-DD).'},
          'account': {'type': 'string', 'description': 'Filter by account name.'},
          'category': {'type': 'string', 'description': 'Filter by category.'},
          'kind': {'type': 'string', 'description': 'expense, income, subscription, tax, or transfer.'},
          'query': {'type': 'string', 'description': 'Search text for note, counterparty, category, or account.'},
          'exclude_transfers': {
            'type': 'boolean',
            'description': 'Exclude own-account transfers detected across accounts.',
          },
          'limit': {'type': 'integer', 'description': 'Maximum transactions to return (1-500, default 50).'},
        },
        'additionalProperties': false,
      },
    },
    {
      'name': 'spending_by_category',
      'description': 'Get transfer-adjusted spending totals grouped by category for a month or date range.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'month': {'type': 'string', 'description': 'Optional month in YYYY-MM format.'},
          'from': {'type': 'string', 'description': 'Optional inclusive start date (YYYY-MM-DD).'},
          'to': {'type': 'string', 'description': 'Optional inclusive end date (YYYY-MM-DD).'},
        },
        'additionalProperties': false,
      },
    },
    {
      'name': 'list_budgets',
      'description': 'List monthly spending target and per-category budgets with 80%/100% alert status.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'month': {'type': 'string', 'description': 'Optional month in YYYY-MM format (defaults to current month).'},
        },
        'additionalProperties': false,
      },
    },
    {
      'name': 'list_recurring',
      'description': 'List configured recurring payments and recurring patterns detected from transaction history.',
      'inputSchema': {
        'type': 'object',
        'properties': <String, dynamic>{},
        'additionalProperties': false,
      },
    },
    {
      'name': 'get_portfolio',
      'description':
          'Get broker positions, manual holdings, latest portfolio snapshot, recent investment activity, '
          'and Time-Weighted Return (TWR) when snapshot history is available.',
      'inputSchema': {
        'type': 'object',
        'properties': <String, dynamic>{},
        'additionalProperties': false,
      },
    },
    {
      'name': 'get_cashflow_forecast',
      'description': 'Project monthly income, recurring bills, average discretionary spend, and ending balance.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'months': {'type': 'integer', 'description': 'Number of months to project (1-3, default 3).'},
        },
        'additionalProperties': false,
      },
    },
    {
      'name': 'get_payday_plan',
      'description':
          'What is safe to spend until the next payday: balance now, bills due before then, money kept aside, '
          'the amount left per day, and payments expected in the next 30 days.',
      'inputSchema': {
        'type': 'object',
        'properties': <String, dynamic>{},
        'additionalProperties': false,
      },
    },
    {
      'name': 'get_sync_status',
      'description': 'Get non-secret status of bank/broker connections and recent finance sync runs.',
      'inputSchema': {
        'type': 'object',
        'properties': <String, dynamic>{},
        'additionalProperties': false,
      },
    },
  ];

  /// Handles a single decoded JSON-RPC 2.0 message. Returns `null` for notifications.
  Future<Map<String, dynamic>?> handleRequest(Map<String, dynamic> req) async {
    final hasId = req.containsKey('id') && req['id'] != null;
    final id = req['id'];
    final method = req['method'];
    final rawParams = req['params'];

    if (method is! String || method.isEmpty) {
      return hasId ? _error(id, -32600, 'Invalid Request: missing method') : null;
    }
    // Without an id it is a notification: those never get an answer, and none of them does anything here.
    if (!hasId) return null;
    if (rawParams != null && rawParams is! Map) return _error(id, -32602, 'Invalid params: expected an object');
    final params = (rawParams as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};

    switch (method) {
      case 'initialize':
        final requested = params['protocolVersion'];
        return _result(id, {
          'protocolVersion': requested is String && requested.isNotEmpty ? requested : defaultProtocolVersion,
          'capabilities': {
            'tools': {'listChanged': false},
          },
          'serverInfo': {'name': serverName, 'version': serverVersion},
        });
      case 'notifications/initialized':
      case 'initialized':
      case 'ping':
        return _result(id, <String, dynamic>{});
      case 'tools/list':
        return _result(id, {'tools': _toolDefinitions});
      case 'tools/call':
        final name = params['name'];
        final rawArgs = params['arguments'];
        if (name is! String || name.isEmpty) {
          return _error(id, -32602, 'Missing tool name');
        }
        if (rawArgs != null && rawArgs is! Map) {
          return _error(id, -32602, 'Invalid params: arguments must be an object');
        }
        try {
          final args = (rawArgs as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
          _checkArguments(name, args);
          final payload = await _callTool(name, args);
          return _result(id, {
            'content': [
              {'type': 'text', 'text': const JsonEncoder.withIndent('  ').convert(payload)},
            ],
            'isError': false,
          });
        } on _UnknownToolException catch (e) {
          return _result(id, {
            'content': [
              {'type': 'text', 'text': e.message},
            ],
            'isError': true,
          });
        } on ArgumentError catch (e) {
          return _result(id, {
            'content': [
              {'type': 'text', 'text': 'Invalid arguments: ${e.message}'},
            ],
            'isError': true,
          });
        } catch (e) {
          // Always answer under the request's own id, or the client waits for ever.
          return _result(id, {
            'content': [
              {'type': 'text', 'text': 'Could not read the Ember database: $e'},
            ],
            'isError': true,
          });
        }
      default:
        return _error(id, -32601, 'Method not found: $method');
    }
  }

  /// Runs the newline-delimited JSON-RPC 2.0 loop over stdio.
  Future<void> serveStdio({Stream<List<int>>? input, IOSink? output}) async {
    final inStream = input ?? stdin;
    final outSink = output ?? stdout;
    // One broken byte must not end the session.
    final lines = inStream.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter());

    await for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      Map<String, dynamic>? response;
      try {
        final decoded = jsonDecode(line);
        if (decoded is! Map) {
          response = _error(null, -32600, 'Invalid Request: expected JSON object');
        } else {
          response = await handleRequest(decoded.cast<String, dynamic>());
        }
      } on FormatException catch (e) {
        response = _error(null, -32700, 'Parse error: ${e.message}');
      } catch (e) {
        response = _error(null, -32603, 'Internal error: $e');
      }
      if (response != null) {
        outSink.writeln(jsonEncode(response));
      }
    }
  }

  /// Holds [args] against the tool's own input schema, so a wrong name or type is told instead of quietly giving
  /// the figures for something else.
  void _checkArguments(String tool, Map<String, dynamic> args) {
    final def = _toolDefinitions.where((t) => t['name'] == tool).firstOrNull;
    if (def == null) return;
    final known = (def['inputSchema'] as Map)['properties'] as Map;
    for (final MapEntry(:key, :value) in args.entries) {
      final spec = known[key] as Map?;
      if (spec == null) {
        throw ArgumentError('unknown argument "$key"${known.isEmpty ? '' : ' (use ${known.keys.join(', ')})'}');
      }
      if (value == null) continue;
      final ok = switch (spec['type']) {
        'string' => value is String,
        'boolean' => value is bool,
        _ => value is num && value.isFinite && value == value.truncate(),
      };
      if (!ok) throw ArgumentError('$key must be ${spec['type'] == 'integer' ? 'a whole number' : 'a ${spec['type']}'}');
    }
  }

  Map<String, dynamic> _result(dynamic id, Map<String, dynamic> result) => {
    'jsonrpc': '2.0',
    'id': id,
    'result': result,
  };

  Map<String, dynamic> _error(dynamic id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };

  Future<Map<String, dynamic>> _callTool(String name, Map<String, dynamic> args) async {
    // Everything here is about money. Read again for each question, so a switch in the app counts at once.
    final settings = await db.readSettings();
    if (!AiAccess.from((k) => settings[k]).reads('money')) {
      throw _UnknownToolException(
        'Wallet is switched off for AI in Ember on this computer. The owner can switch it on under AI settings.',
      );
    }
    // Which transactions are moves between the person's own accounts, and whether they want them left out.
    await refreshOwnTransfers(db);
    return switch (name) {
      'get_overview' => _getOverview(args),
      'list_accounts' => _listAccounts(),
      'list_transactions' => _listTransactions(args),
      'spending_by_category' => _spendingByCategory(args),
      'list_budgets' => _listBudgets(args),
      'list_recurring' => _listRecurring(),
      'get_portfolio' => _getPortfolio(),
      'get_cashflow_forecast' => _getCashflowForecast(args),
      'get_payday_plan' => _getPaydayPlan(),
      'get_sync_status' => _getSyncStatus(),
      _ => throw _UnknownToolException('Unknown tool: $name'),
    };
  }

  DateTime _parseMonth(String? raw) {
    final now = _now();
    if (raw == null || raw.trim().isEmpty) return DateTime(now.year, now.month);
    final m = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(raw.trim());
    if (m == null) throw ArgumentError('month must be YYYY-MM');
    final year = int.parse(m[1]!);
    final month = int.parse(m[2]!);
    if (month < 1 || month > 12) throw ArgumentError('month out of range (1-12)');
    return DateTime(year, month);
  }

  DateTime _parseDay(String raw, String field) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(raw.trim());
    if (m == null) throw ArgumentError('$field must be YYYY-MM-DD');
    final d = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
    // DateTime rolls 31 February on into March.
    if (dayKey(d) != raw.trim()) throw ArgumentError('$field is not a day that exists');
    return d;
  }

  int _signedCents(Entry e) => switch (e.kind) {
    EntryKind.income => e.amountCents,
    EntryKind.transfer => 0,
    _ => -e.amountCents,
  };

  int _computedAccountBalance(Account a, List<Entry> accountEntries, DateTime now) {
    var bal = a.balanceCents;
    if (a.balanceAt == null) return bal;
    for (final e in accountEntries) {
      if (e.date.isAfter(a.balanceAt!) && !e.date.isAfter(now)) {
        bal += _signedCents(e);
      }
    }
    return bal;
  }

  Future<Map<String, dynamic>> _getOverview(Map<String, dynamic> args) async {
    final now = _now();
    final month = _parseMonth(args['month'] as String?);
    final nextMonth = DateTime(month.year, month.month + 1);
    final settings = await db.readSettings();
    final currency = settings['currency'] ?? 'EUR';
    final targetCents = int.tryParse(settings['wallet.target'] ?? '');

    final accounts = await db.select(db.accounts).get();
    final allEntries = await db.select(db.entries).get();
    final goals = await db.select(db.savingsGoals).get();
    final moves = await db.select(db.savingsMoves).get();
    final holdings = await db.select(db.holdings).get();

    final paddedStart = addDays(month, -3);
    final paddedEnd = addDays(nextMonth, 3);
    final windowEntries = allEntries
        .where((e) => !e.date.isBefore(paddedStart) && e.date.isBefore(paddedEnd))
        .toList();
    final transferIds = ownTransferIds(windowEntries);
    final monthEntries = windowEntries.where((e) => !e.date.isBefore(month) && e.date.isBefore(nextMonth)).toList();
    // The same rule as the Wallet: what is dated after today is planned, not money in or out yet.
    final tomorrow = addDays(dateOnly(now), 1);
    var plannedIn = 0;
    var plannedOut = 0;

    var incomeCents = 0;
    var expenseCents = 0;
    var excludedTransfers = 0;
    for (final e in monthEntries) {
      if (e.kind == EntryKind.transfer || transferIds.contains(e.id)) {
        excludedTransfers++;
        continue;
      }
      if (!e.date.isBefore(tomorrow)) {
        e.kind == EntryKind.income ? plannedIn += countedCents(e) : plannedOut += countedCents(e);
        continue;
      }
      if (e.kind == EntryKind.income) {
        incomeCents += countedCents(e);
      } else {
        expenseCents += countedCents(e);
      }
    }

    final byAccount = <String, List<Entry>>{};
    for (final e in allEntries) {
      (byAccount[e.account.trim().toLowerCase()] ??= []).add(e);
    }

    var cashAccountsCents = 0;
    var brokerAccountsCents = 0;
    for (final a in accounts) {
      if (a.balanceAt == null) continue;
      final bal = _computedAccountBalance(a, byAccount[a.name.trim().toLowerCase()] ?? const [], now);
      if (a.kind == 'broker') {
        brokerAccountsCents += bal;
      } else {
        cashAccountsCents += bal;
      }
    }

    final boughtGoalIds = {
      for (final g in goals)
        if (g.purpose == 'purchase' && g.doneAt != null) g.id,
    };
    final savingsCents = moves.where((m) => !boughtGoalIds.contains(m.goalId)).fold<int>(0, (s, m) => s + m.amountCents);
    final manualHoldingsCents = holdings.fold<int>(0, (s, h) => s + (h.units * h.price * 100).round());
    final investmentsCents = manualHoldingsCents + brokerAccountsCents;

    return {
      'currency': currency,
      'month': '${month.year.toString().padLeft(4, '0')}-${month.month.toString().padLeft(2, '0')}',
      'monthlyIncomeCents': incomeCents,
      'monthlySpendingCents': expenseCents,
      'monthlyNetCents': incomeCents - expenseCents,
      'plannedIncomeCents': plannedIn,
      'plannedSpendingCents': plannedOut,
      'excludedTransferEntries': excludedTransfers,
      'spendingTargetCents': targetCents,
      'netWorth': {
        'cashAccountsCents': cashAccountsCents,
        'savingsGoalsCents': savingsCents,
        'investmentsCents': investmentsCents,
        'totalCents': cashAccountsCents + savingsCents + investmentsCents,
      },
    };
  }

  Future<Map<String, dynamic>> _listAccounts() async {
    final now = _now();
    final settings = await db.readSettings();
    final defaultCurrency = settings['currency'] ?? 'EUR';
    final accounts = await (db.select(
      db.accounts,
    )..orderBy([(a) => OrderingTerm.asc(a.position), (a) => OrderingTerm.asc(a.id)])).get();
    final entries = await db.select(db.entries).get();
    final byAccount = <String, List<Entry>>{};
    for (final e in entries) {
      (byAccount[e.account.trim().toLowerCase()] ??= []).add(e);
    }

    return {
      'defaultCurrency': defaultCurrency,
      'accounts': [
        for (final a in accounts)
          {
            'id': a.id,
            'name': a.name,
            'kind': a.kind,
            // Balances are converted when they come in, whatever the account itself is in.
            'balanceCurrency': defaultCurrency,
            'accountCurrency': a.currency,
            'provider': a.provider.isEmpty ? 'manual' : a.provider,
            'hasBalance': a.balanceAt != null,
            'balanceCents': a.balanceAt == null
                ? null
                : _computedAccountBalance(a, byAccount[a.name.trim().toLowerCase()] ?? const [], now),
            'reportedBalanceCents': a.balanceCents,
            'balanceAt': a.balanceAt?.toIso8601String(),
            'syncedAt': a.syncedAt?.toIso8601String(),
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _listTransactions(Map<String, dynamic> args) async {
    final fromRaw = args['from'] as String?;
    final toRaw = args['to'] as String?;
    final from = fromRaw == null || fromRaw.trim().isEmpty ? null : _parseDay(fromRaw, 'from');
    final toExclusive = toRaw == null || toRaw.trim().isEmpty ? null : addDays(_parseDay(toRaw, 'to'), 1);
    final accountFilter = (args['account'] as String?)?.trim().toLowerCase();
    final categoryFilter = (args['category'] as String?)?.trim().toLowerCase();
    final kindFilter = (args['kind'] as String?)?.trim().toLowerCase();
    if (kindFilter != null && kindFilter.isNotEmpty && !EntryKind.values.any((k) => k.name == kindFilter)) {
      throw ArgumentError('kind must be one of ${EntryKind.values.map((k) => k.name).join(', ')}');
    }
    final query = (args['query'] as String?)?.trim().toLowerCase();
    final excludeTransfers = args['exclude_transfers'] == true;
    final limit = ((args['limit'] as num?)?.toInt() ?? 50).clamp(1, 500);

    final all = await (db.select(
      db.entries,
    )..orderBy([(e) => OrderingTerm.desc(e.date), (e) => OrderingTerm.desc(e.id)])).get();
    final transferIds = excludeTransfers ? ownTransferIds(all, enabled: true) : const <int>{};

    final filtered = <Entry>[];
    for (final e in all) {
      if (from != null && e.date.isBefore(from)) continue;
      if (toExclusive != null && !e.date.isBefore(toExclusive)) continue;
      if (accountFilter != null && accountFilter.isNotEmpty && e.account.trim().toLowerCase() != accountFilter) {
        continue;
      }
      if (categoryFilter != null && categoryFilter.isNotEmpty && e.category.trim().toLowerCase() != categoryFilter) {
        continue;
      }
      if (kindFilter != null && kindFilter.isNotEmpty && e.kind.name != kindFilter) continue;
      if (excludeTransfers && (e.kind == EntryKind.transfer || transferIds.contains(e.id))) continue;
      if (query != null && query.isNotEmpty) {
        final haystack = '${e.note} ${e.counterparty} ${e.category} ${e.account} ${e.kind.name}'.toLowerCase();
        if (!haystack.contains(query)) continue;
      }
      filtered.add(e);
    }

    final settings = await db.readSettings();
    return {
      'totalMatches': filtered.length,
      'returned': filtered.take(limit).length,
      'transactions': [
        for (final e in filtered.take(limit))
          {
            'id': e.id,
            'date': dayKey(e.date),
            'kind': e.kind.name,
            'category': e.category,
            'amountCents': e.amountCents,
            'signedCents': _signedCents(e),
            'amountCurrency': settings['currency'] ?? 'EUR',
            'originalCurrency': e.currency,
            'originalCents': e.originalCents,
            'account': e.account,
            'counterparty': e.counterparty,
            'note': e.note,
            'source': e.source,
            'categoryLocked': e.categoryLocked,
            'betweenOwnAccounts': isOwnTransfer(e),
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _spendingByCategory(Map<String, dynamic> args) async {
    final fromRaw = args['from'] as String?;
    final toRaw = args['to'] as String?;
    late final DateTime from;
    late final DateTime toExclusive;
    if ((fromRaw != null && fromRaw.trim().isNotEmpty) || (toRaw != null && toRaw.trim().isNotEmpty)) {
      from = fromRaw == null || fromRaw.trim().isEmpty ? DateTime(2000) : _parseDay(fromRaw, 'from');
      toExclusive = toRaw == null || toRaw.trim().isEmpty
          ? DateTime(2100)
          : addDays(_parseDay(toRaw, 'to'), 1);
    } else {
      from = _parseMonth(args['month'] as String?);
      toExclusive = DateTime(from.year, from.month + 1);
    }

    final paddedFrom = addDays(from, -3);
    final paddedTo = addDays(toExclusive, 3);
    final window = await (db.select(
      db.entries,
    )..where((e) => e.date.isBiggerOrEqualValue(paddedFrom) & e.date.isSmallerThanValue(paddedTo))).get();
    final transferIds = ownTransferIds(window);

    final totals = <String, int>{};
    final counts = <String, int>{};
    var totalOut = 0;
    var planned = 0;
    final tomorrow = addDays(dateOnly(_now()), 1);

    for (final e in window) {
      if (e.date.isBefore(from) || !e.date.isBefore(toExclusive)) continue;
      if (e.kind == EntryKind.income || e.kind == EntryKind.transfer || transferIds.contains(e.id)) continue;
      if (!e.date.isBefore(tomorrow)) {
        planned += countedCents(e);
        continue;
      }
      totals[e.category] = (totals[e.category] ?? 0) + countedCents(e);
      counts[e.category] = (counts[e.category] ?? 0) + 1;
      totalOut += countedCents(e);
    }

    final sorted = totals.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return {
      'from': dayKey(from),
      'to': dayKey(addDays(toExclusive, -1)),
      'totalSpendingCents': totalOut,
      'plannedSpendingCents': planned,
      'categories': [
        for (final item in sorted)
          {
            'category': item.key,
            'amountCents': item.value,
            'count': counts[item.key] ?? 0,
            'sharePercent': totalOut == 0 ? 0.0 : double.parse((item.value * 100 / totalOut).toStringAsFixed(1)),
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _listBudgets(Map<String, dynamic> args) async {
    final month = _parseMonth(args['month'] as String?);
    final nextMonth = DateTime(month.year, month.month + 1);
    final settings = await db.readSettings();
    final targetCents = int.tryParse(settings['wallet.target'] ?? '');
    final settingsBudgets = parseCategoryBudgets(settings[categoryBudgetsKey]);
    final tableBudgets = await db.select(db.budgets).get();
    final budgets = mergeCategoryBudgets(settingsBudgets, tableBudgets);

    final paddedFrom = addDays(month, -3);
    final paddedTo = addDays(nextMonth, 3);
    final window = await (db.select(
      db.entries,
    )..where((e) => e.date.isBiggerOrEqualValue(paddedFrom) & e.date.isSmallerThanValue(paddedTo))).get();
    final transferIds = ownTransferIds(window);

    final spentByCat = <String, int>{};
    var totalSpent = 0;
    final tomorrow = addDays(dateOnly(_now()), 1);
    for (final e in window) {
      if (e.date.isBefore(month) || !e.date.isBefore(nextMonth) || !e.date.isBefore(tomorrow)) continue;
      if (e.kind == EntryKind.income || e.kind == EntryKind.transfer || transferIds.contains(e.id)) continue;
      spentByCat[e.category] = (spentByCat[e.category] ?? 0) + countedCents(e);
      totalSpent += countedCents(e);
    }

    final cats = budgets.keys.toList()..sort();
    return {
      'month': '${month.year.toString().padLeft(4, '0')}-${month.month.toString().padLeft(2, '0')}',
      'currency': settings['currency'] ?? 'EUR',
      'monthlyTargetCents': targetCents,
      'monthlySpentCents': totalSpent,
      'monthlyAlert': targetCents == null ? BudgetAlert.none.name : budgetAlertLevel(totalSpent, targetCents).name,
      'categoryBudgets': [
        for (final cat in cats)
          () {
            final limit = budgets[cat]!;
            final spent = spentByCat[cat] ?? 0;
            return {
              'category': cat,
              'limitCents': limit,
              'spentCents': spent,
              'remainingCents': limit - spent,
              'percentUsed': limit <= 0 ? 0.0 : double.parse((spent * 100 / limit).toStringAsFixed(1)),
              'alert': budgetAlertLevel(spent, limit).name,
            };
          }(),
      ],
    };
  }

  Future<Map<String, dynamic>> _listRecurring() async {
    final now = _now();
    final subs = await (db.select(
      db.subscriptions,
    )..orderBy([(s) => OrderingTerm.desc(s.active), (s) => OrderingTerm.asc(s.nextDate)])).get();
    final since = addMonths(dateOnly(now), -13);
    final entries = await (db.select(db.entries)..where((e) => e.date.isBiggerOrEqualValue(since))).get();
    final detected = detectRecurringPayments(entries);

    return {
      'configured': [
        for (final s in subs)
          {
            'id': s.id,
            'name': s.name,
            'amountCents': s.amountCents,
            'kind': s.kind.name,
            'category': s.category,
            'account': s.account,
            'periodMonths': s.periodMonths,
            'nextDate': dayKey(s.nextDate),
            'active': s.active,
          },
      ],
      'detectedFromHistory': [
        for (final d in detected)
          {
            'merchant': d.merchant,
            'category': d.category,
            'kind': d.kind.name,
            'averageCents': d.averageCents,
            'cadence': d.cadence.name,
            'occurrences': d.occurrences,
            'lastDate': dayKey(d.lastDate),
            'nextExpectedDate': dayKey(d.nextExpectedDate),
            'account': d.account,
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _getPortfolio() async {
    final settings = await db.readSettings();
    final currency = settings['currency'] ?? 'EUR';
    final positions = await (db.select(
      db.brokerPositions,
    )..orderBy([(p) => OrderingTerm.desc(p.valueCents)])).get();
    final holdings = await (db.select(db.holdings)..orderBy([(h) => OrderingTerm.asc(h.name)])).get();
    final snapshots = await (db.select(
      db.portfolioSnapshots,
    )..orderBy([(s) => OrderingTerm.asc(s.day)])).get();
    final activities = await (db.select(
      db.investActivity,
    )..orderBy([(a) => OrderingTerm.desc(a.date)])).get();

    final latest = snapshots.isEmpty ? null : snapshots.last;
    final twr = computeTimeWeightedReturn(snapshots, activities);
    final brokerInvestedCents = latest?.investedValueCents ?? positions.fold<int>(0, (s, p) => s + p.valueCents);
    final manualHoldingsCents = holdings.fold<int>(0, (s, h) => s + (h.units * h.price * 100).round());
    // The broker's figures are in its own currency, holdings kept by hand in the wallet's.
    final own = latest?.currency ?? currency;
    final factor = own == currency ? 1.0 : brokerFactor(await db.select(db.accounts).get(), latest, currency);
    final brokerTotalCents = brokerInvestedCents + (latest?.cashCents ?? 0);

    return {
      'currency': own,
      'summary': {
        'brokerCashCents': latest?.cashCents ?? 0,
        'brokerInvestedCents': brokerInvestedCents,
        'brokerCostCents': latest?.costCents ?? positions.fold<int>(0, (s, p) => s + p.costCents),
        'brokerUnrealisedCents': latest?.unrealisedCents ?? positions.fold<int>(0, (s, p) => s + p.unrealisedCents),
        'brokerRealisedCents': latest?.realisedCents ?? 0,
        'manualHoldingsValueCents': manualHoldingsCents,
        if (own != currency) 'manualHoldingsCurrency': currency,
        if (own != currency) 'totalValueCurrency': currency,
        'totalValueCents': factor == null ? null : (brokerTotalCents * factor).round() + manualHoldingsCents,
        'timeWeightedReturn': twr == null ? null : double.parse((twr * 100).toStringAsFixed(2)),
        'snapshotCount': snapshots.length,
        'latestSnapshotDay': latest?.day,
      },
      'brokerPositions': [
        for (final p in positions)
          {
            'provider': p.provider,
            'ticker': p.ticker,
            'isin': p.isin,
            'name': p.name,
            'currency': p.currency,
            'quantity': p.quantity,
            'averagePrice': p.averagePrice,
            'currentPrice': p.currentPrice,
            'valueCents': p.valueCents,
            'costCents': p.costCents,
            'unrealisedCents': p.unrealisedCents,
            'fxImpactCents': p.fxImpactCents,
          },
      ],
      'manualHoldings': [
        for (final h in holdings)
          {
            'id': h.id,
            'name': h.name,
            'symbol': h.symbol,
            'kind': h.kind,
            'units': h.units,
            'investedCents': h.investedCents,
            'price': h.price,
            'valueCents': (h.units * h.price * 100).round(),
            'account': h.account,
          },
      ],
      'recentActivity': [
        for (final a in activities.take(25))
          {
            'date': dayKey(a.date),
            'kind': a.kind,
            'ticker': a.ticker,
            'name': a.name,
            'quantity': a.quantity,
            'price': a.price,
            'amountCents': a.amountCents,
            'currency': a.currency,
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _getCashflowForecast(Map<String, dynamic> args) async {
    final now = _now();
    final months = ((args['months'] as num?)?.toInt() ?? 3).clamp(1, 3);
    final settings = await db.readSettings();
    final currency = settings['currency'] ?? 'EUR';

    final accounts = await db.select(db.accounts).get();
    final entries = await db.select(db.entries).get();
    final subs = await db.select(db.subscriptions).get();

    final byAccount = <String, List<Entry>>{};
    for (final e in entries) {
      (byAccount[e.account.trim().toLowerCase()] ??= []).add(e);
    }

    var currentBalanceCents = 0;
    for (final a in accounts) {
      if (a.balanceAt == null || a.kind == 'broker') continue;
      currentBalanceCents += _computedAccountBalance(a, byAccount[a.name.trim().toLowerCase()] ?? const [], now);
    }

    final forecast = buildCashFlowForecast(
      entries,
      subs,
      months: months,
      currentBalanceCents: currentBalanceCents,
      now: now,
    );

    return {
      'currency': currency,
      'startingBalanceCents': currentBalanceCents,
      'months': [
        for (final m in forecast)
          {
            'month': '${m.month.year.toString().padLeft(4, '0')}-${m.month.month.toString().padLeft(2, '0')}',
            'projectedIncomeCents': m.projectedIncomeCents,
            'recurringBillsCents': m.recurringBillsCents,
            'discretionarySpendCents': m.discretionarySpendCents,
            'netCashFlowCents': m.netCashFlowCents,
            'projectedEndingBalanceCents': m.projectedEndingBalanceCents,
          },
      ],
    };
  }

  /// The same plan as Wallet's Plan ahead screen.
  Future<Map<String, dynamic>> _getPaydayPlan() async {
    final now = _now();
    final settings = await db.readSettings();
    final since = addMonths(dateOnly(now), -13);
    final plan = buildPaydayPlan(
      accounts: await db.select(db.accounts).get(),
      entries: await (db.select(db.entries)..where((e) => e.date.isBiggerOrEqualValue(since))).get(),
      subs: await db.select(db.subscriptions).get(),
      now: now,
      keepAsideCents: int.tryParse(settings[planKeepAsideKey] ?? '') ?? 0,
    );
    final payday = plan.payday;
    return {
      'currency': settings['currency'] ?? 'EUR',
      'hasBalance': plan.hasBalance,
      'payday': payday == null
          ? null
          : {'date': dayKey(payday.next), 'name': payday.name, 'amountCents': payday.amountCents},
      'planEndsBefore': dayKey(plan.until),
      'daysLeft': plan.daysLeft,
      'balanceCents': plan.balanceCents,
      'billsBeforeCents': plan.billsBeforeCents,
      'otherIncomeBeforeCents': plan.incomeBeforeCents,
      'keepAsideCents': plan.keepAsideCents,
      'safeToSpendCents': plan.safeCents,
      'safePerDayCents': plan.perDayCents,
      'usualDailySpendingCents': plan.usualDailyCents,
      'projectedBalanceCents': plan.projectedOnPaydayCents,
      'upcoming': [
        for (final u in plan.upcoming)
          {
            'date': dayKey(u.date),
            'name': u.name,
            'signedCents': u.signedCents,
            'account': u.account,
            'foundInHistory': u.detected,
          },
      ],
    };
  }

  Future<Map<String, dynamic>> _getSyncStatus() async {
    final connections = await db.select(db.finConnections).get();
    final runs =
        await (db.select(db.syncRuns)
              ..orderBy([(r) => OrderingTerm.desc(r.startedAt)])
              ..limit(20))
            .get();

    return {
      'connections': [
        for (final c in connections)
          {
            'id': c.id,
            'provider': c.provider,
            'institution': c.institution,
            'country': c.country,
            'status': c.status,
            'validUntil': c.validUntil?.toIso8601String(),
            'lastSyncAt': c.lastSyncAt?.toIso8601String(),
            'lastError': c.lastError,
          },
      ],
      'recentSyncRuns': [
        for (final r in runs)
          {
            'id': r.id,
            'source': r.source,
            'startedAt': r.startedAt.toIso8601String(),
            'finishedAt': r.finishedAt?.toIso8601String(),
            'ok': r.ok,
            'added': r.added,
            'message': r.message,
          },
      ],
    };
  }
}

class _UnknownToolException implements Exception {
  _UnknownToolException(this.message);
  final String message;
}
