import 'package:flutter/material.dart';

import '../core/finance/currency_change.dart';
import '../core/settings.dart';
import '../core/snack.dart';

/// Changes the currency of the wallet to [to], after saying what that does to amounts that are already there. What came
/// from a bank is converted; without exchange rates for it nothing changes.
Future<void> chooseCurrency(BuildContext context, String to, {WalletCurrency? wallet}) async {
  final settings = context.settingsOnce;
  final db = context.db;
  if (to == settings.currency) return;
  final messenger = ScaffoldMessenger.of(context);
  final change = wallet ?? WalletCurrency(db);
  final outside = await change.hasOutside();
  final typed =
      (await db
              .customSelect(
                'SELECT EXISTS(SELECT 1 FROM entries) OR EXISTS(SELECT 1 FROM subscriptions) OR EXISTS(SELECT 1 FROM budgets) '
                'OR EXISTS(SELECT 1 FROM savings_goals) OR EXISTS(SELECT 1 FROM holdings) '
                'OR EXISTS(SELECT 1 FROM accounts WHERE balance_at IS NOT NULL) AS n',
              )
              .getSingle())
          .read<bool>('n');
  if ((outside || typed) && context.mounted) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Change to $to?'),
        content: Text(
          'What you typed keeps its number and gets the new sign: 10 stays 10.'
          '${outside ? ' What came from a bank or a file is converted with the exchange rate of its day.' : ''}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Change')),
        ],
      ),
    );
    if (ok != true) return;
  }
  if (await change.change(to)) {
    await settings.setCurrency(to);
  } else {
    messenger.showOnly(
      SnackBar(
        persist: false,
        content: Text('Not changed: there is no exchange rate for $to. Go online and try again.'),
      ),
    );
  }
}
