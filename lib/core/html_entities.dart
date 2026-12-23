/// The named characters of HTML that turn up in mail and news. U+00A0 to U+00FF are named in order.
const _latin1 =
    'nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr '
    'deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest '
    'Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml '
    'ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig '
    'agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml '
    'eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml';

const _greekUpper = 'Alpha Beta Gamma Delta Epsilon Zeta Eta Theta Iota Kappa Lambda Mu Nu Xi Omicron Pi Rho';
const _greekUpperEnd = 'Sigma Tau Upsilon Phi Chi Psi Omega';
const _greekLower =
    'alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho '
    'sigmaf sigma tau upsilon phi chi psi omega';

Map<String, String> _run(String names, int first) {
  final all = names.split(' ');
  return {for (var i = 0; i < all.length; i++) all[i]: String.fromCharCode(first + i)};
}

final Map<String, String> _named = {
  ..._run(_latin1, 0xA0),
  ..._run(_greekUpper, 0x391),
  ..._run(_greekUpperEnd, 0x3A3),
  ..._run(_greekLower, 0x3B1),
  'nbsp': ' ',
  'shy': '',
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'euro': '€',
  'ndash': '–',
  'mdash': '—',
  'lsquo': '‘',
  'rsquo': '’',
  'sbquo': '‚',
  'ldquo': '“',
  'rdquo': '”',
  'bdquo': '„',
  'lsaquo': '‹',
  'rsaquo': '›',
  'hellip': '…',
  'bull': '•',
  'trade': '™',
  'permil': '‰',
  'dagger': '†',
  'Dagger': '‡',
  'prime': '′',
  'minus': '−',
  'ne': '≠',
  'le': '≤',
  'ge': '≥',
  'asymp': '≈',
  'infin': '∞',
  'larr': '←',
  'uarr': '↑',
  'rarr': '→',
  'darr': '↓',
  'check': '✓',
  'hearts': '♥',
  'OElig': 'Œ',
  'oelig': 'œ',
  'Scaron': 'Š',
  'scaron': 'š',
  'Zcaron': 'Ž',
  'zcaron': 'ž',
  'Yuml': 'Ÿ',
  'fnof': 'ƒ',
  'circ': 'ˆ',
  'tilde': '˜',
  'ensp': ' ',
  'emsp': ' ',
  'thinsp': ' ',
  'zwnj': '',
  'zwj': '\u200D',
  'lrm': '',
  'rlm': '',
};

/// What browsers show for &#128; to &#159;: old Windows characters, not the control codes of those numbers.
const _windows = [
  0x20AC, 0x81, 0x201A, 0x192, 0x201E, 0x2026, 0x2020, 0x2021, 0x2C6, 0x2030, 0x160, 0x2039, 0x152, 0x8D, 0x17D, //
  0x8F, 0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x2DC, 0x2122, 0x161, 0x203A, 0x153, 0x9D, //
  0x17E, 0x178,
];

final _entity = RegExp('&(?:#([0-9]+)|#[xX]([0-9a-fA-F]+)|([A-Za-z][A-Za-z0-9]*));');

/// Turns `&rsquo;`, `&#8217;` and `&#x2019;` into the character they stand for, each exactly once, so text that
/// spells out an entity (`&amp;lt;`) stays as it was written. Names it doesn't know stay; numbers that are no
/// character disappear.
String decodeEntities(String s) => !s.contains('&')
    ? s
    : s.replaceAllMapped(_entity, (m) {
        if (m[3] case final name?) return _named[name] ?? m[0]!;
        var code = m[1] != null ? int.tryParse(m[1]!) : int.tryParse(m[2]!, radix: 16);
        if (code == null || code <= 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) return '';
        if (code >= 0x80 && code <= 0x9F) code = _windows[code - 0x80];
        if (code == 0xA0) return ' ';
        if (code == 0xAD || code == 0x200C) return '';
        return String.fromCharCode(code);
      });
