/// Letters with marks and the plain letters they are found under. Only what lower-casing leaves: Latin and Greek.
const _plain = {
  'a': 'àáâãäåāăąǎ',
  'c': 'çćĉċč',
  'd': 'ďđð',
  'e': 'èéêëēĕėęě',
  'g': 'ĝğġģ',
  'h': 'ĥħ',
  'i': 'ìíîïĩīĭįıǐ',
  'j': 'ĵ',
  'k': 'ķ',
  'l': 'ĺļľŀł',
  'n': 'ñńņňŉ',
  'o': 'òóôõöøōŏőǒ',
  'r': 'ŕŗř',
  's': 'śŝşšș',
  't': 'ţťŧț',
  'u': 'ùúûüũūŭůűųǔ',
  'w': 'ŵ',
  'y': 'ýÿŷ',
  'z': 'źżž',
  'α': 'άἀἁἂἃἄἅἆἇὰάᾶᾳ',
  'ε': 'έἐἑἒἓἔἕὲέ',
  'η': 'ήἠἡἢἣἤἥἦἧὴήῆῃ',
  'ι': 'ίϊΐἰἱἲἳἴἵἶἷὶίῖῒΐ',
  'ο': 'όὀὁὂὃὄὅὸό',
  'υ': 'ύϋΰὐὑὒὓὔὕὖὗὺύῦῢΰ',
  'ω': 'ώὠὡὢὣὤὥὦὧὼώῶῳ',
  'σ': 'ς',
  'ss': 'ß',
  'ae': 'æ',
  'oe': 'œ',
};

final _map = {
  for (final e in _plain.entries)
    for (final c in e.value.runes) c: e.key,
};

/// [s] as Search compares it: lower case and without accents, so "ψωνια" finds "Ψώνια" and "cafe" finds "Café".
String foldText(String s) {
  final low = s.toLowerCase();
  // Most text has no marks at all, and then lower case is all there is to do.
  var i = 0;
  while (i < low.length && low.codeUnitAt(i) < 0x80) {
    i++;
  }
  if (i == low.length) return low;
  final out = StringBuffer(low.substring(0, i));
  for (final c in low.substring(i).runes) {
    // Marks that stand on their own after the letter.
    if (c >= 0x300 && c <= 0x36f) continue;
    final plain = c < 0x80 ? null : _map[c];
    plain == null ? out.writeCharCode(c) : out.write(plain);
  }
  return out.toString();
}

final _gaps = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// The words of [s], folded.
List<String> foldWords(String s) => [
  for (final w in foldText(s).split(_gaps))
    if (w.isNotEmpty) w,
];
