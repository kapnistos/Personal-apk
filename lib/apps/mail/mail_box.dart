part of 'mail_core.dart';

/// What came of loading a folder or looking for something.
class MailList {
  const MailList(this.items, {this.errors = const [], this.older = const {}, this.missing = false, this.cut = false});
  final List<MailItem> items;
  final List<MailError> errors;

  /// The accounts that have more behind it.
  final Set<int> older;

  /// None of the mailboxes has such a folder.
  final bool missing;

  /// It took too long to look everywhere.
  final bool cut;
}

/// How to take a move back.
class MailUndo {
  MailUndo._(
    this._account,
    this._from,
    this._to,
    this._uids,
    this._validity,
    this._names,
    this._labels, {
    required this.gmail,
    required this.stays,
  });

  final MailboxAccount _account;
  final String _from;
  final Mailbox _to;

  /// Their numbers in the new folder, when the server gave them.
  final List<int>? _uids;
  final int? _validity;
  final List<String> _names;

  /// The folders Gmail also showed each email in.
  final Set<String> _labels;
  final bool gmail;

  /// The emails are still where they were as well.
  final bool stays;
}

/// Everything the person does in the mailbox. Kept apart from [MailService], which the assistant can reach.
class MailBox {
  MailBox._();
  static final instance = MailBox._();

  MailService get _mail => MailService.instance;

  /// Goes up with every change, so a list that shows the same email elsewhere knows to look again.
  int changes = 0;

  /// The newest [count] emails of [folder] in each of [accounts]. Only the inbox is remembered after this.
  Future<MailList> load(List<MailboxAccount> accounts, MailFolder folder, {int count = 30}) async {
    if (folder == MailFolder.inbox) {
      final (items, errors) = await _mail.inbox(accounts, perAccount: count);
      return MailList(
        items,
        errors: errors,
        older: {
          for (final a in accounts)
            if (_mail._more[a.id] ?? false) a.id,
        },
      );
    }
    final found = <MailItem>[], errors = <MailError>[];
    final older = <int>{};
    var missing = 0;
    await Future.wait(
      accounts.map((a) async {
        try {
          final got = await _mail
              ._with(a, const Duration(seconds: 70), (client) async {
                final box = findFolder(await _mail._foldersOf(client, a), folder, gmail: MailService._isGmail(client));
                return box == null ? null : _mail._newest(client, a, box.encodedPath, folder, count);
              })
              .timeout(const Duration(seconds: 120));
          if (got == null) {
            missing++;
            return;
          }
          found.addAll(got.$1);
          if (got.$2) older.add(a.id);
        } catch (e) {
          _mail._boxes.remove(a.id);
          errors.add(_mail._error(e, a));
        }
      }),
    );
    return MailList(
      found..sort((x, y) => y.date.compareTo(x.date)),
      errors: errors,
      older: older,
      missing: accounts.isNotEmpty && missing == accounts.length,
    );
  }

  /// Emails with every word of [query] in them, anywhere, or with what Gmail finds for it. Newest first, at most
  /// [count] of each folder. The server does the looking.
  Future<MailList> search(List<MailboxAccount> accounts, String query, {int count = 40}) async {
    final asked = query.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
    if (asked.isEmpty) return const MailList([]);
    final found = <MailItem>[], errors = <MailError>[];
    final older = <int>{};
    var cut = false;
    await Future.wait(
      accounts.map((a) async {
        try {
          final (items, more, stopped) = await _mail
              ._with(a, const Duration(seconds: 100), (client) => _look(client, a, asked, count))
              .timeout(const Duration(seconds: 150));
          found.addAll(items);
          if (more) older.add(a.id);
          cut = cut || stopped;
        } catch (e) {
          errors.add(_mail._error(e, a));
        }
      }),
    );
    return MailList(found..sort((x, y) => y.date.compareTo(x.date)), errors: errors, older: older, cut: cut);
  }

  Future<(List<MailItem>, bool, bool)> _look(MailClient client, MailboxAccount a, String asked, int count) async {
    final imap = MailService._imap(client);
    final gmail = MailService._isGmail(client);
    final boxes = await _mail._foldersOf(client, a);
    final all = gmail ? findFolder(boxes, MailFolder.archive, gmail: true) : null;
    final where = all == null ? searchable(boxes) : [all];
    final what = searchFor(asked, gmail: gmail, utf8Already: imap.serverInfo.isEnabled('UTF8=ACCEPT'));
    final items = <MailItem>[];
    final clock = Stopwatch()..start();
    var older = false, cut = false, looked = 0;
    Object? refusal;
    for (final b in where) {
      // Mailboxes with hundreds of folders exist. The likely places come first.
      if (looked >= 60 || clock.elapsed > const Duration(seconds: 45)) {
        cut = true;
        break;
      }
      try {
        final box = await MailService._open(client, b.encodedPath);
        looked++;
        if (box.messagesExists == 0) continue;
        final r = await imap.uidSearchMessages(searchCriteria: what, responseTimeout: const Duration(seconds: 45));
        final uids = (r.matchingSequence?.toList() ?? const <int>[]).toList()..sort();
        if (uids.isEmpty) continue;
        older = older || uids.length > count;
        final newest = uids.length > count ? uids.sublist(uids.length - count) : uids;
        final got = await imap.uidFetchMessages(
          MessageSequence.fromIds(newest, isUid: true),
          MailService._summary(client),
          responseTimeout: const Duration(seconds: 60),
        );
        items.addAll(MailService._itemsOf(got, a, box, kindOf(boxes, b, gmail: gmail)));
      } on ImapException catch (e) {
        // One folder that can't be opened is no reason to find nothing. A connection that broke is.
        if (!MailService._alive(client) || e.message == 'timeout') rethrow;
        refusal = e;
        if (gmail || !isAscii(asked)) break;
      }
    }
    if (items.isEmpty && refusal != null) {
      throw isAscii(asked)
          ? refusal
          : MailProblem(
              MailProblemKind.unknown,
              'This mail server can\'t search for that',
              'It only takes plain letters without accents. Try another word.',
            );
    }
    return (items, older, cut);
  }

  /// The other emails of the conversation [items] are part of, such as my own answers. Empty when they can't be had.
  Future<List<MailItem>> rest(List<MailItem> items) async {
    final a = items.first.account;
    final known = {for (final i in items) ?messageIdOf(i)};
    try {
      return await _mail
          ._with(a, const Duration(seconds: 40), (client) async {
            final imap = MailService._imap(client);
            final gmail = MailService._isGmail(client);
            final boxes = await _mail._foldersOf(client, a);
            final thread = items.first.message.xGmThrid;
            final byThread = gmail && thread != null;
            final box = findFolder(boxes, byThread ? MailFolder.archive : MailFolder.sent, gmail: gmail);
            if (box == null) return const <MailItem>[];
            final String what;
            if (byThread) {
              what = 'X-GM-THRID $thread';
            } else {
              final names = known.where((id) => isAscii(id) && !id.contains(RegExp(r'["\\]'))).toList();
              if (names.isEmpty) return const <MailItem>[];
              final terms = [
                for (final id in names.length > 8 ? names.sublist(names.length - 8) : names) ...[
                  'HEADER In-Reply-To "$id"',
                  'HEADER References "$id"',
                ],
              ];
              what = 'UNDELETED ${'OR ' * (terms.length - 1)}${terms.join(' ')}';
            }
            final open = await MailService._open(client, box.encodedPath);
            if (open.messagesExists == 0) return const <MailItem>[];
            final r = await imap.uidSearchMessages(searchCriteria: what, responseTimeout: const Duration(seconds: 30));
            final uids = (r.matchingSequence?.toList() ?? const <int>[]).toList()..sort();
            if (uids.isEmpty) return const <MailItem>[];
            final got = await imap.uidFetchMessages(
              MessageSequence.fromIds(uids.length > 50 ? uids.sublist(uids.length - 50) : uids, isUid: true),
              MailService._summary(client),
              responseTimeout: const Duration(seconds: 30),
            );
            return [
              for (final i in MailService._itemsOf(got, a, open, kindOf(boxes, box, gmail: gmail)))
                if (messageIdOf(i) case final id when id == null || known.add(id)) i,
            ];
          })
          .timeout(const Duration(seconds: 60));
    } catch (e) {
      debugPrint('Rest of the conversation: $e');
      return const [];
    }
  }

  /// Fetches a file that stayed on the server because the email is large. After this [part] holds it.
  Future<void> fetchFile(MailItem item, MimePart part) async {
    final remote = remoteOf(part);
    if (remote == null) return;
    try {
      await _mail._with(item.account, const Duration(minutes: 6), (client) async {
        await MailService._openFor(client, item);
        final r = await MailService._imap(client).uidFetchMessages(
          MailService._uids([item]),
          '(UID BODY.PEEK[${remote.id}])',
          responseTimeout: const Duration(minutes: 5),
        );
        final data = r.messages.map((m) => m.getPart(remote.id)?.mimeData).nonNulls.firstOrNull;
        if (data == null) {
          throw const MailProblem(
            MailProblemKind.unknown,
            'This file isn\'t there any more',
            'The email was moved or deleted somewhere else.',
          );
        }
        part.mimeData = data;
      });
    } catch (e) {
      if (e is String) rethrow;
      throw _mail._problem(e, item.account);
    }
  }

  static void _together(List<MailItem> items) {
    final first = items.first;
    if (items.any((i) => i.account.id != first.account.id || i.path != first.path || i.validity != first.validity)) {
      throw ArgumentError('Emails from more than one folder');
    }
  }

  /// The copy of [items] in the remembered inbox.
  Iterable<MailItem> _remembered(List<MailItem> items) {
    final uids = {for (final i in items) i.message.uid};
    return [
      for (final i in _mail._seen[items.first.account.id] ?? const <MailItem>[])
        if (i.path == items.first.path && i.validity == items.first.validity && uids.contains(i.message.uid)) i,
    ];
  }

  /// Marks [items], all of one folder, as read or not, or with a star or not. Doing it twice changes nothing more.
  Future<void> mark(List<MailItem> items, {bool? read, bool? starred}) async {
    if (items.isEmpty) return;
    _together(items);
    final a = items.first.account;
    try {
      await _mail._with(a, const Duration(seconds: 60), (client) async {
        await MailService._openFor(client, items.first);
        for (final (flag, on) in [(MessageFlags.seen, read), (MessageFlags.flagged, starred)]) {
          if (on == null) continue;
          await MailService._imap(
            client,
          ).uidStore(MailService._uids(items), [flag], action: on ? StoreAction.add : StoreAction.remove, silent: true);
        }
      });
    } catch (e) {
      if (e is String) rethrow;
      throw _mail._problem(e, a);
    }
    changes++;
    for (final i in {...items, ..._remembered(items)}) {
      if (read != null) i.message.isSeen = read;
      if (starred != null) i.message.isFlagged = starred;
    }
  }

  /// Moves [items], all of one folder, to the archive, the bin or back to the inbox. Nothing is ever removed for good. It is asked of the
  /// server once: when the connection drops halfway, the list has to be loaded again to know.
  Future<MailUndo> move(List<MailItem> items, MailFolder to) async {
    _together(items);
    assert(const {MailFolder.archive, MailFolder.bin, MailFolder.inbox}.contains(to));
    final a = items.first.account;
    final MailUndo undo;
    try {
      undo = await _mail._with(a, const Duration(seconds: 60), again: false, (client) async {
        final gmail = MailService._isGmail(client);
        final boxes = await _mail._foldersOf(client, a);
        final target = findFolder(boxes, to, gmail: gmail);
        if (target == null) {
          throw MailProblem(
            MailProblemKind.unknown,
            to == MailFolder.bin
                ? 'This mailbox has no bin'
                : to == MailFolder.archive
                ? 'This mailbox has no archive'
                : 'This mailbox has no inbox',
            to == MailFolder.bin
                ? 'Nothing was deleted. Make a folder called Trash where you manage this mailbox, and Ember uses it.'
                : gmail
                ? 'Gmail hides All Mail from Ember. Switch on "Show in IMAP" for it in Gmail\'s settings, under Labels.'
                : 'Make a folder called Archive where you manage this mailbox, and Ember uses it.',
          );
        }
        await MailService._openFor(client, items.first);
        if (target.encodedPath == items.first.path) {
          throw MailProblem(MailProblemKind.unknown, 'It is already there', 'This email is in ${target.name}.');
        }
        final uids = MailService._uids(items);
        // Deleting in Gmail takes an email out of every place at once, so remember which those were.
        final labels = <String>{};
        if (gmail && to == MailFolder.bin) {
          final r = await MailService._imap(client)
              .uidFetchMessages(uids, '(UID X-GM-LABELS)', responseTimeout: const Duration(seconds: 20));
          labels.addAll([for (final m in r.messages) ...?m.xGmLabels]);
        }
        // In Gmail everything stays in All Mail; to show in the inbox it only needs a copy there.
        final all = gmail ? findFolder(boxes, MailFolder.archive, gmail: true)?.encodedPath : null;
        final stays = to == MailFolder.inbox && all == items.first.path;
        final there = stays
            ? (await MailService._imap(client).uidCopy(uids, targetMailbox: target)).responseCodeCopyUid
            : await _shift(client, uids, target);
        return MailUndo._(
          a,
          items.first.path,
          target,
          there?.targetSequence.toList(),
          there?.uidValidity,
          [for (final i in items) ?messageIdOf(i)],
          labels,
          gmail: gmail,
          stays: stays,
        );
      });
    } catch (e) {
      // Perhaps the folder was renamed or removed.
      _mail._boxes.remove(a.id);
      if (e is String) rethrow;
      throw _mail._problem(e, a);
    }
    changes++;
    if (undo.stays) return undo;
    final gone = _remembered(items).toSet();
    _mail._seen[a.id]?.removeWhere(gone.contains);
    return undo;
  }

  /// Puts back what [move] took away.
  Future<void> undo(MailUndo u) async {
    try {
      await _mail._with(u._account, const Duration(seconds: 60), again: false, (client) async {
        final box = await MailService._open(client, u._to.encodedPath);
        final uids = [
          if (u._uids != null && u._uids.isNotEmpty && u._validity == box.uidValidity)
            ...u._uids
          else
            // The newest of that name: an older copy may have been there already.
            for (final id in u._names) ?(await MailService._byId(client, id)).lastOrNull,
        ];
        if (uids.isEmpty) {
          throw MailProblem(
            MailProblemKind.unknown,
            'Couldn\'t find it to put it back',
            'It should be in ${u._to.name}.',
          );
        }
        final sequence = MessageSequence.fromIds(uids, isUid: true);
        Mailbox at(String path) => Mailbox(encodedName: path, encodedPath: path, flags: [], pathSeparator: '/');
        final imap = MailService._imap(client);
        if (u.gmail && u._to.hasFlag(MailboxFlag.all)) {
          // In Gmail everything stays in All Mail. A copy to the inbox only shows it there again.
          await imap.uidCopy(sequence, targetMailbox: at(u._from));
          return;
        }
        // Deleted from a list of search results, it may have been in the inbox as well.
        final inbox = u._labels.any((l) => l.toLowerCase() == r'\inbox');
        final back = inbox ? 'INBOX' : u._from;
        final there = await _shift(client, sequence, at(back));
        final others = [
          for (final b in _mail._boxes[u._account.id] ?? const <Mailbox>[])
            if (b.encodedPath != back && (u._labels.contains(b.encodedPath) || u._labels.contains(b.path))) b,
        ];
        if (others.isEmpty || there == null || uids.length != 1) return;
        try {
          await MailService._open(client, back);
          for (final b in others) {
            await imap.uidCopy(there.targetSequence, targetMailbox: b);
          }
        } catch (e) {
          // It is back; only a label is missing.
          debugPrint('Labels: $e');
        }
      });
    } catch (e) {
      if (e is String) rethrow;
      throw _mail._problem(e, u._account);
    }
    changes++;
  }

  /// Moves emails out of the open folder. A server that can't move gets a copy first, and only then is the old one
  /// marked as deleted. It is removed by number or not at all: a plain "remove what is marked" would also take what
  /// other mail apps had marked.
  static Future<UidResponseCode?> _shift(MailClient client, MessageSequence uids, Mailbox to) async {
    final imap = MailService._imap(client);
    if (imap.serverInfo.supportsMove) return (await imap.uidMove(uids, targetMailbox: to)).responseCodeCopyUid;
    final copied = (await imap.uidCopy(uids, targetMailbox: to)).responseCodeCopyUid;
    await imap.uidStore(uids, [MessageFlags.deleted], action: StoreAction.add, silent: true);
    if (imap.serverInfo.supportsUidPlus) await imap.uidExpunge(uids);
    return copied;
  }
}

bool isAscii(String s) => s.codeUnits.every((c) => c >= 32 && c < 127);

/// The question to the server for [asked]. Nothing typed can end the text it is in: quotes and backslashes are escaped,
/// and other alphabets go as a counted number of bytes.
@visibleForTesting
String searchFor(String asked, {bool gmail = false, bool utf8Already = false}) {
  String text(String s) =>
      isAscii(s) ? '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"' : '{${utf8.encode(s).length}}\n$s';
  final charset = isAscii(asked) || utf8Already ? '' : 'CHARSET UTF-8 ';
  if (gmail) return '${charset}X-GM-RAW ${text(asked)}';
  final words = [for (final m in RegExp(r'"([^"]+)"|[^\s"]+').allMatches(asked)) (m[1] ?? m[0]!).trim()]
      .where((w) => w.isNotEmpty)
      .take(8);
  return '${charset}UNDELETED${words.map((w) => ' TEXT ${text(w)}').join()}';
}
