/// What another app shared into Ember, read into a title, the rest of the text and a link.
library;

/// Text or a link shared into Ember, split up for saving.
class SharedText {
  const SharedText({required this.title, this.body = '', this.url = ''});

  /// The first line, the page title the sharing app sent, or a name made from the link.
  final String title;

  /// The rest of the text, without the title and the link.
  final String body;

  /// The first web link in what was shared, or empty.
  final String url;

  bool get isLink => url.isNotEmpty;

  /// The text and the link together, for a note's body or a task's details.
  String get details => [body, url].where((s) => s.isNotEmpty).join('\n\n');

  @override
  bool operator ==(Object other) =>
      other is SharedText && other.title == title && other.body == body && other.url == url;

  @override
  int get hashCode => Object.hash(title, body, url);

  @override
  String toString() => 'SharedText($title, $body, $url)';
}

final _link = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);

/// Punctuation at the end of a sentence that is not part of the link: "see https://a.com/x."
final _linkEnd = RegExp(r'''[.,;:!?'"\]]+$''');

/// Joining words and marks apps put around a link: "Title - https://...", "Title | Site", "Look at this:".
final _edges = RegExp(r'^[\s\-–—|:•·]+|[\s\-–—|:•·]+$');

/// The longest title kept whole; longer text is cut at a word and kept in full in the body.
const maxSharedTitle = 100;

/// Reads what was shared: [text] is the shared text, [subject] the title some apps send with it (a browser sends
/// the page title with the link).
SharedText parseShared(String text, {String? subject}) {
  final all = text.replaceAll('\r\n', '\n').trim();
  final subj = _clean(subject ?? '');
  var url = '';
  var rest = all;
  final m = _link.firstMatch(all);
  if (m != null) {
    url = m.group(0)!.replaceFirst(_linkEnd, '');
    // A closing bracket belongs to the link only when it opened one: "(see https://a.com/x)".
    while (url.endsWith(')') && '('.allMatches(url).length < ')'.allMatches(url).length) {
      url = url.substring(0, url.length - 1);
    }
    // The punctuation after the link goes with it, so "Look at this: https://a.com/x." leaves "Look at this".
    rest = all.substring(0, m.start) + all.substring(m.end);
  }
  final lines = [
    for (final l in rest.split('\n'))
      if (_clean(l).isNotEmpty) _clean(l),
  ];
  String title;
  List<String> bodyLines;
  if (subj.isNotEmpty) {
    title = subj;
    bodyLines = lines.where((l) => l != subj).toList();
  } else if (lines.isNotEmpty) {
    title = lines.first;
    bodyLines = lines.skip(1).toList();
  } else {
    title = url.isEmpty ? '' : titleFromLink(url);
    bodyLines = const [];
  }
  if (title.length > maxSharedTitle) {
    // Nothing is lost: the whole line stays in the body.
    bodyLines = [title, ...bodyLines];
    title = _shorten(title);
  }
  return SharedText(title: title, body: bodyLines.join('\n'), url: url);
}

/// A readable name for a link with no title: the last part of its path when it reads as words
/// ("/how-to-cook-rice" is "How to cook rice"), otherwise the site ("example.com").
String titleFromLink(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return url;
  final host = uri.host.replaceFirst(RegExp(r'^www\.'), '');
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.isNotEmpty) {
    final last = Uri.decodeComponent(segments.last).replaceFirst(RegExp(r'\.[a-z0-9]{2,5}$', caseSensitive: false), '');
    final words = last.split(RegExp(r'[-_+]+')).where((w) => w.isNotEmpty).toList();
    final wordy = words.length >= 2 && words.where((w) => RegExp(r'^[a-zA-Z]+$').hasMatch(w)).length >= 2;
    if (wordy) {
      final s = words.join(' ').toLowerCase();
      return s[0].toUpperCase() + s.substring(1);
    }
  }
  return host.isEmpty ? url : host;
}

String _clean(String s) {
  var c = s.trim().replaceAll(_edges, '').replaceAll(RegExp(r'\s+'), ' ');
  // A bracket left open where the link was taken out: "(see https://a.com/x)" leaves "see".
  if (c.endsWith('(')) c = c.substring(0, c.length - 1).trimRight();
  if (c.startsWith('(') && !c.contains(')')) c = c.substring(1).trimLeft();
  return c;
}

String _shorten(String s) {
  final cut = s.substring(0, maxSharedTitle);
  final space = cut.lastIndexOf(' ');
  return '${(space > maxSharedTitle ~/ 2 ? cut.substring(0, space) : cut).trimRight()}…';
}
