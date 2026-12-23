import 'package:flutter/foundation.dart';

import 'settings.dart';

/// Where Ember was when the phone closed it in the background: the tab, as "name|time". Only for this phone.
const lastPlaceKey = 'shell.lastTab';

/// Longer away than this is a new visit, which opens on the start tab as always.
const lastPlaceLasts = Duration(minutes: 30);

bool get _phone =>
    !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

Future<void> saveLastTab(AppSettings s, String tab, {DateTime? now}) async {
  if (_phone) await s.setRaw(lastPlaceKey, '$tab|${(now ?? DateTime.now()).millisecondsSinceEpoch}', quiet: true);
}

/// The name of the tab to go back to, or null for the start tab.
String? lastTab(AppSettings s, {DateTime? now}) {
  final parts = (s.raw(lastPlaceKey) ?? '').split('|');
  final at = parts.length == 2 ? int.tryParse(parts[1]) : null;
  if (!_phone || at == null) return null;
  final away = (now ?? DateTime.now()).difference(DateTime.fromMillisecondsSinceEpoch(at));
  return away.isNegative || away > lastPlaceLasts ? null : parts[0];
}
