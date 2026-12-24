import 'package:flutter/material.dart';

import '../../core/db/database.dart';
import '../../core/recently_deleted.dart';
import '../../core/settings.dart';
import '../../core/widgets.dart';

/// Deletes [entry] and offers Undo.
///
/// It comes back as the same transaction, sync id included. A shared bill is tied to that id: put back under a
/// new one, a €60 dinner split three ways would count as €60 of your own spending again.
void deleteEntryWithUndo(BuildContext context, Entry entry, {String message = 'Entry deleted'}) {
  final db = context.db;
  final gone = db.deletedBy(() => db.deleteEntry(entry.id));
  showUndo(context, message, () async {
    if (await db.bringBackAll(await gone) == 0) await db.restoreEntry(entry);
  });
}
