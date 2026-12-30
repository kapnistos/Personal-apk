// A small mail server on this computer, for tests. It speaks real IMAP over a real line, so what is tested is what
// happens with a real mailbox, without ever going near one.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart';
import 'package:hub/core/db/database.dart';

class Letter {
  Letter(
    this.text, {
    Set<String>? flags,
    this.thread,
    Set<String>? labels,
    this.shape,
    this.parts = const {},
    this.size,
  }) : flags = {...?flags},
       labels = {...?labels};
  int uid = 0;

  /// The whole email, one character for each byte.
  final String text;
  final Set<String> flags;
  final int? thread;
  final Set<String> labels;

  /// Its BODYSTRUCTURE and the parts by number, for an email that is fetched in pieces.
  final String? shape;
  final Map<String, String> parts;
  final int? size;

  String get head => '${text.split('\r\n\r\n').first}\r\n\r\n';
  String get subject => RegExp('^Subject: (.*?)\r?\$', multiLine: true).firstMatch(text)?[1] ?? '';
}

class Folder {
  Folder(this.name, [this.flags = '', List<Letter>? letters]) {
    letters?.forEach(add);
  }
  final String name;
  final String flags;
  int validity = 7;
  int next = 1;
  final letters = <Letter>[];
  Letter add(Letter l) {
    letters.add(l..uid = next++);
    return l;
  }

  List<String> get subjects => [for (final l in letters) l.subject];
}

String letter(
  String id,
  String subject, {
  String from = 'Sam <sam@example.org>',
  String more = '',
  String body = 'Hi',
}) =>
    'From: $from\r\nTo: Alex <alex@example.org>\r\nSubject: $subject\r\nMessage-ID: <$id@example.org>\r\n'
    'Date: Tue, 01 Dec 2026 09:00:00 +0000\r\n$more\r\n$body\r\n';

class FakeMailServer {
  FakeMailServer(this.folders, {this.can = 'MOVE UIDPLUS UNSELECT'});
  final List<Folder> folders;

  /// What it says it can do besides the basics.
  final String can;
  late final ServerSocket _imap;
  late final ServerSocket _smtp;
  final _lines = <Socket>[];

  /// Everything it was told, without the numbers in front.
  final said = <String>[];
  int connections = 0;

  /// The lines that are open now.
  int get open => _lines.length;

  /// What stands between the names of folders in folders.
  String separator = '/';

  /// Refuses every sign-in with these words.
  String? refuse;

  /// Keeps the lines open and answers nothing on the ones that exist now, as after a change of network.
  final _silent = <Socket>{};
  void goSilent() => _silent.addAll(_lines);

  /// Hangs up on whoever says something that starts with this, before (or after) doing it. Once.
  String? hangUpOn;
  bool doItFirst = false;

  /// Hangs up every time, not once.
  bool always = false;

  /// Answers this command with a refusal.
  String? sayNoTo;

  /// Waits this long before each answer.
  Duration slow = Duration.zero;

  /// Emails that were handed over for sending, and whether the line drops before the answer.
  final mailed = <String>[];
  bool dropAfterMail = false;
  bool filesSent = false;

  Folder at(String name) => folders.firstWhere((f) => f.name == name);
  bool get gmail => can.contains('X-GM-EXT-1');

  Future<void> start() async {
    _imap = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _smtp = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _imap.listen(_talk);
    _smtp.listen(_post);
  }

  Future<void> stop() async {
    hangUp();
    await _imap.close();
    await _smtp.close();
  }

  void hangUp() {
    for (final s in [..._lines]) {
      s.destroy();
    }
    _lines.clear();
  }

  MailboxAccount account({int id = 1, String provider = 'imap', String email = 'alex@example.org'}) => MailboxAccount(
    id: id,
    provider: provider,
    name: 'Alex',
    email: email,
    imapHost: '127.0.0.1',
    imapPort: _imap.port,
    imapSecurity: 'ssl',
    smtpHost: '127.0.0.1',
    smtpPort: _smtp.port,
    smtpSecurity: 'ssl',
    color: 0xFF336699,
    allowSelfSigned: false,
  );

  /// The real mail library, without encryption: this line never leaves the computer.
  MailClient client(MailboxAccount a) => MailClient(
    MailAccount.fromManualSettingsWithAuth(
      name: a.name,
      email: a.email,
      userName: a.name,
      auth: PlainAuthentication(a.email, 'made up'),
      incomingHost: '127.0.0.1',
      incomingPort: _imap.port,
      incomingSocketType: SocketType.plainNoStartTls,
      outgoingHost: '127.0.0.1',
      outgoingPort: _smtp.port,
      outgoingSocketType: SocketType.plainNoStartTls,
      outgoingClientDomain: 'hub.local',
    ),
    defaultResponseTimeout: const Duration(seconds: 30),
    defaultWriteTimeout: const Duration(seconds: 15),
  );

  void _talk(Socket s) {
    connections++;
    _lines.add(s);
    Folder? open;
    var waiting = '';
    var before = '';
    Future<void> busy = Future.value();
    void out(String t) {
      if (_lines.contains(s) && !_silent.contains(s)) s.add(latin1.encode(t));
    }

    out('* OK [CAPABILITY IMAP4rev1 $can] ready\r\n');
    s.done.ignore();
    s.listen(
      (bytes) {
        waiting += latin1.decode(bytes);
        while (true) {
          final end = waiting.indexOf('\r\n');
          if (end < 0) return;
          final line = waiting.substring(0, end);
          // "{12}" at the end: that many bytes follow once it is told to go on.
          final counted = RegExp(r'\{(\d+)\}$').firstMatch(line);
          if (counted != null) {
            final n = int.parse(counted[1]!);
            if (waiting.length < end + 2 + n) {
              if (waiting.length == end + 2) out('+ go on\r\n');
              return;
            }
            before += '${line.substring(0, counted.start)}"${waiting.substring(end + 2, end + 2 + n)}"';
            waiting = waiting.substring(end + 2 + n);
            continue;
          }
          waiting = waiting.substring(end + 2);
          final whole = before + line;
          before = '';
          final space = whole.indexOf(' ');
          final tag = whole.substring(0, space), told = whole.substring(space + 1);
          said.add(told);
          busy = busy.then((_) async {
            if (slow > Duration.zero) await Future<void>.delayed(slow);
            final hang = hangUpOn != null && told.startsWith(hangUpOn!);
            if (hang) {
              if (!always) hangUpOn = null;
              if (doItFirst) _answer(tag, told, open, (_) {});
              _lines.remove(s);
              s.destroy();
              return;
            }
            if (_silent.contains(s)) return;
            open = _answer(tag, told, open, out);
          });
        }
      },
      onError: (_) {},
      onDone: () => _lines.remove(s),
    );
  }

  static List<int> _numbers(String set, int last) => [
    for (final part in set.split(','))
      if (part.contains(':'))
        for (
          var i = int.parse(part.split(':')[0]);
          i <= (part.endsWith('*') ? last : int.parse(part.split(':')[1]));
          i++
        )
          i
      else
        int.parse(part),
  ];

  static String _bare(String name) => name.startsWith('"') ? name.substring(1, name.length - 1) : name;

  Folder? _answer(String tag, String told, Folder? open, void Function(String) out) {
    final words = told.split(' ');
    final uid = words.first == 'UID';
    final cmd = uid ? words[1] : words.first;
    final rest = words.sublist(uid ? 2 : 1);
    void ok([String t = 'done']) => out('$tag OK $t\r\n');
    if (sayNoTo case final no? when told.startsWith(no)) {
      out('$tag NO not possible\r\n');
      return open;
    }
    List<Letter> chosen(String set) => [
      for (final n in _numbers(set, uid ? open!.next : open!.letters.length))
        if (uid) ...open.letters.where((l) => l.uid == n) else if (n <= open.letters.length) open.letters[n - 1],
    ];
    switch (cmd) {
      case 'LOGIN':
        refuse == null ? ok() : out('$tag NO $refuse\r\n');
      case 'CAPABILITY':
        out('* CAPABILITY IMAP4rev1 $can\r\n');
        ok();
      case 'ENABLE':
        out('* ENABLED ${rest.join(' ')}\r\n');
        ok();
      case 'LIST':
        for (final f in folders) {
          out('* LIST (${f.flags}) "$separator" "${f.name}"\r\n');
        }
        ok();
      case 'SELECT':
        final name = _bare(rest.join(' '));
        final f = folders.where((f) => f.name == name).firstOrNull;
        if (f == null) {
          out('$tag NO no such folder\r\n');
          return null;
        }
        out('* ${f.letters.length} EXISTS\r\n* OK [UIDVALIDITY ${f.validity}] x\r\n* OK [UIDNEXT ${f.next}] x\r\n');
        ok('[READ-WRITE] done');
        return f;
      case 'CLOSE':
        open!.letters.removeWhere((l) => l.flags.contains(r'\Deleted'));
        ok();
        return null;
      case 'UNSELECT':
        ok();
        return null;
      case 'EXPUNGE':
        final only = uid ? _numbers(rest[0], 0).toSet() : null;
        open!.letters.removeWhere((l) => l.flags.contains(r'\Deleted') && (only?.contains(l.uid) ?? true));
        ok();
      case 'FETCH':
        final what = rest.sublist(1).join(' ');
        for (final l in chosen(rest[0])) {
          out('* ${open!.letters.indexOf(l) + 1} FETCH (UID ${l.uid}');
          if (what.contains('FLAGS')) out(' FLAGS (${l.flags.join(' ')})');
          if (what.contains('RFC822.SIZE')) out(' RFC822.SIZE ${l.size ?? l.text.length}');
          if (what.contains('INTERNALDATE')) out(' INTERNALDATE "01-Dec-2026 09:00:00 +0000"');
          if (what.contains('X-GM-THRID')) out(' X-GM-MSGID ${l.text.hashCode.abs()} X-GM-THRID ${l.thread ?? l.uid}');
          if (what.contains('X-GM-LABELS')) {
            out(' X-GM-LABELS (${l.labels.map((x) => '"${x.replaceAll(r'\', r'\\')}"').join(' ')})');
          }
          if (what.contains('BODYSTRUCTURE')) out(' BODYSTRUCTURE ${l.shape}');
          for (final m in RegExp(r'BODY(?:\.PEEK)?\[([^\]]*)\]').allMatches(what)) {
            final of = m[1]!;
            final data = of.isEmpty
                ? l.text
                : of.startsWith('HEADER')
                ? l.head
                : l.parts[of]!;
            out(' BODY[$of] {${data.length}}\r\n$data');
          }
          out(')\r\n');
        }
        ok();
      case 'STORE':
        final flags = RegExp(r'\((.*)\)').firstMatch(told)![1]!.split(' ');
        for (final l in chosen(rest[0])) {
          rest[1].startsWith('+') ? l.flags.addAll(flags) : l.flags.removeAll(flags);
        }
        ok();
      case 'COPY' || 'MOVE':
        final to = folders.where((f) => f.name == _bare(rest.sublist(1).join(' '))).firstOrNull;
        if (to == null) {
          out('$tag NO [TRYCREATE] no such folder\r\n');
          return open;
        }
        final from = chosen(rest[0]);
        final now = [
          for (final l in from)
            to.add(
              Letter(l.text, flags: {...l.flags}, thread: l.thread, labels: l.labels, shape: l.shape, parts: l.parts),
            ),
        ];
        final code = from.isEmpty || !can.contains('UIDPLUS')
            ? ''
            : '[COPYUID ${to.validity} ${from.map((l) => l.uid).join(',')} ${now.map((l) => l.uid).join(',')}] ';
        if (cmd == 'MOVE') {
          open!.letters.removeWhere(from.contains);
          if (code.isNotEmpty) out('* OK ${code}moved\r\n');
          ok();
        } else {
          ok('${code}done');
        }
      case 'SEARCH':
        final hits = _search(open!, rest.join(' '));
        out('* SEARCH${hits.map((l) => ' ${uid ? l.uid : open.letters.indexOf(l) + 1}').join()}\r\n');
        ok();
      case 'LOGOUT':
        out('* BYE\r\n');
        ok();
      case 'APPEND':
        final f = at(_bare(rest.first));
        f.add(Letter(RegExp(r'"((?:.|\r|\n)*)"$').firstMatch(rest.sublist(1).join(' '))?[1] ?? ''));
        ok();
      default:
        ok();
    }
    return open;
  }

  static List<Letter> _search(Folder f, String asked) {
    final words = [
      for (final m in RegExp(r'"((?:[^"\\]|\\.)*)"|(\S+)').allMatches(asked))
        m[2] ?? utf8.decode(latin1.encode(m[1]!.replaceAllMapped(RegExp(r'\\(.)'), (x) => x[1]!))),
    ];
    var at = 0;
    bool Function(Letter) term() {
      String whole(Letter l) => utf8.decode(latin1.encode(l.text), allowMalformed: true).toLowerCase();
      switch (words[at++]) {
        case 'CHARSET':
          at++;
          return (_) => true;
        case 'UNDELETED':
          return (l) => !l.flags.contains(r'\Deleted');
        case 'TEXT' || 'X-GM-RAW':
          final w = words[at++].toLowerCase();
          return (l) => whole(l).contains(w);
        case 'HEADER':
          final name = words[at++].toLowerCase(), w = words[at++].toLowerCase();
          return (l) => l.head.toLowerCase().split('\r\n').any((h) => h.startsWith('$name:') && h.contains(w));
        case 'X-GM-THRID':
          final n = int.parse(words[at++]);
          return (l) => l.thread == n;
        case 'OR':
          final a = term(), b = term();
          return (l) => a(l) || b(l);
        case final other:
          throw UnsupportedError(other);
      }
    }

    final all = <bool Function(Letter)>[];
    while (at < words.length) {
      all.add(term());
    }
    return [
      for (final l in f.letters)
        if (all.every((t) => t(l))) l,
    ];
  }

  void _post(Socket s) {
    _lines.add(s);
    var waiting = '', data = false;
    void out(String t) {
      if (!_silent.contains(s)) s.write(t);
    }

    out('220 hi\r\n');
    s.done.ignore();
    s.listen(
      (bytes) {
        waiting += latin1.decode(bytes);
        while (true) {
          final end = data ? waiting.indexOf('\r\n.\r\n') : waiting.indexOf('\r\n');
          if (end < 0) return;
          final told = waiting.substring(0, end);
          waiting = waiting.substring(end + (data ? 5 : 2));
          if (data) {
            data = false;
            mailed.add(told);
            if (filesSent) at('Sent').add(Letter(told));
            if (dropAfterMail) {
              _lines.remove(s);
              s.destroy();
              return;
            }
            out('250 ok\r\n');
          } else if (told == 'DATA') {
            data = true;
            out('354 go\r\n');
          } else if (told.startsWith('EHLO')) {
            out('250-here\r\n250 AUTH PLAIN LOGIN\r\n');
          } else if (told.startsWith('AUTH')) {
            out('235 welcome\r\n');
          } else {
            out('250 ok\r\n');
          }
        }
      },
      onError: (_) {},
      onDone: () => _lines.remove(s),
    );
  }
}

Uint8List bytesOf(String s) => latin1.encode(s);
