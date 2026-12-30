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
    required this.count,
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

  /// The folders Gmail also showed emails in, by the name of the email.
  final Map<String, Set<String>> _labels;

  /// How many were moved. Those that somebody moved or deleted before are not among them.
  final int count;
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

  /// Goes up when something was undone after the page it was done on had closed: the page that is open now loads again.
  final undoneLate = ValueNotifier<int>(0);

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
            // It may be made in the meantime.
            _mail._boxes.remove(a.id);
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
    // Without a single word the question would be about every email there is.
    if (asked.replaceAll(RegExp(r'[\s"]'), '').isEmpty) return const MailList([]);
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
    // Emails can be in more than one folder, such as the labels of Proton. The first place is the likeliest one.
    final names = <String>{};
    items.retainWhere((i) => names.add(messageIdOf(i) ?? '${i.path} ${i.message.uid}'));
    if (refusal != null) cut = true;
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
                // Gmail counts an answer that is still being written.
                if (!i.message.hasFlag(MessageFlags.draft))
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

  /// Those of [uids] that are still in the open folder.
  static Future<Set<int>> _left(MailClient client, List<int> uids) async {
    final r = await MailService._imap(client).uidFetchMessages(
      MessageSequence.fromIds(uids, isUid: true),
      '(UID FLAGS)',
      responseTimeout: const Duration(seconds: 20),
    );
    return {
      for (final m in r.messages)
        if (!m.isDeleted && uids.contains(m.uid)) m.uid!,
    };
  }

  /// Those of [items] that are still in the open folder. A server says "done" about a number that is gone, too.
  static Future<List<MailItem>> _present(MailClient client, List<MailItem> items) async {
    final there = await _left(client, [for (final i in items) i.message.uid!]);
    final left = [
      for (final i in items)
        if (there.contains(i.message.uid)) i,
    ];
    if (left.isNotEmpty) return left;
    throw const MailProblem(
      MailProblemKind.unknown,
      'This email isn\'t there any more',
      'It was moved or deleted somewhere else.',
    );
  }

  /// Notes on the server that [item] was answered, as every mail app does. The answer is out, so nobody has to hear
  /// about it when this fails.
  Future<void> answered(MailItem item) async {
    try {
      await mark([item], answered: true);
    } catch (e) {
      debugPrint('Mark as answered: $e');
    }
  }

  /// Marks [items], all of one folder, as read or not, or with a star or not. Doing it twice changes nothing more.
  Future<void> mark(List<MailItem> items, {bool? read, bool? starred, bool? answered}) async {
    if (items.isEmpty) return;
    _together(items);
    final a = items.first.account;
    try {
      await _mail._with(a, const Duration(seconds: 60), (client) async {
        await MailService._openFor(client, items.first);
        final there = await _present(client, items);
        for (final (flag, on) in [
          (MessageFlags.seen, read),
          (MessageFlags.flagged, starred),
          (MessageFlags.answered, answered),
        ]) {
          if (on == null) continue;
          await MailService._imap(
            client,
          ).uidStore(MailService._uids(there), [flag], action: on ? StoreAction.add : StoreAction.remove, silent: true);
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
      if (answered != null) i.message.isAnswered = answered;
    }
  }

  /// Moves [items], all of one folder, to the archive, the bin or back to the inbox. Nothing is ever removed for good.
  /// It is asked of the server once: when the connection drops halfway, the list has to be loaded again to know, and
  /// this throws [MailMaybeMoved].
  Future<MailUndo> move(List<MailItem> items, MailFolder to) async {
    _together(items);
    assert(const {MailFolder.archive, MailFolder.bin, MailFolder.inbox}.contains(to));
    final a = items.first.account;
    final MailUndo undo;
    // The name of the new folder, from when the server was asked.
    String? asked;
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
        final there = await _present(client, items);
        final uids = MailService._uids(there);
        // Deleting in Gmail takes an email out of every place at once, so remember which those were.
        final labels = <String, Set<String>>{};
        if (gmail && to == MailFolder.bin) {
          final r = await MailService._imap(client)
              .uidFetchMessages(uids, '(UID X-GM-LABELS)', responseTimeout: const Duration(seconds: 20));
          for (final m in r.messages) {
            final name = there.where((i) => i.message.uid == m.uid).map(messageIdOf).firstOrNull;
            if (name != null) labels[name] = {...?m.xGmLabels};
          }
        }
        // In Gmail everything stays in All Mail; to show in the inbox it only needs a copy there.
        final all = gmail ? findFolder(boxes, MailFolder.archive, gmail: true)?.encodedPath : null;
        final stays = to == MailFolder.inbox && all == items.first.path;
        asked = target.name;
        final code = stays
            ? (await MailService._imap(client).uidCopy(uids, targetMailbox: target)).responseCodeCopyUid
            : await _shift(client, uids, target);
        return MailUndo._(
          a,
          items.first.path,
          target,
          code?.targetSequence.toList(),
          code?.uidValidity,
          [for (final i in there) ?messageIdOf(i)],
          labels,
          count: there.length,
          gmail: gmail,
          stays: stays,
        );
      });
    } catch (e) {
      // Perhaps the folder was renamed or removed.
      _mail._boxes.remove(a.id);
      if (e is String) rethrow;
      final p = _mail._problem(e, a);
      throw asked != null && p.passing ? MailMaybeMoved(asked!) : p;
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
        final uids = {
          if (u._uids?.length == u.count && u._validity == box.uidValidity)
            ...await _left(client, u._uids!)
          else
            // The newest of that name: an older copy may have been there already.
            for (final id in u._names) ?(await MailService._byId(client, id)).lastOrNull,
        }.toList();
        if (uids.isEmpty) {
          throw MailProblem(
            MailProblemKind.unknown,
            'Couldn\'t find it to put it back',
            'It was not found in ${u._to.name}.',
          );
        }
        final sequence = MessageSequence.fromIds(uids, isUid: true);
        if (u.gmail && u._to.hasFlag(MailboxFlag.all)) {
          // In Gmail everything stays in All Mail. A copy to the inbox only shows it there again.
          await MailService._imap(client).uidCopy(sequence, targetMailbox: _at(u._from));
        } else {
          // Deleted from a list of search results, it may have been in the inbox as well.
          bool shown(Set<String>? l) => l?.any(_isInbox) ?? false;
          final back = u._names.isNotEmpty && u._names.every((n) => shown(u._labels[n])) ? 'INBOX' : u._from;
          await _shift(client, sequence, _at(back));
          try {
            await _label(client, u, back);
          } catch (e) {
            // It is back; only a label is missing.
            debugPrint('Labels: $e');
          }
        }
        if (uids.length < u.count) {
          throw MailProblem(
            MailProblemKind.unknown,
            'Only ${uids.length} of ${u.count} emails could be put back',
            'The others were not found in ${u._to.name}.',
          );
        }
      });
    } catch (e) {
      if (e is String) rethrow;
      throw _mail._problem(e, u._account);
    }
    changes++;
  }

  static bool _isInbox(String label) => label.toLowerCase() == r'\inbox';

  static Mailbox _at(String path) => Mailbox(encodedName: path, encodedPath: path, flags: [], pathSeparator: '/');

  /// Shows the emails that came [back] under the labels they had in Gmail.
  Future<void> _label(MailClient client, MailUndo u, String back) async {
    if (u._labels.values.every((l) => l.isEmpty)) return;
    final boxes = await _mail._foldersOf(client, u._account);
    await MailService._open(client, back);
    for (final MapEntry(key: name, value: labels) in u._labels.entries) {
      final places = {
        for (final b in boxes)
          if (labels.contains(b.encodedPath) || labels.contains(b.path)) b.encodedPath,
        if (labels.any(_isInbox)) 'INBOX',
      }..remove(back);
      if (places.isEmpty) continue;
      final uid = (await MailService._byId(client, name)).lastOrNull;
      if (uid == null) continue;
      for (final p in places) {
        await MailService._imap(client).uidCopy(MessageSequence.fromId(uid, isUid: true), targetMailbox: _at(p));
      }
    }
  }

  /// Moves emails out of the open folder. A server that can't move gets a copy first, and only then is the old one
  /// marked as deleted. It is removed by number or not at all: a plain "remove what is marked" would also take what
  /// other mail apps had marked.
  static Future<UidResponseCode?> _shift(MailClient client, MessageSequence uids, Mailbox to) async {
    final imap = MailService._imap(client);
    if (imap.serverInfo.supportsMove) return (await imap.uidMove(uids, targetMailbox: to)).responseCodeCopyUid;
    final copied = (await imap.uidCopy(uids, targetMailbox: to)).responseCodeCopyUid;
    await imap.uidStore(uids, [MessageFlags.deleted], action: StoreAction.add, silent: true);
    if (imap.serverInfo.supportsUidPlus) {
      try {
        await imap.uidExpunge(uids);
      } catch (e) {
        // Copied and marked, so it has moved; as on a server that can't remove by number.
        debugPrint('Remove the old one: $e');
      }
    }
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
