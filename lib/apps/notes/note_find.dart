import 'package:flutter/material.dart';

import '../../core/fold.dart';
import '../../core/theme.dart';

/// Every place in [text] where [query] stands, looked for the way Search does: without capitals and accents.
List<TextRange> findInText(String text, String query) {
  final want = foldText(query);
  if (want.trim().isEmpty) return const [];
  // Folding can make a letter longer or drop a mark, so each folded letter remembers which ones it came from.
  final folded = StringBuffer();
  final from = <int>[], to = <int>[];
  var at = 0;
  for (final rune in text.runes) {
    final next = at + (rune > 0xffff ? 2 : 1);
    final plain = foldText(String.fromCharCode(rune));
    folded.write(plain);
    for (var i = 0; i < plain.length; i++) {
      from.add(at);
      to.add(next);
    }
    at = next;
  }
  final all = folded.toString();
  final out = <TextRange>[];
  for (var i = all.indexOf(want); i >= 0; i = all.indexOf(want, i + want.length)) {
    out.add(TextRange(start: from[i], end: to[i + want.length - 1]));
  }
  return out;
}

/// The text of a note, with the places marked where something looked for stands.
class NoteText extends TextEditingController {
  NoteText({super.text});

  String _query = '';
  String get query => _query;

  int _current = 0;

  /// Which of [matches] is being looked at.
  int get current => matches.isEmpty ? 0 : _current.clamp(0, matches.length - 1);

  (String, String)? _for;
  List<TextRange> _matches = const [];

  List<TextRange> get matches {
    if (_query.isEmpty) return const [];
    if (_for != (text, _query)) {
      _for = (text, _query);
      _matches = findInText(text, _query);
    }
    return _matches;
  }

  /// Looks for [query] and stops at the first place at or after [from].
  void find(String query, {int from = 0}) {
    if (query == _query) return;
    _query = query;
    final i = matches.indexWhere((m) => m.start >= from);
    _current = i < 0 ? 0 : i;
    notifyListeners();
  }

  /// To the next place, or the one before, and round at the end.
  void step(int by) {
    if (matches.isEmpty) return;
    _current = (current + by) % matches.length;
    notifyListeners();
  }

  /// Marking thousands of places ("e" in a book) is slow and says nothing, so only those around the current one are.
  static const _around = 150;

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final found = matches;
    if (found.isEmpty) return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    final p = Palette.of(context);
    final here = current;
    final spans = <TextSpan>[];
    var at = 0;
    for (var i = here < _around ? 0 : here - _around; i < found.length && i <= here + _around; i++) {
      final m = found[i];
      spans
        ..add(TextSpan(text: text.substring(at, m.start)))
        ..add(
          TextSpan(
            text: text.substring(m.start, m.end),
            style: i == here
                ? TextStyle(backgroundColor: p.accent, color: p.onAccent)
                : TextStyle(backgroundColor: p.accent.withValues(alpha: 0.25)),
          ),
        );
      at = m.end;
    }
    spans.add(TextSpan(text: text.substring(at)));
    return TextSpan(style: style, children: spans);
  }
}

/// The line above a note while something is looked for in it.
class NoteFindBar extends StatefulWidget {
  const NoteFindBar({super.key, required this.text, required this.onShow, required this.onClose});
  final NoteText text;

  /// Another place is the current one now: bring it into view.
  final VoidCallback onShow;
  final VoidCallback onClose;

  @override
  State<NoteFindBar> createState() => _NoteFindBarState();
}

class _NoteFindBarState extends State<NoteFindBar> {
  final _field = TextEditingController();
  final _focus = FocusNode();

  @override
  void dispose() {
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _step(int by) {
    widget.text.step(by);
    widget.onShow();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      child: ListenableBuilder(
        listenable: widget.text,
        builder: (context, _) {
          final n = widget.text.matches.length;
          return Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _field,
                  focusNode: _focus,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Find in this note',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIconConstraints: const BoxConstraints(),
                    suffixIcon: widget.text.query.trim().isEmpty
                        ? null
                        : Padding(
                            padding: const EdgeInsets.only(right: 12),
                            child: Text(
                              n == 0 ? 'Not found' : '${widget.text.current + 1} of $n',
                              style: TextStyle(color: p.muted, fontSize: 13),
                            ),
                          ),
                  ),
                  onChanged: (v) {
                    widget.text.find(v);
                    widget.onShow();
                  },
                  // Enter goes on to the next one and stays here.
                  onEditingComplete: () => _step(1),
                ),
              ),
              IconButton(
                tooltip: 'Previous',
                icon: const Icon(Icons.keyboard_arrow_up_rounded),
                onPressed: n < 2 ? null : () => _step(-1),
              ),
              IconButton(
                tooltip: 'Next',
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
                onPressed: n < 2 ? null : () => _step(1),
              ),
              IconButton(tooltip: 'Stop finding', icon: const Icon(Icons.close_rounded), onPressed: widget.onClose),
            ],
          );
        },
      ),
    );
  }
}
