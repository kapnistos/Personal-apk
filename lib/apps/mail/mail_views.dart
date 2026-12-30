part of 'mail_page.dart';

/// What [f] is called for [accounts]: Gmail has no archive, only All Mail.
String _label(MailFolder f, List<MailboxAccount> accounts) =>
    f == MailFolder.archive && accounts.isNotEmpty && accounts.every((a) => a.provider == 'gmail')
    ? 'All mail'
    : f.label;

/// What a person can do with emails.
enum _Act {
  archive('Archive', Icons.archive_outlined),
  delete('Delete', Icons.delete_outline_rounded),
  inbox('Move to inbox', Icons.move_to_inbox_outlined),
  read('Mark as read', Icons.mark_email_read_outlined),
  unread('Mark as unread', Icons.mark_email_unread_outlined),
  star('Add star', Icons.star_outline_rounded),
  unstar('Remove star', Icons.star_rounded);

  const _Act(this.label, this.icon);
  final String label;
  final IconData icon;

  /// What makes sense for [items], which are all in one folder.
  static List<_Act> of(List<MailItem> items) {
    final folder = items.first.folder;
    return [
      if (folder == MailFolder.inbox) archive,
      if (const {MailFolder.archive, MailFolder.spam, MailFolder.bin}.contains(folder)) inbox,
      if (folder != MailFolder.bin) delete,
      if (items.any((i) => i.unread)) read else unread,
      if (items.any((i) => i.starred)) unstar else star,
    ];
  }
}

/// Doing something with emails from a list, with a way back.
mixin _Acts<T extends StatefulWidget> on State<T> {
  final _gone = <String>{};

  /// Emails something is being done with, on any page.
  static final _busy = <String>{};

  /// Loads the list again.
  void reload();

  String keyOf(MailItem i) => '${i.account.id}|${i.path}|${i.validity}|${i.message.uid}';

  /// Moved away just now. A list that was asked for before that may still hold it.
  bool isGone(MailItem i) => _gone.contains(keyOf(i));

  Future<void> askFor(List<MailItem> items) async {
    final act = await showSheet<_Act>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final a in _Act.of(items))
                ListTile(leading: Icon(a.icon), title: Text(a.label), onTap: () => Navigator.pop(context, a)),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (act != null && mounted) await apply(act, items);
  }

  Future<void> openThread(MailThread thread, Set<String> own) async {
    final done = await Navigator.of(context).push(
      MaterialPageRoute<(_Act, List<MailItem>)>(
        builder: (_) => _ThreadPage(items: thread.items, own: own),
      ),
    );
    if (!mounted) return;
    // An opened email is read now, so its row stops being bold.
    setState(() {});
    if (done case (final act, final items)) await apply(act, items);
  }

  Future<void> apply(_Act act, List<MailItem> items) async {
    final keys = items.map(keyOf).toSet();
    // A second tap before the first is done would fail, and take away the Undo of the first.
    if (keys.any(_busy.contains)) return;
    _busy.addAll(keys);
    try {
      await _apply(act, items, keys);
    } finally {
      _busy.removeAll(keys);
    }
  }

  Future<void> _apply(_Act act, List<MailItem> items, Set<String> keys) async {
    final messenger = ScaffoldMessenger.of(context);
    final box = MailBox.instance;
    void again() {
      if (mounted) reload();
    }

    void say(String text, Future<void> Function() back, {bool moved = false}) => messenger.showOnly(
      SnackBar(
        persist: false,
        duration: const Duration(seconds: 7),
        content: Text(text),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            try {
              await back();
              // A server may give them the same numbers again.
              if (moved && mounted) setState(() => _gone.removeAll(keys));
            } catch (e) {
              messenger.showOnly(SnackBar(persist: false, content: Text('Not undone: $e')));
            }
            mounted ? again() : box.undoneLate.value++;
          },
        ),
      ),
    );

    final to = switch (act) {
      _Act.archive => MailFolder.archive,
      _Act.delete => MailFolder.bin,
      _Act.inbox => MailFolder.inbox,
      _ => null,
    };
    try {
      if (to != null) {
        // Off the list at once; it comes back when the server says no.
        if (to != MailFolder.inbox) setState(() => _gone.addAll(keys));
        final MailUndo undo;
        try {
          undo = await box.move(items, to);
        } catch (_) {
          _gone.removeAll(keys);
          if (mounted) setState(() {});
          rethrow;
        }
        if (!undo.stays) _gone.addAll(keys);
        if (mounted) setState(() {});
        final many = undo.count == 1 ? '' : ' ${undo.count} emails';
        say(
          switch (to) {
            MailFolder.archive => 'Archived$many',
            MailFolder.bin => many.isEmpty ? 'Moved to the bin' : 'Moved$many to the bin',
            _ => many.isEmpty ? 'Moved to the inbox' : 'Moved$many to the inbox',
          },
          () => box.undo(undo),
          moved: true,
        );
        return;
      }
      final star = act == _Act.star || act == _Act.unstar;
      final on = act == _Act.star || act == _Act.read;
      // Only what changes, so Undo doesn't touch the others. One unread email or star is enough for the whole.
      final changed = act == _Act.star || act == _Act.unread
          ? [items.last]
          : items.where((i) => star ? i.starred : i.unread).toList();
      Future<void> set(bool v) => box.mark(changed, read: star ? null : v, starred: star ? v : null);
      await set(on);
      if (mounted) setState(() {});
      say(switch (act) {
        _Act.star => 'Star added',
        _Act.unstar => 'Star removed',
        _Act.read => 'Marked as read',
        _ => 'Marked as unread',
      }, () => set(!on));
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text(e is MailMaybeMoved ? '$e' : 'Not done: $e')));
      again();
    }
  }
}

/// Why a mailbox could not be read, with what helps.
class _Trouble extends StatelessWidget {
  const _Trouble({required this.error, required this.what, required this.again, this.loadedAt});
  final MailError error;
  final VoidCallback again;

  /// What could not be updated, and when what is on screen of it was loaded, if it ever was.
  final String what;
  final DateTime? loadedAt;

  @override
  Widget build(BuildContext context) {
    if (error.passing && loadedAt != null) {
      return StaleBanner(
        what: what,
        error: error.title,
        loadedAt: loadedAt,
        onRetry: again,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      );
    }
    final p = Palette.of(context);
    return ContentWidth(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.line),
          ),
          child: Row(
            children: [
              Icon(Icons.error_outline_rounded, color: p.danger, size: 20),
              const SizedBox(width: 10),
              Expanded(child: Text('${error.account.email}: ${error.message}')),
              TextButton(
                onPressed: () => error.passing ? again() : openAccountSetup(context, existing: error.account),
                child: Text(error.passing ? 'Try again' : 'Fix'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MailRow extends StatelessWidget {
  const _MailRow({
    super.key,
    required this.thread,
    required this.folder,
    required this.showAccount,
    required this.onTap,
    required this.onMore,
    this.where,
  });

  final MailThread thread;

  /// The folder on screen, or null for a list from several.
  final MailFolder? folder;
  final bool showAccount;
  final VoidCallback onTap, onMore;

  /// The folder it was found in, when that is worth saying.
  final String? where;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final item = thread.latest;
    final unread = thread.unread;
    final mine = (folder ?? item.folder)?.mine ?? false;
    final who = mine ? (item.receivers.isEmpty ? 'No receiver' : 'To ${item.receivers}') : thread.people;
    final letter = mine && item.receivers.isNotEmpty ? item.receivers : item.sender;
    final count = thread.items.length;
    final small = TextStyle(fontSize: 13, color: p.muted);
    return Press(
      child: InkWell(
        onTap: onTap,
        onLongPress: onMore,
        onSecondaryTap: onMore,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: Color(item.account.color),
                child: Text(
                  letter.characters.first.toUpperCase(),
                  style: TextStyle(color: textOn(Color(item.account.color)), fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            who,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: unread ? FontWeight.w700 : FontWeight.w500),
                          ),
                        ),
                        if (count > 1)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: Text('$count', semanticsLabel: '$count emails', style: small),
                          ),
                        const Spacer(),
                        const SizedBox(width: 8),
                        Text(
                          _time(item.date),
                          style: TextStyle(
                            fontSize: 13,
                            color: unread ? p.accent : p.muted,
                            fontWeight: unread ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            thread.subject,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: unread ? p.ink : p.muted,
                              fontWeight: unread ? FontWeight.w600 : FontWeight.w400,
                            ),
                          ),
                        ),
                        if (where != null)
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 110),
                              child: Text(where!, maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
                            ),
                          ),
                        if (thread.starred)
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: Icon(Icons.star_rounded, size: 16, color: p.accent, semanticLabel: 'Starred'),
                          ),
                        if (showAccount)
                          Container(
                            width: 8,
                            height: 8,
                            margin: const EdgeInsets.only(left: 8),
                            decoration: BoxDecoration(color: Color(item.account.color), shape: BoxShape.circle),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Looks through the mailboxes on their servers.
class _SearchPage extends StatefulWidget {
  const _SearchPage({required this.accounts});
  final List<MailboxAccount> accounts;

  @override
  State<_SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<_SearchPage> with _Acts {
  final _words = TextEditingController();
  static const _page = 40;
  int _count = _page;

  /// What the list on screen answers.
  String _asked = '';
  MailList? _found;
  bool _looking = false;
  int _load = 0;

  @override
  void dispose() {
    _words.dispose();
    super.dispose();
  }

  @override
  void reload() => _search(_asked);

  Future<void> _search(String words) async {
    final asked = words.trim();
    if (asked.isEmpty) return;
    final load = ++_load;
    setState(() {
      if (asked != _asked) {
        _found = null;
        _count = _page;
      }
      _asked = asked;
      _looking = true;
    });
    final got = await MailBox.instance.search(widget.accounts, asked, count: _count);
    if (!mounted || load != _load) return;
    setState(() {
      // What was found before stays when a mailbox can't be reached now.
      final failed = {for (final e in got.errors) e.account.id};
      final kept = [
        for (final i in _found?.items ?? const <MailItem>[])
          if (failed.contains(i.account.id)) i,
      ];
      _found = kept.isEmpty
          ? got
          : MailList(
              [...got.items, ...kept]..sort((a, b) => b.date.compareTo(a.date)),
              errors: got.errors,
              older: {...got.older, ..._found!.older.intersection(failed)},
              cut: got.cut,
            );
      _looking = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final found = _found;
    final items = [
      for (final i in found?.items ?? const <MailItem>[])
        if (!isGone(i)) i,
    ];
    return Scaffold(
      appBar: HubBar(
        title: TextField(
          controller: _words,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Search mail',
            filled: false,
            border: InputBorder.none,
            focusedBorder: InputBorder.none,
            hintStyle: TextStyle(color: p.muted),
          ),
          onSubmitted: _search,
        ),
        actions: [
          IconButton(tooltip: 'Search', icon: const Icon(Icons.search_rounded), onPressed: () => _search(_words.text)),
          const SizedBox(width: 4),
        ],
      ),
      body: ListView(
        primary: true,
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          if (_looking && found != null) const LinearProgressIndicator(minHeight: 2),
          if (_looking && found == null) const Skeleton(lines: 5, padding: EdgeInsets.fromLTRB(16, 8, 16, 8)),
          if (found == null && !_looking)
            const Padding(
              padding: EdgeInsets.only(top: 80),
              child: EmptyState(
                icon: Icons.search_rounded,
                title: 'Search all your mail',
                message: 'A name, an address, or words from the email',
              ),
            ),
          if (found != null) ...[
            for (final e in found.errors) _Trouble(error: e, what: 'the results', again: reload),
            if (items.isEmpty && found.errors.isEmpty && !_looking)
              Padding(
                padding: const EdgeInsets.only(top: 80),
                child: EmptyState(
                  icon: Icons.search_off_rounded,
                  title: 'Nothing found',
                  message: 'No email with "$_asked"',
                ),
              ),
            for (final i in items)
              ContentWidth(
                child: _MailRow(
                  key: ValueKey(keyOf(i)),
                  thread: MailThread([i]),
                  folder: null,
                  showAccount: widget.accounts.length > 1,
                  // In Gmail everything is found in All Mail, which says nothing.
                  where: i.message.xGmMsgid != null || i.folder == MailFolder.inbox ? null : i.folder?.label ?? i.place,
                  onTap: () => openThread(MailThread([i]), {for (final a in widget.accounts) a.email}),
                  onMore: () => askFor([i]),
                ),
              ),
            if (found.cut)
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'Not every folder could be searched. The mailbox may be slow or have very many of them.',
                    style: TextStyle(color: p.muted),
                  ),
                ),
              ),
            if (found.older.isNotEmpty)
              Center(
                child: TextButton(
                  onPressed: _looking
                      ? null
                      : () {
                          _count += _page;
                          _search(_asked);
                        },
                  child: Text(_looking ? 'Loading…' : 'Show older'),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// One email of a conversation, as far as it was opened.
class _Letter {
  _Letter(this.item, {required this.open});
  final MailItem item;
  bool open;
  bool asked = false;
  MimeMessage? full;
  List<MailSpan> spans = const [];
  List<MailAttachment> files = const [];
  String? error;
}

/// An email, or a conversation with each email under the one it answers. Pops with what should happen to it.
class _ThreadPage extends StatefulWidget {
  const _ThreadPage({required this.items, required this.own});

  /// Oldest first, all of the folder this was opened from.
  final List<MailItem> items;

  /// The addresses of all accounts here.
  final Set<String> own;

  @override
  State<_ThreadPage> createState() => _ThreadPageState();
}

class _ThreadPageState extends State<_ThreadPage> {
  late final List<_Letter> _letters;

  @override
  void initState() {
    super.initState();
    // The newest one is open, and so is what was not read yet, up to five.
    var open = 0;
    bool opens(MailItem i) {
      if (open > 0 && (!i.unread || open >= 5)) return false;
      open++;
      return true;
    }

    _letters = [for (final i in widget.items.reversed) _Letter(i, open: opens(i))].reversed.toList();
    for (final l in _letters.reversed) {
      if (l.open) _load(l);
    }
    _addRest();
  }

  /// My own answers are in another folder. They join quietly once they are found.
  Future<void> _addRest() async {
    final items = widget.items;
    final one = items.length == 1 ? items.first : null;
    if (items.first.folder == MailFolder.drafts || items.first.folder == MailFolder.bin) return;
    if (one != null && !one.message.isAnswered && one.message.getHeaderValue('in-reply-to') == null) return;
    final more = await MailBox.instance.rest(items);
    if (!mounted || more.isEmpty) return;
    setState(() {
      _letters
        ..addAll([for (final i in more) _Letter(i, open: false)])
        ..sort((a, b) => a.item.date.compareTo(b.item.date));
    });
  }

  Future<void> _load(_Letter l) async {
    if (l.asked) return;
    l.asked = true;
    try {
      final m = await MailService.instance.open(l.item);
      final spans = await readMessage(m);
      if (!mounted) return;
      setState(() {
        l
          ..full = m
          ..spans = spans
          ..files = attachmentsOf(m);
      });
    } catch (e) {
      l.asked = false;
      if (mounted) setState(() => l.error = '$e');
    }
  }

  void _retry(_Letter l) {
    setState(() => l.error = null);
    _load(l);
  }

  void _toggle(_Letter l) {
    setState(() => l.open = !l.open);
    if (l.open && l.error == null) _load(l);
  }

  void _reply(_Letter l, {bool all = false}) => openCompose(
    context,
    [l.item.account],
    replyTo: l.full,
    all: all,
    own: widget.own,
    onSent: () => MailBox.instance.answered(l.item),
  );

  void _askClaude(_Letter l) {
    final text = l.spans.map((s) => s.text).join();
    handOver(
      context,
      'mail',
      'this email',
      'Summarise this email and suggest a short reply.\n\nFrom: ${l.item.sender}\nSubject: ${l.item.subject}\n\n'
          '${text.length > 3000 ? '${text.substring(0, 3000)}…' : text}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final draft = items.first.folder == MailFolder.drafts;
    // What the buttons at the top are about: the newest email that is open.
    final now = _letters.where((l) => l.open && l.full != null).lastOrNull;
    final acts = _Act.of(items);
    final direct = [
      for (final a in const [_Act.archive, _Act.inbox, _Act.delete])
        if (acts.contains(a)) a,
    ];
    void leave(_Act a) => Navigator.pop(context, (a, items));
    return Scaffold(
      appBar: HubBar(
        actions: [
          for (final a in direct) IconButton(tooltip: a.label, icon: Icon(a.icon), onPressed: () => leave(a)),
          if (now != null && !draft)
            IconButton(tooltip: 'Reply', icon: const Icon(Icons.reply_rounded), onPressed: () => _reply(now)),
          PopupMenuButton<VoidCallback>(
            tooltip: 'More',
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (f) => f(),
            itemBuilder: (_) => [
              if (now != null && !draft && hasOthers(now.full!, now.item.account.email, own: widget.own))
                PopupMenuItem(value: () => _reply(now, all: true), child: const Text('Reply to all')),
              for (final a in acts)
                // Opening it made it read, so only the way back is of use here.
                if (!direct.contains(a) && a != _Act.read && a != _Act.unread)
                  PopupMenuItem(value: () => leave(a), child: Text(a.label)),
              PopupMenuItem(value: () => leave(_Act.unread), child: Text(_Act.unread.label)),
              if (now != null) PopupMenuItem(value: () => _askClaude(now), child: const Text('Ask Claude about this')),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ContentWidth(
        child: ListView(
          primary: true,
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
          children: [
            SelectableText(_letters.first.item.subject, style: Theme.of(context).textTheme.headlineSmall),
            if (draft)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'An unfinished email in your mailbox. Finish it in the app you started it in.',
                  style: TextStyle(color: Palette.of(context).muted),
                ),
              ),
            const SizedBox(height: 14),
            for (final (i, l) in _letters.indexed) ...[
              if (i > 0) Divider(height: 25, color: Palette.of(context).line),
              ..._letter(l),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _letter(_Letter l) {
    final p = Palette.of(context);
    final item = l.item;
    final many = _letters.length > 1;
    final from = item.message.from?.firstOrNull;
    final to = item.receivers.isEmpty ? item.account.email : item.receivers;
    final head = Row(
      children: [
        CircleAvatar(
          radius: 18,
          backgroundColor: Color(item.account.color),
          child: Text(
            item.sender.characters.first.toUpperCase(),
            style: TextStyle(color: textOn(Color(item.account.color)), fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.sender, style: TextStyle(fontWeight: item.unread ? FontWeight.w700 : FontWeight.w600)),
              if (l.open)
                Text(
                  '${from?.email ?? ''} · to $to',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.muted, fontSize: 13.5),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Text(DateFormat('d MMM, HH:mm').format(item.date), style: TextStyle(color: p.muted, fontSize: 13.5)),
        if (many) Icon(l.open ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: p.muted, size: 20),
      ],
    );
    return [
      if (many)
        Semantics(
          button: true,
          expanded: l.open,
          child: InkWell(
            key: ValueKey('email ${item.path} ${item.message.uid}'),
            onTap: () => _toggle(l),
            child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 48), child: head),
          ),
        )
      else
        head,
      if (l.open) ...[
        SizedBox(height: many ? 12 : 20),
        if (l.error != null) ...[
          Text(l.error!, style: TextStyle(color: p.danger)),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(onPressed: () => _retry(l), child: const Text('Try again')),
          ),
        ],
        if (l.full == null && l.error == null) const Skeleton(lines: 4, leading: false, padding: EdgeInsets.zero),
        if (l.files.isNotEmpty)
          MailAttachments(
            files: l.files,
            subject: item.subject,
            fetch: (part) => MailBox.instance.fetchFile(item, part),
          ),
        if (l.full != null)
          MailBody(
            spans: l.spans.isEmpty ? const [MailSpan('(no text)')] : l.spans,
            onWriteTo: (address) => openCompose(context, [item.account], to: address),
          ),
        // In a conversation it has to be clear which one is answered.
        if (many && l.full != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Wrap(
              spacing: 8,
              children: [
                OutlinedButton(onPressed: () => _reply(l), child: const Text('Reply')),
                if (hasOthers(l.full!, item.account.email, own: widget.own))
                  OutlinedButton(onPressed: () => _reply(l, all: true), child: const Text('Reply to all')),
              ],
            ),
          ),
      ],
    ];
  }
}
