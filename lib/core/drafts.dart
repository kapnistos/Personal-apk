import 'dart:convert';

import 'package:flutter/material.dart';

import 'settings.dart';

/// Something new that was typed but never saved, kept under [key] in the settings so it survives the phone
/// closing the app. Editors write one when they go to the background or are closed without Save, and offer it
/// back the next time something new is started.
class Draft {
  const Draft(this.key);
  final String key;

  Map<String, dynamic>? read(AppSettings settings) {
    final raw = settings.raw(key);
    if (raw == null || raw.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null; // A draft from an older version that no longer reads: nothing to offer.
    }
  }

  void write(AppSettings settings, Map<String, dynamic> value) => settings.setRaw(key, jsonEncode(value), quiet: true);

  void clear(AppSettings settings) => settings.setRaw(key, '', quiet: true);
}

/// "Restore your unsaved event?" True to bring it back, false to throw it away, null when dismissed.
Future<bool?> askRestoreDraft(BuildContext context, String what) => showDialog<bool>(
  context: context,
  builder: (d) => AlertDialog(
    title: Text('Restore your unsaved $what?'),
    content: Text('You started a $what earlier and did not save it.'),
    actions: [
      TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Discard')),
      FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Restore')),
    ],
  ),
);
