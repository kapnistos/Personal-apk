import 'mail_core.dart';

/// Emails that answer each other, oldest first. One on its own is a thread of one.
class MailThread {
  MailThread(this.items) : assert(items.isNotEmpty);
  final List<MailItem> items;

  MailItem get latest => items.last;
  bool get unread => items.any((i) => i.unread);
  bool get starred => items.any((i) => i.starred);

  /// The name of the whole: the first one, without the "Re:" of the answers.
  String get subject => items.first.subject;

  /// Who wrote, each once and in the order they joined. More than one name is cut to first names.
  late final String people = () {
    final names = {for (final i in items) isMine(i) ? 'Me' : i.sender};
    if (names.length == 1) return names.first == 'Me' ? items.last.sender : names.first;
    return [for (final n in names) n.contains('@') ? n.split('@').first : n.split(RegExp(r'[\s,]+')).first].join(', ');
  }();
}

bool isMine(MailItem i) => i.message.from?.any((f) => f.email.toLowerCase() == i.account.email.toLowerCase()) ?? false;

/// Names of the emails [i] says it answers.
Set<String> _answers(MailItem i) => {
  ...idsIn(i.message.getHeaderValue('references')),
  ...idsIn(i.message.getHeaderValue('in-reply-to')),
};

String? messageIdOf(MailItem i) => idsIn(i.message.getHeaderValue('message-id')).firstOrNull;

/// Puts [items] together by the email each one says it answers, or by what Gmail says belongs together. Never by
/// subject: two people can both write "Question". The thread with the newest email comes first.
List<MailThread> threadsOf(Iterable<MailItem> items) {
  final parent = <String, String>{};
  String top(String k) {
    var at = k;
    while (parent[at] != null && parent[at] != at) {
      at = parent[at]!;
    }
    // Shorten the way for the next one.
    var walk = k;
    while (walk != at) {
      final next = parent[walk]!;
      parent[walk] = at;
      walk = next;
    }
    return at;
  }

  void join(String a, String b) {
    final x = top(a), y = top(b);
    if (x != y) parent[x] = y;
  }

  final keys = <MailItem, String>{};
  var n = 0;
  for (final i in items) {
    final own = keys[i] = 'n${n++}';
    final a = i.account.id;
    if (i.message.xGmThrid case final t?) {
      join(own, '$a gmail $t');
      continue;
    }
    for (final id in {?messageIdOf(i), ..._answers(i)}) {
      join(own, '$a $id');
    }
  }
  final groups = <String, List<MailItem>>{};
  for (final i in items) {
    (groups[top(keys[i]!)] ??= []).add(i);
  }
  return [for (final g in groups.values) MailThread(g..sort((a, b) => a.date.compareTo(b.date)))]
    ..sort((a, b) => b.latest.date.compareTo(a.latest.date));
}
