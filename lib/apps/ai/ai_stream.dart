import 'dart:async';
import 'dart:convert';

import 'ai_blocks.dart' show splitAnswer;
import 'ai_service.dart' show AiException, AiReply;

// Answers that arrive while they are written: reading the providers' event streams, and the words to show so far.

/// Told the whole text of the answer so far, each time some more of it is here. Empty when a new part starts.
typedef AiTextSoFar = void Function(String text);

/// The answer stopped half way, by a lost connection or an error at the provider. What came is in [soFar].
class AiInterrupted extends AiException {
  const AiInterrupted(super.message, this.soFar);
  final AiReply soFar;

  static const dropped = 'The connection dropped, so this answer stops here.';
}

/// The `data:` parts of a server-sent event stream. Comments (`: OPENROUTER PROCESSING`) and event names are skipped:
/// the data says what it is.
Stream<String> sseData(Stream<List<int>> bytes) async* {
  final data = <String>[];
  await for (final line in bytes.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter())) {
    if (line.isEmpty) {
      if (data.isNotEmpty) yield data.join('\n');
      data.clear();
    } else if (line.startsWith('data:')) {
      data.add(line.startsWith('data: ') ? line.substring(6) : line.substring(5));
    }
  }
  if (data.isNotEmpty) yield data.join('\n');
}

/// Puts a streamed answer back together as the JSON the same call gives without streaming, so everything after it
/// (words, tool calls, tokens, cut off or not) reads one shape.
abstract class AnswerAssembler {
  factory AnswerAssembler({required bool anthropic}) => anthropic ? _AnthropicAssembler() : _OpenAiAssembler();

  /// The words so far.
  String get text;

  /// Anything of the answer has come: words, or the start of a tool call.
  bool get started;

  /// The provider said this is the end.
  bool get done;

  /// An error sent in the stream, as (HTTP-like status, error body).
  (int, String)? get error;

  /// Reads one `data:` part.
  void add(String data);

  Map<String, dynamic> get json;
}

Map<String, dynamic>? _map(String s) {
  try {
    final j = jsonDecode(s);
    return j is Map<String, dynamic> ? j : null;
  } catch (_) {
    return null;
  }
}

class _AnthropicAssembler implements AnswerAssembler {
  final _blocks = <int, Map<String, dynamic>>{};
  final _input = <int, StringBuffer>{};
  final _text = <int, StringBuffer>{};
  final _usage = <String, dynamic>{};
  String? _stop, _model;

  @override
  bool done = false;
  @override
  (int, String)? error;

  @override
  bool get started => _blocks.values.any((b) => b['type'] == 'tool_use') || _text.values.any((t) => t.isNotEmpty);

  @override
  String get text => [
    for (final e in _blocks.entries)
      if (e.value['type'] == 'text') '${_text[e.key]}',
  ].join();

  /// What each error type is as an HTTP status, from Anthropic's list of errors.
  static const _status = {
    'invalid_request_error': 400,
    'authentication_error': 401,
    'billing_error': 402,
    'permission_error': 403,
    'not_found_error': 404,
    'request_too_large': 413,
    'rate_limit_error': 429,
    'timeout_error': 504,
    'overloaded_error': 529,
  };

  @override
  void add(String data) {
    final e = _map(data);
    if (e == null) return;
    final i = (e['index'] as num?)?.toInt() ?? 0;
    void usage(Object? u) {
      // Later counts are totals, not additions.
      if (u is! Map) return;
      _usage.addAll({
        for (final x in u.entries)
          if (x.value != null) '${x.key}': x.value,
      });
    }

    switch (e['type']) {
      case 'message_start':
        final m = e['message'];
        if (m is Map) {
          _model = m['model'] as String?;
          usage(m['usage']);
        }
      case 'content_block_start':
        final b = e['content_block'];
        if (b is! Map) return;
        _blocks[i] = {...b.cast<String, dynamic>()};
        _text[i] = StringBuffer(b['text'] is String ? b['text'] as String : '');
      case 'content_block_delta':
        final d = e['delta'], b = _blocks[i];
        if (d is! Map || b == null) return;
        switch (d['type']) {
          case 'text_delta':
            _text[i]!.write(d['text'] ?? '');
          case 'input_json_delta':
            (_input[i] ??= StringBuffer()).write(d['partial_json'] ?? '');
          case 'thinking_delta':
            b['thinking'] = '${b['thinking'] ?? ''}${d['thinking'] ?? ''}';
          case 'signature_delta':
            b['signature'] = '${b['signature'] ?? ''}${d['signature'] ?? ''}';
        }
      case 'message_delta':
        final d = e['delta'];
        if (d is Map && d['stop_reason'] is String) _stop = d['stop_reason'] as String;
        usage(e['usage']);
      case 'message_stop':
        done = true;
      case 'error':
        final err = e['error'];
        error = (_status[err is Map ? err['type'] : null] ?? 500, jsonEncode({'error': err}));
    }
  }

  @override
  Map<String, dynamic> get json => {
    'model': _model,
    'content': [
      for (final e in _blocks.entries)
        switch (e.value['type']) {
          'text' => {...e.value, 'text': '${_text[e.key]}'},
          // The arguments are whole only when the model stopped to have its tools run.
          'tool_use' => {...e.value, 'input': _map('${_input[e.key] ?? ''}') ?? e.value['input'] ?? const {}},
          _ => e.value,
        },
    ],
    'stop_reason': _stop,
    'usage': _usage,
  };
}

class _OpenAiAssembler implements AnswerAssembler {
  final _text = StringBuffer(), _reasoning = StringBuffer();
  final _calls = <({String? id, StringBuffer name, StringBuffer args})>[];
  final _slots = <int, int>{};
  Map<String, dynamic>? _usage;
  String? _finish, _model;
  bool _end = false;

  @override
  (int, String)? error;

  @override
  bool get started => _text.isNotEmpty || _calls.isNotEmpty;
  @override
  bool get done => _end || _finish != null;

  /// Usage comes after the last word, so reading goes on until this.
  bool get closed => _end;
  @override
  String get text => '$_text';

  static String _words(Object? content) => switch (content) {
    final String s => s,
    // Some models send content as parts, as they do without streaming.
    final List l => l.map((p) => p is Map && p['text'] is String ? p['text'] as String : '').join(),
    _ => '',
  };

  @override
  void add(String data) {
    if (data.trim() == '[DONE]') {
      _end = true;
      return;
    }
    final j = _map(data);
    if (j == null) return;
    if (j['usage'] is Map) _usage = (j['usage'] as Map).cast<String, dynamic>();
    if (j['model'] is String) _model ??= j['model'] as String;
    final choices = j['choices'];
    final c = choices is List && choices.isNotEmpty && choices.first is Map ? choices.first as Map : null;
    final err = j['error'] ?? c?['error'];
    if (err != null) {
      final code = err is Map && err['code'] is num ? (err['code'] as num).toInt() : 502;
      error = (code, jsonEncode({'error': err}));
      return;
    }
    if (c == null) return;
    if (c['finish_reason'] is String) _finish = c['finish_reason'] as String;
    final d = c['delta'];
    if (d is! Map) return;
    _text.write(_words(d['content']));
    if (d['reasoning_content'] is String) _reasoning.write(d['reasoning_content']);
    for (final t in d['tool_calls'] is List ? d['tool_calls'] as List : const []) {
      if (t is! Map) continue;
      final f = t['function'] is Map ? t['function'] as Map : const {};
      final id = t['id'] is String && (t['id'] as String).isNotEmpty ? t['id'] as String : null;
      final index = (t['index'] as num?)?.toInt() ?? (id == null ? (_calls.length - 1).clamp(0, 999) : _calls.length);
      var slot = _slots[index];
      // Some servers number every call 0; a new id is a new call all the same.
      if (slot == null || (id != null && _calls[slot].id != null && _calls[slot].id != id)) {
        _calls.add((id: id, name: StringBuffer(), args: StringBuffer()));
        slot = _slots[index] = _calls.length - 1;
      }
      final call = _calls[slot];
      if (f['name'] is String && call.name.isEmpty) call.name.write(f['name']);
      final args = f['arguments'];
      call.args.write(args is Map ? jsonEncode(args) : args ?? '');
    }
  }

  @override
  Map<String, dynamic> get json => {
    'model': _model,
    'choices': [
      {
        'message': {
          'role': 'assistant',
          'content': _text.isEmpty && _calls.isNotEmpty ? null : '$_text',
          if (_reasoning.isNotEmpty) 'reasoning_content': '$_reasoning',
          if (_calls.isNotEmpty)
            'tool_calls': [
              for (final (i, c) in _calls.indexed)
                {
                  'id': c.id ?? 'call_$i',
                  'type': 'function',
                  'function': {'name': '${c.name}', 'arguments': '${c.args}'},
                },
            ],
        },
        'finish_reason': _finish,
      },
    ],
    'usage': _usage ?? const <String, dynamic>{},
  };
}

/// Feeds [bytes] to [into], telling [onText] about new words, until the answer is over. Returns whether it was whole:
/// false when the connection closed or broke before the end. Throws [TimeoutException] after [quiet] without a byte.
Future<bool> readAnswer(
  Stream<List<int>> bytes,
  AnswerAssembler into, {
  required Duration quiet,
  AiTextSoFar? onText,
}) async {
  var shown = 0;
  try {
    await for (final data in sseData(bytes.timeout(quiet))) {
      into.add(data);
      if (into.error != null) return false;
      final text = into.text;
      if (text.length != shown) {
        shown = text.length;
        onText?.call(text);
      }
      if (into is _OpenAiAssembler ? into.closed : into.done) return true;
    }
  } on TimeoutException {
    if (!into.done) rethrow;
  } catch (_) {
    // A socket error. An answer that had already ended only misses its token counts.
  }
  return into.done;
}

final _switchMark = RegExp(r'\[switch:[^\]]*\]|\[(s(w(i(t(c(h(:[^\]]*)?)?)?)?)?)?)?$', caseSensitive: false);
final _jsonReply = RegExp(r'\{\s*"reply"\s*:\s*"');

/// The words to show while [raw] is still being written: no JSON around them, no half-received drawing, and no stray
/// stars from bold text that has not closed yet.
String wordsSoFar(String raw) {
  var text = raw;
  final reply = _jsonReply.firstMatch(raw) ?? RegExp(r'"reply"\s*:\s*"').firstMatch(_startsJson(raw) ? raw : '');
  if (reply != null) {
    text = _jsonString(raw, reply.end);
  } else if (_startsJson(raw)) {
    return '';
  }
  var words = splitAnswer(text, partial: true).text;
  // A line in brackets may turn out to be a note to the model, which is never shown.
  words = words.replaceFirst(RegExp(r'(^|\n)\[[^\]\n]*$'), '');
  // Nor is the mark that becomes a button to an AI switch, wherever it stands.
  words = words.replaceAll(_switchMark, '').trimRight();
  final last = words.substring(words.lastIndexOf('\n') + 1);
  if ('**'.allMatches(last).length.isOdd) {
    words = last.endsWith('**') ? words.substring(0, words.length - 2).trimRight() : '$words**';
  }
  return words;
}

bool _startsJson(String s) => RegExp(r'^\s*(```\w*\s*)?\{').hasMatch(s);

/// The JSON string starting at [from], as far as it is here.
String _jsonString(String s, int from) {
  var end = from;
  while (end < s.length && s[end] != '"') {
    if (s[end] == r'\') {
      final long = end + 1 < s.length && s[end + 1] == 'u' ? 6 : 2;
      if (end + long > s.length) break;
      end += long;
    } else {
      end++;
    }
  }
  try {
    return jsonDecode('"${s.substring(from, end).replaceAll('\n', r'\n')}"') as String;
  } catch (_) {
    return '';
  }
}
