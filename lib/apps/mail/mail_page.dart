import 'dart:convert';

import 'package:enough_mail/enough_mail.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../shell/shell.dart' show aboveBar;

import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/drafts.dart';
import '../../core/format.dart';
import '../../core/load_banner.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../ai/ai_access_page.dart';
import 'account_setup.dart';
import 'mail_attachments.dart';
import 'mail_body.dart';
import 'mail_core.dart';
import 'mail_threads.dart';

import 'package:hub/core/snack.dart';

export 'account_setup.dart' show MailAccountsPage, openAccountSetup;

part 'mail_views.dart';

class MailPage extends StatefulWidget {
  const MailPage({super.key});

  @override
  State<MailPage> createState() => _MailPageState();
}

class _MailPageState extends State<MailPage> with WidgetsBindingObserver, _Acts {
  List<MailItem>? _items;
  List<MailError> _errors = [];
  List<MailboxAccount> _accounts = [];
  int? _accountFilter;
  bool _loading = false;

  /// How many emails to show of each inbox; "Show older" adds a page.
  static const _page = 30;
  int _count = _page;

  /// The accounts that have more behind what is on screen.
  Set<int> _older = const {};

  MailFolder _folder = MailFolder.inbox;

  /// No account has the folder that was chosen.
  bool _missing = false;

  /// When the list was last loaded.
  DateTime _loaded = DateTime.fromMillisecondsSinceEpoch(0);

  /// When each account last loaded in this folder.
  final _at = <int, DateTime>{};

  DateTime? _loadedAt(int account) =>
      _folder == MailFolder.inbox ? MailService.instance.loadedAt(account) : _at[account];

  /// Counts the loads, so an answer that comes in after a newer question is not shown.
  int _load = 0;

  // Kept so a redraw doesn't start a new database query.
  late final _accountsStream = context.db.watchMailAccounts();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    MailService.instance.signIns.addListener(_signedIn);
    MailBox.instance.undoneLate.addListener(reload);
    _hold();
  }

  /// Whether Mail is a tab at the bottom that is not on screen, and whether Ember is not on screen at all. Connections
  /// are only for who is looking.
  bool _hidden = false, _away = false, _holding = false;
  ValueListenable<TickerModeData> _seen = ValueNotifier(TickerModeData.fallback);
  ModalRoute<Object?>? _route;

  void _hold() {
    final on = !_hidden && !_away;
    if (on == _holding) return;
    _holding = on;
    on ? MailService.instance.pageOpened() : MailService.instance.pageClosed();
  }

  void _looked() {
    // A page on top of this one, such as an opened email, is still Mail.
    _hidden = !_seen.value.enabled && (_route?.isCurrent ?? true);
    _hold();
    if (!_hidden) WidgetsBinding.instance.addPostFrameCallback((_) => _refreshOld());
  }

  /// Back after a while: what is on screen is old by now.
  void _refreshOld() {
    if (!mounted || _hidden || _away || _loading) return;
    if (DateTime.now().difference(_loaded) > const Duration(minutes: 2)) _refresh(_accounts);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    final seen = TickerMode.getValuesNotifier(context);
    if (seen == _seen) return;
    _seen.removeListener(_looked);
    _seen = seen..addListener(_looked);
    _hidden = !seen.value.enabled && (_route?.isCurrent ?? true);
    _hold();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _seen.removeListener(_looked);
    MailService.instance.signIns.removeListener(_signedIn);
    MailBox.instance.undoneLate.removeListener(reload);
    _away = true;
    _hold();
    super.dispose();
  }

  void _signedIn() => _refresh(_accounts);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Inactive is only a call or the notifications in front of it.
    if (state == AppLifecycleState.inactive) return;
    _away = state != AppLifecycleState.resumed;
    _hold();
    _refreshOld();
  }

  @override
  void reload() => _refresh(_accounts);

  void _go(MailFolder folder) {
    if (folder == _folder) return;
    setState(() {
      _folder = folder;
      _items = null;
      _errors = [];
      _older = const {};
      _missing = false;
      _count = _page;
      _at.clear();
    });
    _refresh(_accounts);
  }

  Future<void> _refresh(List<MailboxAccount> accounts) async {
    if (!mounted) return;
    final load = ++_load;
    if (accounts.isEmpty) return;
    setState(() {
      // What was there last time shows at once, while the new list loads.
      if (_folder == MailFolder.inbox) _items ??= MailService.instance.remembered(accounts);
      _loading = true;
    });
    final got = await MailBox.instance.load(accounts, _folder, count: _count);
    if (!mounted || load != _load) return;
    setState(() {
      // What could not be loaded again stays on screen; the line above says why it may be old.
      final failed = {for (final e in got.errors) e.account.id};
      _items = _folder == MailFolder.inbox
          ? got.items
          : ([
              ...got.items,
              for (final i in _items ?? const <MailItem>[])
                if (failed.contains(i.account.id) && accounts.any((a) => a.id == i.account.id)) i,
            ]..sort((a, b) => b.date.compareTo(a.date)));
      for (final a in accounts) {
        if (!failed.contains(a.id)) _at[a.id] = DateTime.now();
      }
      _older = {...got.older, ..._older.intersection(failed)};
      _errors = got.errors;
      _missing = got.missing;
      _loading = false;
      if (got.errors.isEmpty) _loaded = DateTime.now();
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<MailboxAccount>>(
      stream: _accountsStream,
      builder: (context, snap) {
        final accounts = snap.data;
        if (accounts != null && !_sameAccounts(accounts)) {
          _accounts = accounts;
          // What came from an account that was removed, or now leads to another mailbox, goes with it.
          bool known(MailboxAccount a) =>
              accounts.any((b) => b.id == a.id && b.email == a.email && b.imapHost == a.imapHost);
          final left = [
            for (final i in _items ?? const <MailItem>[])
              if (known(i.account)) i,
          ];
          _items = left.isEmpty ? null : left;
          _errors = [
            for (final e in _errors)
              if (known(e.account)) e,
          ];
          _older = _older.intersection({for (final a in accounts) a.id});
          // The one that was chosen may be gone, and with it the way to choose another.
          if (!accounts.any((a) => a.id == _accountFilter)) _accountFilter = null;
          WidgetsBinding.instance.addPostFrameCallback((_) => _refresh(accounts));
        }
        final items = (_items ?? const <MailItem>[])
            .where((i) => _accountFilter == null || i.account.id == _accountFilter)
            .where((i) => !isGone(i))
            .toList();
        // Unfinished emails are each on their own, whatever they answer.
        final threads = _folder == MailFolder.drafts
            ? [
                for (final i in items) MailThread([i]),
              ]
            : threadsOf(items);
        final older = _accountFilter == null ? _older.isNotEmpty : _older.contains(_accountFilter);
        return Scaffold(
          appBar: HubBar(
            title: Text(_folder == MailFolder.inbox ? 'Mail' : _label(_folder, accounts ?? const [])),
            actions: [
              if (accounts?.isNotEmpty ?? false) ...[
                IconButton(
                  tooltip: 'Search mail',
                  icon: const Icon(Icons.search_rounded),
                  onPressed: () async {
                    final before = MailBox.instance.changes;
                    await Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => _SearchPage(accounts: accounts!)));
                    if (!mounted) return;
                    MailBox.instance.changes == before ? setState(() {}) : reload();
                  },
                ),
                PopupMenuButton<MailFolder>(
                  tooltip: 'Folders',
                  icon: const Icon(Icons.folder_outlined),
                  onSelected: _go,
                  itemBuilder: (_) => [
                    for (final f in MailFolder.values)
                      CheckedPopupMenuItem(value: f, checked: f == _folder, child: Text(_label(f, accounts!))),
                  ],
                ),
              ],
              IconButton(
                tooltip: 'Accounts',
                icon: const Icon(Icons.manage_accounts_outlined),
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MailAccountsPage())),
              ),
              const SizedBox(width: 4),
            ],
          ),
          floatingActionButton: (accounts?.isEmpty ?? true)
              ? null
              : aboveBar(
                  FloatingActionButton.extended(
                    onPressed: () => openCompose(context, accounts!),
                    icon: const Icon(Icons.edit_outlined),
                    label: const Text('Write'),
                  ),
                ),
          body: accounts == null
              ? const SizedBox.shrink()
              : accounts.isEmpty
              ? EmptyState(
                  icon: Icons.mail_outline_rounded,
                  title: 'No mail accounts',
                  message:
                      'Connect Gmail, Outlook, Proton, iCloud, Yahoo or any other mailbox. Ember walks you through it.',
                  action: FilledButton.icon(
                    onPressed: () => openAccountSetup(context),
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('Add account'),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () => _refresh(accounts),
                  child: Builder(
                    builder: (context) {
                      final header = <Widget>[
                        if (accounts.length > 1)
                          SizedBox(
                            height: 48,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                              children: [
                                for (final a in [null, ...accounts])
                                  Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: ChoiceChip(
                                      showCheckmark: false,
                                      label: Text(
                                        a?.email ?? (_folder == MailFolder.inbox ? 'All inboxes' : 'All accounts'),
                                      ),
                                      selected: _accountFilter == a?.id,
                                      onSelected: (_) => setState(() => _accountFilter = a?.id),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        for (final e in _errors)
                          if (_accountFilter == null || e.account.id == _accountFilter)
                            _Trouble(
                              error: e,
                              what: accounts.length > 1 ? e.account.email : 'your mail',
                              loadedAt: _loadedAt(e.account.id),
                              again: () => _refresh(accounts),
                            ),
                        if (_loading && _items != null) const LinearProgressIndicator(minHeight: 2),
                        if (_loading && _items == null)
                          const Skeleton(lines: 6, padding: EdgeInsets.fromLTRB(16, 8, 16, 8)),
                        if (_items != null && threads.isEmpty && _errors.isEmpty && !_loading)
                          Padding(
                            padding: const EdgeInsets.only(top: 80),
                            child: EmptyState(
                              icon: _folder == MailFolder.inbox ? Icons.inbox_outlined : Icons.folder_outlined,
                              title: _folder == MailFolder.inbox
                                  ? 'Inbox zero'
                                  : _missing
                                  ? 'No folder for this'
                                  : 'Empty',
                              message: _missing
                                  ? 'This mailbox has no folder Ember knows as ${_folder.label}'
                                  : 'Nothing here right now',
                            ),
                          ),
                      ];
                      // Built as it scrolls: a few pages of several inboxes are hundreds of rows.
                      return ListView.builder(
                        primary: true,
                        padding: const EdgeInsets.only(bottom: 96),
                        itemCount: header.length + threads.length + 1,
                        itemBuilder: (context, index) {
                          if (index < header.length) return header[index];
                          final at = index - header.length;
                          if (at == threads.length) {
                            if (!older) return const SizedBox.shrink();
                            return Center(
                              child: Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: TextButton(
                                  onPressed: _loading
                                      ? null
                                      : () {
                                          _count += _page;
                                          _refresh(accounts);
                                        },
                                  child: Text(_loading ? 'Loading…' : 'Show older'),
                                ),
                              ),
                            );
                          }
                          final thread = threads[at];
                          return ContentWidth(
                            child: _MailRow(
                              // A row that goes away must not hand its place to the next one.
                              key: ValueKey(keyOf(thread.latest)),
                              thread: thread,
                              folder: _folder,
                              showAccount: accounts.length > 1,
                              onTap: () => openThread(thread, {for (final a in accounts) a.email}),
                              onMore: () => askFor(thread.items),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
        );
      },
    );
  }

  bool _sameAccounts(List<MailboxAccount> next) =>
      next.length == _accounts.length && next.every((a) => _accounts.any((b) => b == a));
}

String _time(DateTime d) {
  final now = DateTime.now();
  if (dateOnly(d) == dateOnly(now)) return DateFormat.Hm().format(d);
  // Calendar days, so last week's same weekday never shows as just "Sat" next to today's mail.
  final ago = daysBetween(d, now);
  if (ago > 0 && ago < 7) return DateFormat.E().format(d);
  return DateFormat(d.year == now.year ? 'd MMM' : 'd MMM y').format(d);
}

/// A new email, to [to] when given and starting with [subject] and [body], or a reply to [replyTo]: to its sender, or to [all] who got it. [own] are the
/// owner's addresses, which a reply leaves out. [onSent] is called once it is out.
Future<void> openCompose(
  BuildContext context,
  List<MailboxAccount> accounts, {
  MimeMessage? replyTo,
  String? to,
  String subject = '',
  String body = '',
  bool all = false,
  Set<String> own = const {},
  VoidCallback? onSent,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _Compose(
        accounts: accounts,
        replyTo: replyTo,
        to: to,
        subject: subject,
        body: body,
        all: all,
        own: own,
        onSent: onSent,
      ),
    ),
  );
}

class _Compose extends StatefulWidget {
  const _Compose({
    required this.accounts,
    this.replyTo,
    this.to,
    this.subject = '',
    this.body = '',
    this.all = false,
    this.own = const {},
    this.onSent,
  });
  final VoidCallback? onSent;

  /// What a new email starts with, such as a draft the assistant prepared.
  final String subject;
  final String body;
  final bool all;
  final Set<String> own;
  final List<MailboxAccount> accounts;
  final MimeMessage? replyTo;
  final String? to;

  @override
  State<_Compose> createState() => _ComposeState();
}

class _ComposeState extends State<_Compose> with WidgetsBindingObserver {
  late MailboxAccount _from = widget.accounts.first;
  final _to = TextEditingController();
  final _cc = TextEditingController();
  final _bcc = TextEditingController();

  /// Whether the Cc and Bcc lines show. Most emails don't need them.
  bool _copies = false;
  final _subject = TextEditingController();
  final _body = TextEditingController();
  bool _sending = false;

  /// Set once the email went out, so closing the page keeps nothing.
  bool _sent = false;
  late AppSettings _settings;

  /// What the page opened with (a reply starts with the quote), to tell whether anything was typed.
  late final String _initial;

  /// A new email and replies are kept apart, so starting one never throws the other away.
  static const _newDraft = Draft('draft.mail');
  static const _replyDrafts = ReplyDrafts(Draft('draft.mailReply'));

  /// The email a reply answers, so a kept reply is only offered back on that same email.
  late final String _replyId = switch (widget.replyTo) {
    null => '',
    final r =>
      r.decodeHeaderValue('message-id') ?? '${r.from?.firstOrNull?.email}|${r.decodeDate()}|${r.decodeSubject()}',
  };

  /// Emails on their way out whose page was closed. Each is kept as a draft in case it fails, but offering it back
  /// before that is known would send it twice.
  static final _leaving = <String>{};

  /// The name the last try went out under, and what it held. The same email sent again keeps its name, so a server
  /// that did get the first one can tell they are one and the same.
  String? _messageId;
  String? _tried;

  Map<String, dynamic> _typed() => {
    'from': _from.id,
    'to': _to.text,
    if (_cc.text.isNotEmpty) 'cc': _cc.text,
    if (_bcc.text.isNotEmpty) 'bcc': _bcc.text,
    'subject': _subject.text,
    'body': _body.text,
  };

  Map<String, dynamic>? _readDraft() =>
      widget.replyTo == null ? _newDraft.read(_settings) : _replyDrafts.read(_settings, _replyId);

  void _clearDraft() => widget.replyTo == null ? _newDraft.clear(_settings) : _replyDrafts.clear(_settings, _replyId);

  String _snapshot() =>
      [_to.text.trim(), _cc.text.trim(), _bcc.text.trim(), _subject.text.trim(), _body.text.trim()].join('|');

  @override
  void initState() {
    super.initState();
    _settings = context.settingsOnce;
    final r = widget.replyTo;
    if (r == null) {
      _to.text = widget.to ?? '';
      _subject.text = widget.subject;
      _body.text = widget.body;
    } else {
      final sender = r.replyTo?.firstOrNull ?? r.from?.firstOrNull;
      final (to, cc) = replyRecipients(r, _from.email, all: widget.all, own: widget.own);
      _to.text = to.join(', ');
      _cc.text = cc.join(', ');
      _copies = cc.isNotEmpty;
      final s = r.decodeSubject() ?? '';
      _subject.text = s.toLowerCase().startsWith('re:') ? s : 'Re: $s';
      final quoted = quotable(messageText(r)).split('\n').map((l) => '> $l').join('\n');
      _body.text =
          '\n\nOn ${DateFormat('d MMM y, HH:mm').format(r.decodeDate()?.toLocal() ?? DateTime.now())}, '
          '${sender?.personalName ?? sender?.email ?? ''} wrote:\n$quoted';
    }
    _initial = _snapshot();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _offerDraft());
  }

  /// The phone may close the app while it is in the background, so what was typed is kept as it leaves.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) _keep();
  }

  /// Set while a draft written by this page is stored, so emptying the page again takes it away.
  bool _kept = false;

  void _keep() {
    if (_sent) return;
    if (_snapshot() == _initial) {
      // Everything typed was taken out again: the draft kept earlier is no longer wanted.
      if (_kept) _clearDraft();
      _kept = false;
      return;
    }
    _kept = true;
    final typed = _typed();
    if (widget.replyTo == null) {
      _newDraft.write(_settings, typed);
    } else {
      _replyDrafts.write(_settings, _replyId, typed);
    }
  }

  /// Offers back an email started earlier and never sent: any new one, or a reply to this same email.
  Future<void> _offerDraft() async {
    final d = _readDraft();
    if (d == null || !mounted || _leaving.contains(jsonEncode(d))) return;
    final restore = await askRestoreDraft(context, widget.replyTo == null ? 'email' : 'reply');
    if (restore == null) return;
    // Either way it is answered: a restored draft lives on the page now and is kept again if it is left.
    _clearDraft();
    if (!restore || !mounted) return;
    setState(() {
      _from = widget.accounts.firstWhere((a) => a.id == d['from'], orElse: () => _from);
      _to.text = d['to'] as String? ?? '';
      _cc.text = d['cc'] as String? ?? '';
      _bcc.text = d['bcc'] as String? ?? '';
      _copies = _cc.text.isNotEmpty || _bcc.text.isNotEmpty;
      _subject.text = d['subject'] as String? ?? '';
      _body.text = d['body'] as String? ?? '';
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Closed with the cross or back: keep what was typed rather than losing it.
    _keep();
    _to.dispose();
    _cc.dispose();
    _bcc.dispose();
    _subject.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending) return;
    final (recipients, wrongTo) = parseRecipients(_to.text);
    final (cc, wrongCc) = parseRecipients(_cc.text);
    final (bcc, wrongBcc) = parseRecipients(_bcc.text);
    final wrong = wrongTo ?? wrongCc ?? wrongBcc;
    if (wrong != null || (recipients.isEmpty && cc.isEmpty && bcc.isEmpty)) {
      ScaffoldMessenger.of(context).showOnly(
        SnackBar(
          persist: false,
          content: Text(wrong == null ? 'Add at least one recipient.' : '"$wrong" is not an email address.'),
        ),
      );
      return;
    }
    setState(() => _sending = true);
    // One plain text part. The library's "alternative" builder leaves the text out unless there is HTML as well.
    final builder = MessageBuilder(text: _body.text, characterSet: CharacterSet.utf8)
      ..from = [MailService.addressOf(_from)]
      ..to = recipients
      ..cc = cc
      ..bcc = bcc
      ..subject = _subject.text.trim();
    final r = widget.replyTo;
    if (r != null) {
      if (answerHeaders(r) case final h?) {
        builder.setHeader('In-Reply-To', h.inReplyTo);
        builder.setHeader('References', h.references);
      }
    }
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final leaving = jsonEncode(_typed());
    if (_tried == leaving) builder.messageId = _messageId;
    final message = builder.buildMimeMessage();
    _tried = leaving;
    _messageId = builder.messageId;
    _leaving.add(leaving);
    try {
      await MailService.instance.send(_from, message);
      _sent = true;
      widget.onSent?.call();
      // Another email may have been started and kept since this page was closed.
      if (mounted || jsonEncode(_readDraft()) == leaving) _clearDraft();
      // Closed while it was sending: the page is gone, or on its way out, and a pop would close the one below.
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) navigator.pop();
      messenger.showOnly(const SnackBar(persist: false, content: Text('Sent')));
    } on MailMaybeSent catch (e) {
      if (!mounted) {
        messenger.showOnly(SnackBar(persist: false, duration: const Duration(seconds: 10), content: Text('$e')));
        return;
      }
      setState(() => _sending = false);
      await showDialog<void>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('Was it sent?'),
          content: Text('$e'),
          actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _sending = false);
      messenger.showOnly(SnackBar(persist: false, content: Text('Not sent: $e')));
    } finally {
      _leaving.remove(leaving);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final line = InputDecoration(
      filled: false,
      border: InputBorder.none,
      focusedBorder: InputBorder.none,
      hintStyle: TextStyle(color: p.muted),
    );
    return Scaffold(
      appBar: HubBar(
        leading: IconButton(
          tooltip: 'Close',
          icon: const Icon(Icons.close_rounded),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(widget.replyTo == null ? 'New email' : 'Reply'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              onPressed: _sending ? null : _send,
              icon: _sending
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send_rounded, size: 18),
              label: const Text('Send'),
            ),
          ),
        ],
      ),
      body: ContentWidth(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          children: [
            if (widget.accounts.length > 1)
              DropdownButtonFormField<int>(
                initialValue: _from.id,
                // A long address is cut instead of running off a small screen.
                isExpanded: true,
                decoration: line.copyWith(prefixText: 'From  '),
                items: [
                  for (final a in widget.accounts)
                    DropdownMenuItem(
                      value: a.id,
                      child: Text(a.email, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) => setState(() => _from = widget.accounts.firstWhere((a) => a.id == v)),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text('From  ${_from.email}', style: TextStyle(color: p.muted)),
              ),
            Divider(color: p.line),
            TextField(
              controller: _to,
              keyboardType: TextInputType.emailAddress,
              decoration: line.copyWith(
                hintText: 'To',
                suffixIcon: _copies
                    ? null
                    : TextButton(onPressed: () => setState(() => _copies = true), child: const Text('Cc/Bcc')),
              ),
            ),
            if (_copies)
              for (final (hint, field) in [('Cc', _cc), ('Bcc', _bcc)]) ...[
                Divider(color: p.line),
                TextField(
                  controller: field,
                  keyboardType: TextInputType.emailAddress,
                  decoration: line.copyWith(hintText: hint),
                ),
              ],
            Divider(color: p.line),
            TextField(
              controller: _subject,
              textCapitalization: TextCapitalization.sentences,
              decoration: line.copyWith(hintText: 'Subject'),
            ),
            Divider(color: p.line),
            TextField(
              controller: _body,
              autofocus: widget.replyTo != null,
              minLines: 12,
              maxLines: null,
              textCapitalization: TextCapitalization.sentences,
              style: const TextStyle(height: 1.5),
              decoration: line.copyWith(hintText: 'Write your message'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Unsent replies, one for each email answered. The oldest go once there are more than [max].
class ReplyDrafts {
  const ReplyDrafts(this._store, {this.max = 20});
  final Draft _store;
  final int max;

  Map<String, dynamic> _all(AppSettings settings) {
    final d = _store.read(settings) ?? {};
    // Before, there was room for one, with the email it answers inside it.
    final id = d['reply'];
    return id is String ? {id: d} : d;
  }

  Map<String, dynamic>? read(AppSettings settings, String id) {
    final d = _all(settings)[id];
    return d is Map ? Map<String, dynamic>.from(d) : null;
  }

  void write(AppSettings settings, String id, Map<String, dynamic> value) {
    final all = _all(settings)..remove(id);
    all[id] = value;
    while (all.length > max) {
      all.remove(all.keys.first);
    }
    _store.write(settings, all);
  }

  void clear(AppSettings settings, String id) {
    final all = _all(settings);
    if (all.remove(id) == null) return;
    all.isEmpty ? _store.clear(settings) : _store.write(settings, all);
  }
}
