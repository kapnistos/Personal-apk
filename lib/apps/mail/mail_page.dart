import 'dart:convert';

import 'package:enough_mail/enough_mail.dart';
import 'package:flutter/material.dart';

import '../../shell/shell.dart' show aboveBar;

import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/drafts.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../ai/ai_access_page.dart';
import 'account_setup.dart';
import 'mail_attachments.dart';
import 'mail_body.dart';
import 'mail_service.dart';

import 'package:hub/core/snack.dart';

export 'account_setup.dart' show MailAccountsPage, openAccountSetup;

class MailPage extends StatefulWidget {
  const MailPage({super.key});

  @override
  State<MailPage> createState() => _MailPageState();
}

class _MailPageState extends State<MailPage> {
  List<MailItem>? _items;
  List<MailError> _errors = [];
  List<MailboxAccount> _accounts = [];
  int? _accountFilter;
  bool _loading = false;

  /// How many emails to show of each inbox; "Show older" adds a page.
  static const _page = 30;
  int _count = _page;

  /// How many were asked for when the list on screen was loaded.
  int _shown = _page;

  /// Counts the loads, so an answer that comes in after a newer question is not shown.
  int _load = 0;

  // Kept so a redraw doesn't start a new database query.
  late final _accountsStream = context.db.watchMailAccounts();

  @override
  void initState() {
    super.initState();
    MailService.instance
      ..pageOpened()
      ..signIns.addListener(_signedIn);
  }

  @override
  void dispose() {
    MailService.instance
      ..signIns.removeListener(_signedIn)
      ..pageClosed();
    super.dispose();
  }

  void _signedIn() => _refresh(_accounts);

  Future<void> _refresh(List<MailboxAccount> accounts) async {
    if (!mounted) return;
    final load = ++_load;
    if (accounts.isEmpty) return;
    setState(() {
      // What was there last time shows at once, while the new list loads.
      _items ??= MailService.instance.remembered(accounts);
      _loading = true;
    });
    final (items, errors) = await MailService.instance.inbox(accounts, perAccount: _count);
    if (!mounted || load != _load) return;
    setState(() {
      _items = items;
      _errors = errors;
      _shown = _count;
      _loading = false;
    });
  }

  String _time(DateTime d) {
    final now = DateTime.now();
    if (dateOnly(d) == dateOnly(now)) return DateFormat.Hm().format(d);
    // Calendar days, so last week's same weekday never shows as just "Sat" next to today's mail.
    final ago = daysBetween(d, now);
    if (ago > 0 && ago < 7) return DateFormat.E().format(d);
    return DateFormat(d.year == now.year ? 'd MMM' : 'd MMM y').format(d);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return StreamBuilder<List<MailboxAccount>>(
      stream: _accountsStream,
      builder: (context, snap) {
        final accounts = snap.data;
        if (accounts != null && !_sameAccounts(accounts)) {
          _accounts = accounts;
          WidgetsBinding.instance.addPostFrameCallback((_) => _refresh(accounts));
        }
        final items = (_items ?? const <MailItem>[])
            .where((i) => _accountFilter == null || i.account.id == _accountFilter)
            .toList();
        // An inbox that filled its page has more behind it. One that could not be reached still shows fewer.
        final failed = {for (final e in _errors) e.account.id};
        final older = (accounts ?? const <MailboxAccount>[])
            .where((a) => _accountFilter == null || a.id == _accountFilter)
            .any((a) => items.where((i) => i.account.id == a.id).length >= (failed.contains(a.id) ? _page : _shown));
        return Scaffold(
          appBar: HubBar(
            title: const Text('Mail'),
            actions: [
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
                                      label: Text(a == null ? 'All inboxes' : a.email),
                                      selected: _accountFilter == a?.id,
                                      onSelected: (_) => setState(() => _accountFilter = a?.id),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        for (final e in _errors)
                          ContentWidth(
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
                                    Expanded(child: Text('${e.account.email}: ${e.message}')),
                                    TextButton(
                                      onPressed: () => e.passing
                                          ? _refresh(accounts)
                                          : openAccountSetup(context, existing: e.account),
                                      child: Text(e.passing ? 'Try again' : 'Fix'),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        if (_loading && _items != null) const LinearProgressIndicator(minHeight: 2),
                        if (_loading && _items == null)
                          const Skeleton(lines: 6, padding: EdgeInsets.fromLTRB(16, 8, 16, 8)),
                        if (_items != null && items.isEmpty && _errors.isEmpty)
                          const Padding(
                            padding: EdgeInsets.only(top: 80),
                            child: EmptyState(
                              icon: Icons.inbox_outlined,
                              title: 'Inbox zero',
                              message: 'Nothing here right now',
                            ),
                          ),
                      ];
                      // Built as it scrolls: a few pages of several inboxes are hundreds of rows.
                      return ListView.builder(
                        primary: true,
                        padding: const EdgeInsets.only(bottom: 96),
                        itemCount: header.length + items.length + 1,
                        itemBuilder: (context, index) {
                          if (index < header.length) return header[index];
                          final at = index - header.length;
                          if (at == items.length) {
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
                          final item = items[at];
                          return ContentWidth(
                            child: _MailRow(
                              item: item,
                              time: _time(item.date),
                              showAccount: accounts.length > 1,
                              own: {for (final a in accounts) a.email},
                              // An opened email is read now, so its row stops being bold.
                              onClosed: () {
                                if (mounted) setState(() {});
                              },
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

class _MailRow extends StatelessWidget {
  const _MailRow({
    required this.item,
    required this.time,
    required this.showAccount,
    required this.own,
    required this.onClosed,
  });

  /// The addresses of all accounts here.
  final Set<String> own;
  final MailItem item;
  final String time;
  final bool showAccount;
  final VoidCallback onClosed;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final unread = item.unread;
    return Press(
      child: InkWell(
        onTap: () async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => _MessagePage(item: item, own: own),
            ),
          );
          onClosed();
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: Color(item.account.color),
                child: Text(
                  item.sender.characters.first.toUpperCase(),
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
                        Expanded(
                          child: Text(
                            item.sender,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: unread ? FontWeight.w700 : FontWeight.w500),
                          ),
                        ),
                        Text(
                          time,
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
                            item.subject,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: unread ? p.ink : p.muted,
                              fontWeight: unread ? FontWeight.w600 : FontWeight.w400,
                            ),
                          ),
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

class _MessagePage extends StatefulWidget {
  const _MessagePage({required this.item, required this.own});
  final Set<String> own;
  final MailItem item;

  @override
  State<_MessagePage> createState() => _MessagePageState();
}

class _MessagePageState extends State<_MessagePage> {
  MimeMessage? _full;
  List<MailSpan> _spans = const [];
  List<MailAttachment> _files = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      final m = await MailService.instance.open(widget.item);
      final spans = await readMessage(m);
      if (!mounted) return;
      setState(() {
        _full = m;
        _spans = spans;
        _files = attachmentsOf(m);
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final item = widget.item;
    final text = _full == null ? null : _spans.map((s) => s.text).join();
    final from = item.message.from?.firstOrNull;
    return Scaffold(
      appBar: HubBar(
        actions: [
          if (text != null)
            IconButton(
              tooltip: 'Ask Claude about this email',
              icon: const Icon(Icons.chat_bubble_outline_rounded),
              onPressed: () => handOver(
                context,
                'mail',
                'this email',
                'Summarise this email and suggest a short reply.\n\nFrom: ${item.sender}\nSubject: ${item.subject}\n\n'
                    '${text.length > 3000 ? '${text.substring(0, 3000)}…' : text}',
              ),
            ),
          if (_full != null)
            IconButton(
              tooltip: 'Reply',
              icon: const Icon(Icons.reply_rounded),
              onPressed: () => openCompose(context, [item.account], replyTo: _full, own: widget.own),
            ),
          if (_full != null && hasOthers(_full!, item.account.email, own: widget.own))
            IconButton(
              tooltip: 'Reply to all',
              icon: const Icon(Icons.reply_all_rounded),
              onPressed: () => openCompose(context, [item.account], replyTo: _full, all: true, own: widget.own),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: ContentWidth(
        child: ListView(
          primary: true,
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
          children: [
            SelectableText(item.subject, style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 14),
            Row(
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
                      Text(item.sender, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(
                        '${from?.email ?? ''} · to ${item.account.email}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.muted, fontSize: 13.5),
                      ),
                    ],
                  ),
                ),
                Text(DateFormat('d MMM, HH:mm').format(item.date), style: TextStyle(color: p.muted, fontSize: 13.5)),
              ],
            ),
            const SizedBox(height: 20),
            if (_error != null) ...[
              Text(_error!, style: TextStyle(color: p.danger)),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () {
                    setState(() => _error = null);
                    _open();
                  },
                  child: const Text('Try again'),
                ),
              ),
            ],
            if (text == null && _error == null) const Skeleton(lines: 4, leading: false, padding: EdgeInsets.zero),
            if (_files.isNotEmpty) MailAttachments(files: _files, subject: item.subject),
            if (text != null)
              MailBody(
                spans: text.isEmpty ? const [MailSpan('(no text)')] : _spans,
                onWriteTo: (address) => openCompose(context, [item.account], to: address),
              ),
          ],
        ),
      ),
    );
  }
}

/// A new email, to [to] when given and starting with [subject] and [body], or a reply to [replyTo]: to its sender, or to [all] who got it. [own] are the
/// owner's addresses, which a reply leaves out.
Future<void> openCompose(
  BuildContext context,
  List<MailboxAccount> accounts, {
  MimeMessage? replyTo,
  String? to,
  String subject = '',
  String body = '',
  bool all = false,
  Set<String> own = const {},
}) {
  return Navigator.of(context).push(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) =>
          _Compose(accounts: accounts, replyTo: replyTo, to: to, subject: subject, body: body, all: all, own: own),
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
  });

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
      final id = r.decodeHeaderValue('message-id');
      if (id != null) {
        builder.setHeader('In-Reply-To', id);
        builder.setHeader('References', [r.decodeHeaderValue('references'), id].whereType<String>().join(' '));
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
