import 'package:enough_mail/enough_mail.dart';

/// The folders every mailbox has in some form, whatever its server calls them.
enum MailFolder {
  inbox('Inbox'),
  sent('Sent'),
  archive('Archive'),
  drafts('Drafts'),
  spam('Spam'),
  bin('Bin');

  const MailFolder(this.label);
  final String label;

  /// What I wrote myself: there the receiver matters, not the sender.
  bool get mine => this == sent || this == drafts;
}

const _names = {
  MailFolder.sent: {
    'sent', 'sent items', 'sent messages', 'sent mail', //
    'verzonden', 'verzonden items', 'απεσταλμένα', 'gesendet', 'gesendete elemente', 'gesendete objekte', 'envoyés',
    'éléments envoyés', 'enviados', 'posta inviata',
  },
  MailFolder.archive: {
    'archive', 'archives', 'archief', 'archiv', 'αρχείο', 'αρχειοθήκη', 'archivo', 'archivio', //
  },
  MailFolder.drafts: {
    'drafts', 'draft', 'concepten', 'πρόχειρα', 'entwürfe', 'brouillons', 'borradores', 'bozze', //
  },
  MailFolder.spam: {
    'spam', 'junk', 'junk email', 'junk e-mail', 'junk mail', 'bulk mail', 'ongewenste e-mail', 'ongewenst', //
    'ανεπιθύμητα', 'ανεπιθύμητη αλληλογραφία', 'spamverdacht', 'junk-e-mail', 'indésirables', 'courrier indésirable',
  },
  MailFolder.bin: {
    'trash', 'bin', 'deleted', 'deleted items', 'deleted messages', 'prullenbak', 'verwijderde items', //
    'κάδος', 'κάδος απορριμμάτων', 'διαγραμμένα', 'papierkorb', 'gelöscht', 'gelöschte elemente', 'gelöschte objekte',
    'corbeille', 'éléments supprimés', 'papelera', 'cestino',
  },
};

bool _marked(Mailbox b, MailFolder f, bool gmail) => switch (f) {
  MailFolder.inbox => b.isInbox,
  MailFolder.sent => b.isSent,
  // Gmail has no archive: an email that is only in All Mail is archived. Elsewhere "all" is a list of everything that
  // nothing can be moved to.
  MailFolder.archive => gmail ? b.hasFlag(MailboxFlag.all) : b.isArchive,
  MailFolder.drafts => b.isDrafts,
  MailFolder.spam => b.isJunk,
  MailFolder.bin => b.isTrash,
};

/// The folder of [boxes] that is [f]: the one the server says it is, or else the one with a name people use for it.
Mailbox? findFolder(List<Mailbox> boxes, MailFolder f, {bool gmail = false}) {
  final open = boxes.where((b) => !b.isNotSelectable);
  final marked = open.where((b) => _marked(b, f, gmail)).firstOrNull;
  if (marked != null || (gmail && f == MailFolder.archive)) return marked;
  int depth(Mailbox b) => b.pathSeparator.isEmpty ? 0 : b.pathSeparator.allMatches(b.encodedPath).length;
  final named = open.where((b) => _names[f]?.contains(b.name.trim().toLowerCase()) ?? false).toList()
    ..sort((a, b) => depth(a).compareTo(depth(b)));
  return named.firstOrNull;
}

/// Which of the known folders [b] is, or null.
MailFolder? kindOf(List<Mailbox> boxes, Mailbox b, {bool gmail = false}) =>
    MailFolder.values.where((f) => findFolder(boxes, f, gmail: gmail)?.encodedPath == b.encodedPath).firstOrNull;

/// Where to look for an email, best first: not among what was thrown away, spam or unfinished, and not in lists such
/// as "all" or "starred" that show again what is in the other folders.
List<Mailbox> searchable(List<Mailbox> boxes) {
  final first = [
    for (final f in const [MailFolder.inbox, MailFolder.archive, MailFolder.sent]) ?findFolder(boxes, f),
  ];
  final never = {
    for (final f in const [MailFolder.bin, MailFolder.spam, MailFolder.drafts]) ?findFolder(boxes, f)?.encodedPath,
  };
  return [
    ...first,
    for (final b in boxes)
      if (!b.isNotSelectable &&
          !first.any((x) => x.encodedPath == b.encodedPath) &&
          !never.any((x) => b.encodedPath == x || b.encodedPath.startsWith('$x${b.pathSeparator}')) &&
          !b.hasFlag(MailboxFlag.all) &&
          !b.hasFlag(MailboxFlag.flagged))
        b,
  ];
}
