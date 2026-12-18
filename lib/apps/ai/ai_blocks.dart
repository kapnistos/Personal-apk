import 'dart:convert';

import 'package:intl/intl.dart';

import '../../core/format.dart';

// The drawn parts of an answer: what a model may send and how it is read.
//
// The model picks a shape and fills it; the app owns how it looks (ai_block_view.dart). Everything here comes from
// a model, so reading it never throws: a field that makes no sense is left out, a part with nothing left in it is
// dropped, and every text and list has a limit.

/// The kinds the app can draw.
const agentBlockKinds = {
  'figures',
  'chart',
  'progress',
  'table',
  'agenda',
  'rows',
  'checklist',
  'steps',
  'compare',
  'choices',
  'form',
};

/// Most drawn parts under one answer.
const maxAgentBlocks = 4;

/// Any plain value as one line of at most [max] characters; a list or an object is no text.
String _text(Object? v, [int max = 120]) {
  if (v is! String && v is! num && v is! bool) return '';
  final t = '$v'.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.length <= max ? t : '${t.substring(0, max - 1).trimRight()}…';
}

/// A number, also when it came as text ("€1.234,50").
double? _number(Object? v) {
  if (v is num) return v.isFinite ? v.toDouble() : null;
  if (v is! String || !v.contains(RegExp(r'\d'))) return null;
  final n =
      double.tryParse(v.trim()) ??
      switch (parseMoney(v)) {
        final c? => c / 100,
        _ => null,
      };
  return n != null && n.isFinite ? n : null;
}

List<T> _list<T extends Object>(Object? v, T? Function(Object? j) read, [int max = 40]) => [
  if (v is List)
    for (final x in v.take(max)) ?read(x),
];

String? _word(Object? j) => switch (_text(j)) {
  '' => null,
  final t => t,
};

/// One of the owner's own things that an item stands for: "task:12", "event:7", "note:4" or "app:…".
class BlockRef {
  const BlockRef(this.kind, this.id);
  final String kind;
  final String id;

  int? get number => int.tryParse(id);

  static final _shape = RegExp(r'^(task|event|note|app)\s*[:#]\s*(\S.*)$');

  static BlockRef? parse(Object? v) {
    final m = _shape.firstMatch(_text(v, 80));
    if (m == null) return null;
    final r = BlockRef(m[1]!, m[2]!);
    return r.kind == 'app' || r.number != null ? r : null;
  }

  @override
  String toString() => '$kind:$id';
}

/// One drawn part of an answer.
class AgentBlock {
  const AgentBlock(
    this.kind,
    this.title, {
    this.days = const [],
    this.rows = const [],
    this.items = const [],
    this.unit = '',
    this.limit = false,
    this.chart,
    this.columns = const [],
    this.cells = const [],
    this.options = const [],
    this.fields = const [],
  });

  /// One of [agentBlockKinds].
  final String kind;
  final String title;

  /// agenda
  final List<AgentDay> days;

  /// figures, progress and rows
  final List<AgentRow> rows;

  /// checklist and steps
  final List<AgentItem> items;

  /// What chart and progress numbers are in: a currency ("EUR"), "%", "km", or nothing.
  final String unit;

  /// progress: the target is a most, not a goal, so going past it is bad.
  final bool limit;
  final AgentChart? chart;

  /// table
  final List<String> columns;
  final List<List<String>> cells;

  /// compare and choices
  final List<AgentOption> options;
  final List<AgentField> fields;

  static AgentBlock? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = _text(j['kind']);
    if (!agentBlockKinds.contains(kind)) return null;
    final rows = switch (kind) {
      'figures' => _list(j['rows'] ?? j['items'], AgentRow.fromJson, 4),
      'rows' => _list(j['rows'] ?? j['items'], AgentRow.fromJson),
      'progress' => [
        for (final r in _list(j['rows'] ?? j['items'], AgentRow.fromJson, 12))
          if (r.amount != null && (r.target ?? 0) > 0) r,
      ],
      _ => const <AgentRow>[],
    };
    final columns = kind == 'table' ? _list(j['columns'], (c) => _text(c, 40), 6) : const <String>[];
    final b = AgentBlock(
      kind,
      _text(j['title']),
      days: kind == 'agenda' ? _list(j['days'], AgentDay.fromJson, 31) : const [],
      rows: rows,
      items: kind == 'checklist' || kind == 'steps' ? _list(j['items'], AgentItem.fromJson) : const [],
      unit: _text(j['unit'], 12),
      limit: j['limit'] == true,
      chart: kind == 'chart' ? AgentChart.fromJson(j) : null,
      columns: columns,
      cells: columns.isEmpty ? const [] : _list(j['rows'], (r) => _cells(r, columns), 30),
      options: kind == 'compare' || kind == 'choices'
          ? _list(j['options'], AgentOption.fromJson, kind == 'compare' ? 3 : 6)
          : const [],
      fields: kind == 'form' ? _list(j['fields'], AgentField.fromJson, 8) : const [],
    );
    return b._filled ? b : null;
  }

  static List<String>? _cells(Object? r, List<String> columns) {
    final out = [
      for (final (i, c) in columns.indexed)
        _text(
          r is List
              ? r.elementAtOrNull(i)
              : r is Map
              ? r[c]
              : null,
          80,
        ),
    ];
    return out.every((c) => c.isEmpty) ? null : out;
  }

  bool get _filled => switch (kind) {
    'agenda' => days.isNotEmpty,
    'figures' || 'progress' || 'rows' => rows.isNotEmpty,
    'checklist' || 'steps' => items.isNotEmpty,
    'chart' => chart != null,
    'table' => cells.isNotEmpty,
    'form' => fields.isNotEmpty,
    _ => options.length >= 2,
  };

  Map<String, Object?> toJson() => {
    'kind': kind,
    if (title.isNotEmpty) 'title': title,
    if (unit.isNotEmpty) 'unit': unit,
    if (limit) 'limit': true,
    if (days.isNotEmpty) 'days': [for (final d in days) d.toJson()],
    if (rows.isNotEmpty) 'rows': [for (final r in rows) r.toJson()],
    if (items.isNotEmpty) 'items': [for (final i in items) i.toJson()],
    ...?chart?.toJson(),
    if (columns.isNotEmpty) 'columns': columns,
    if (cells.isNotEmpty) 'rows': cells,
    if (options.isNotEmpty) 'options': [for (final o in options) kind == 'choices' ? o.name : o.toJson()],
    if (fields.isNotEmpty) 'fields': [for (final f in fields) f.toJson()],
  };

  /// The same content as plain lines, for copying and for what the model sees of it later. [refs] keeps the ids.
  String asText({bool refs = false}) {
    String ref(BlockRef? r) => refs && r != null ? ' ($r)' : '';
    String join(Iterable<String> parts, [String by = ', ']) => parts.where((s) => s.isNotEmpty).join(by);
    String item(AgentItem i) =>
        '${join([i.time, i.title], ' ')}${ref(i.ref)}${i.done == true ? ' (done)' : ''}'
        '${i.place.isEmpty ? '' : ', ${i.place}'}${i.detail.isEmpty ? '' : ': ${i.detail}'}';
    return join([
      title,
      for (final d in days) ...[d.date, for (final i in d.items) '- ${item(i)}'],
      for (final r in rows)
        '${r.label}${ref(r.ref)}: ${kind == 'progress' ? '${unitText(r.amount!, unit)} of ${unitText(r.target!, unit)}' : join([r.value, r.change, r.hint])}',
      for (final (n, i) in items.indexed) '${kind == 'steps' ? '${n + 1}.' : '-'} ${item(i)}',
      if (chart case final c?)
        for (final (i, l) in c.labels.indexed)
          '$l: ${join([for (final s in c.series)
            if (s.values[i] case final v?) '${c.series.length > 1 ? '${s.name} ' : ''}${unitText(v, unit)}'])}',
      if (columns.isNotEmpty) columns.join(' | '),
      for (final r in cells) r.join(' | '),
      for (final o in options) '- ${join([o.name, o.value])}${o.points.isEmpty ? '' : ': ${o.points.join('; ')}'}',
      for (final f in fields) '- ${f.label}',
    ], '\n');
  }
}

/// What a drawn answer leaves in the conversation the model reads back: one short line a part, not the whole thing.
String drawnNote(List<AgentBlock> blocks) =>
    [for (final b in blocks) '$_notePrefix ${b.kind}. ${_text(b.asText(refs: true).replaceAll('\n', '; '), 260)}']
        .join('\n');
const _notePrefix = '[Drawn:';
final _noteLine = RegExp(r'^\[Drawn:.*$\n?', multiLine: true);

class AgentDay {
  const AgentDay(this.date, this.items);

  /// "2026-12-11", or any words for a day.
  final String date;
  final List<AgentItem> items;

  DateTime? get day => DateTime.tryParse(date);

  static AgentDay? fromJson(Object? j) {
    if (j is! Map) return null;
    final date = _text(j['date'], 40);
    final items = _list(j['items'], AgentItem.fromJson, 24);
    return date.isEmpty || items.isEmpty ? null : AgentDay(date, items);
  }

  Map<String, Object?> toJson() => {
    'date': date,
    'items': [for (final i in items) i.toJson()],
  };
}

class AgentItem {
  const AgentItem(this.title, {this.time = '', this.place = '', this.detail = '', this.done, this.ref});
  final String title;
  final String time;
  final String place;
  final String detail;
  final bool? done;
  final BlockRef? ref;

  static AgentItem? fromJson(Object? j) {
    if (j is! Map) return _word(j) == null ? null : AgentItem(_word(j)!);
    final title = _text(j['title']);
    if (title.isEmpty) return null;
    return AgentItem(
      title,
      time: _text(j['time'], 24),
      place: _text(j['place'], 80),
      detail: _text(j['detail'], 240),
      done: j['done'] is bool ? j['done'] as bool : null,
      ref: BlockRef.parse(j['ref']),
    );
  }

  Map<String, Object?> toJson() => {
    'title': title,
    if (time.isNotEmpty) 'time': time,
    if (place.isNotEmpty) 'place': place,
    if (detail.isNotEmpty) 'detail': detail,
    if (done != null) 'done': done,
    if (ref != null) 'ref': '$ref',
  };
}

class AgentRow {
  const AgentRow(this.label, this.value, {this.hint = '', this.change = '', this.good, this.target, this.ref});
  final String label;
  final String value;
  final String hint;

  /// figures: "-8%", and whether that is good news (null: neither).
  final String change;
  final bool? good;

  /// progress: what [value] is on its way to.
  final double? target;
  final BlockRef? ref;

  double? get amount => _number(value);

  static AgentRow? fromJson(Object? j) {
    if (j is! Map) return null;
    final label = _text(j['label']);
    final value = _text(j['value'], 60);
    if (label.isEmpty || value.isEmpty) return null;
    return AgentRow(
      label,
      value,
      hint: _text(j['hint'], 160),
      change: _text(j['change'], 24),
      good: j['good'] is bool ? j['good'] as bool : null,
      target: _number(j['target']),
      ref: BlockRef.parse(j['ref']),
    );
  }

  Map<String, Object?> toJson() => {
    'label': label,
    'value': value,
    if (hint.isNotEmpty) 'hint': hint,
    if (change.isNotEmpty) 'change': change,
    if (good != null) 'good': good,
    if (target != null) 'target': target,
    if (ref != null) 'ref': '$ref',
  };
}

class AgentSeries {
  const AgentSeries(this.name, this.values);
  final String name;

  /// One a label; null where there is none.
  final List<double?> values;
}

class AgentChart {
  const AgentChart(this.type, this.labels, this.series);

  /// bar, line or donut
  final String type;
  final List<String> labels;
  final List<AgentSeries> series;

  static const _maxPoints = 60;

  /// The same labels for every series, and no series without a single number.
  static AgentChart? fromJson(Map<Object?, Object?> j) {
    final type = switch (_text(j['type'])) {
      'line' => 'line',
      'donut' || 'pie' => 'donut',
      _ => 'bar',
    };
    final given = j['series'] is List ? (j['series'] as List).take(type == 'donut' ? 1 : 3) : [j];
    final read = [
      for (final s in given)
        if (s is Map && s['values'] is List)
          (_text(s['name'], 30), [for (final v in (s['values'] as List).take(_maxPoints)) _number(v)]),
    ]..removeWhere((s) => s.$2.every((v) => v == null));
    if (read.isEmpty) return null;
    var labels = j['labels'] is List ? [for (final l in j['labels'] as List) _text(l, 30)] : <String>[];
    final most = read.fold(0, (n, s) => s.$2.length > n ? s.$2.length : n);
    labels = [for (var i = 0; i < most; i++) labels.elementAtOrNull(i) ?? (labels.isEmpty ? '${i + 1}' : '')];
    final series = [
      for (final (name, values) in read) AgentSeries(name, [for (var i = 0; i < most; i++) values.elementAtOrNull(i)]),
    ];
    if (type != 'donut') return AgentChart(type, labels, series);

    // A ring only has room for parts of a whole: the small ones beyond six become one.
    final parts = [
      for (final (i, v) in series.single.values.indexed)
        if (v != null && v > 0) (labels[i], v),
    ];
    if (parts.isEmpty) return null;
    if (parts.length > 6) {
      parts.sort((a, b) => b.$2.compareTo(a.$2));
      final rest = parts.skip(5).fold(0.0, (a, x) => a + x.$2);
      parts
        ..length = 5
        ..add(('Other', rest));
    }
    return AgentChart(
      type,
      [for (final x in parts) x.$1],
      [
        AgentSeries(series.single.name, [for (final x in parts) x.$2]),
      ],
    );
  }

  Map<String, Object?> toJson() => {
    'type': type,
    'labels': labels,
    'series': [
      for (final s in series) {if (s.name.isNotEmpty) 'name': s.name, 'values': s.values},
    ],
  };
}

/// One way to go: an answer to tap, or a column of a comparison.
class AgentOption {
  const AgentOption(this.name, {this.value = '', this.points = const []});
  final String name;
  final String value;

  /// "+ cheap", "- far away", or plain.
  final List<String> points;

  static AgentOption? fromJson(Object? j) {
    final name = _text(j is Map ? j['name'] ?? j['label'] ?? j['title'] : j, 80);
    if (name.isEmpty) return null;
    return AgentOption(
      name,
      value: j is Map ? _text(j['value'], 40) : '',
      points: j is Map ? _list(j['points'], _word, 8) : const [],
    );
  }

  Map<String, Object?> toJson() => {
    'name': name,
    if (value.isNotEmpty) 'value': value,
    if (points.isNotEmpty) 'points': points,
  };
}

class AgentField {
  const AgentField(this.label, this.type, {this.options = const [], this.value = ''});
  final String label;

  /// text, number, date, toggle or pick
  final String type;
  final List<String> options;

  /// What it starts with.
  final String value;

  static AgentField? fromJson(Object? j) {
    if (j is! Map) return _word(j) == null ? null : AgentField(_word(j)!, 'text');
    final label = _text(j['label'], 60);
    if (label.isEmpty) return null;
    final options = _list(j['options'], _word, 8);
    final type = _text(j['type']);
    return AgentField(
      label,
      switch (type) {
        'number' || 'date' || 'toggle' => type,
        _ => options.length >= 2 ? 'pick' : 'text',
      },
      options: options,
      value: _text(j['value']),
    );
  }

  Map<String, Object?> toJson() => {
    'label': label,
    'type': type,
    if (options.isNotEmpty) 'options': options,
    if (value.isNotEmpty) 'value': value,
  };
}

/// An answer taken apart: the words, and what the app draws under them.
class SplitAnswer {
  const SplitAnswer(this.text, this.blocks, {this.pending = false, this.lost = false});
  final String text;
  final List<AgentBlock> blocks;

  /// A drawn part has started but is not all here yet.
  final bool pending;

  /// A drawn part came that could not be read.
  final bool lost;
}

final _fence = RegExp(r'^[ \t]*```[ \t]*(\w*)[ \t]*$', multiLine: true);

/// Takes the drawn parts (```ui … ```) out of [raw]. Works on a half-received answer too: with [partial], a part
/// that is still coming is [SplitAnswer.pending] and none of its JSON is in the text.
SplitAnswer splitAnswer(String raw, {bool partial = false}) {
  final src = raw
      .replaceAll('\r\n', '\n')
      .replaceAll(_noteLine, '')
      // All on one line: ```ui {…}```
      .replaceAll(RegExp(r'```ui[ \t]*(?=[\[{])'), '```ui\n')
      .replaceAll(RegExp(r'(?<=[\]}])[ \t]*```[ \t]*$', multiLine: true), '\n```');
  final text = StringBuffer();
  final blocks = <AgentBlock>[];
  var at = 0, pending = false, lost = false;
  while (true) {
    final open = _fence.allMatches(src, at).firstOrNull;
    if (open == null) break;
    text.write(src.substring(at, open.start));
    final close = _fence.allMatches(src, open.end).where((m) => m[1]!.isEmpty).firstOrNull;
    final body = src.substring(open.end, close?.start ?? src.length);
    final lang = open[1]!.toLowerCase();
    final ours = lang == 'ui';
    final maybe = ours || lang.isEmpty || lang == 'json';
    final found = maybe && (close != null || !partial) ? readBlocks(body) : null;
    if (found != null) {
      blocks.addAll(found);
    } else if (close == null && partial && maybe && (ours || _opensJson(body))) {
      pending = true;
    } else if (ours) {
      lost = true;
    } else {
      // Ordinary code stays in the text.
      text.write(src.substring(open.start, close?.end ?? src.length));
    }
    at = close?.end ?? src.length;
  }
  text.write(src.substring(at));
  var words = text.toString().replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  // The first backticks of a fence, before the rest of its line is here.
  if (partial) words = words.replaceFirst(RegExp(r'(^|\n)[ \t]*`{1,3}\w*$'), '').trimRight();
  return SplitAnswer(words, blocks.take(maxAgentBlocks).toList(), pending: pending, lost: lost);
}

bool _opensJson(String s) => s.trimLeft().startsWith(RegExp(r'[\[{]'));

/// The drawn parts in a piece of JSON: one, a list, or one a line. Null when there are none.
List<AgentBlock>? readBlocks(String json) {
  Object? decode(String s) {
    try {
      // A comma before a closing bracket is the usual slip.
      return jsonDecode(s.replaceAllMapped(RegExp(r',(\s*[\]}])'), (m) => m[1]!));
    } catch (_) {
      return null;
    }
  }

  final body = json.trim();
  if (!_opensJson(body)) return null;
  final whole = decode(body);
  final found = blocksFrom(
    whole ??
        [for (final line in body.split('\n').where(_opensJson)) decode(line.trim().replaceFirst(RegExp(r',$'), ''))],
  );
  return found.isEmpty ? null : found;
}

/// The same from JSON already read: what the agent on the computer sends under "ui".
List<AgentBlock> blocksFrom(Object? j) => [
  for (final b in (j is List ? j : [j]).take(maxAgentBlocks)) ?AgentBlock.fromJson(b),
];

const _symbols = {'€': 'EUR', r'$': 'USD', '£': 'GBP', '¥': 'JPY', '₹': 'INR'};
const _currencies = {
  ...{'EUR', 'USD', 'GBP', 'JPY', 'INR', 'CHF', 'SEK', 'NOK', 'DKK', 'PLN', 'CZK', 'HUF', 'RON', 'BGN', 'TRY'},
  ...{'CAD', 'AUD', 'NZD', 'CNY', 'KRW', 'BRL', 'MXN', 'ZAR', 'SGD', 'HKD'},
};

/// [v] as the reader sees it: "€412", "12.5 km", "80%". Money is dots while amounts are hidden.
String unitText(double v, String unit, {bool compact = false}) {
  final currency = _symbols[unit] ?? (_currencies.contains(unit.toUpperCase()) ? unit.toUpperCase() : null);
  if (currency != null) {
    if (hideMoneyAmounts) return '••••';
    final f = compact && v.abs() >= 10000
        ? NumberFormat.compactSimpleCurrency(name: currency)
        : NumberFormat.simpleCurrency(name: currency, decimalDigits: v == v.roundToDouble() ? 0 : 2);
    return f.format(v);
  }
  final n = (compact && v.abs() >= 10000 ? NumberFormat.compact() : NumberFormat('#,##0.##')).format(v);
  // An axis only has room for the number.
  return switch (unit) {
    '' => n,
    '%' || '°' || '°C' || '°F' => '$n$unit',
    _ => compact ? n : '$n $unit',
  };
}

const _sign = r'(?:[€$£¥₹₺₩]|\b(?:EUR|USD|GBP|CHF|SEK|NOK|DKK|PLN|CZK|HUF|RON|TRY|CAD|AUD|kr|zł|Kč)\b)';
const _amount = r'\d(?:[\d., ]*\d)?(?:[kKmM]\b)?';
final _money = RegExp('[-+]?$_sign\\s?[-+]?$_amount|[-+]?$_amount\\s?$_sign');

/// Words from a model as they may be shown: the amounts in them are dots while amounts are hidden.
String shownText(String s) => hideMoneyAmounts ? s.replaceAll(_money, '••••') : s;

/// What a chart shows, in words, for a screen reader in place of the drawing: its kind, then each series' points.
String chartDescription(AgentChart c, String unit, {String title = ''}) {
  final kind = switch (c.type) {
    'line' => 'Line chart',
    'donut' => 'Ring chart',
    _ => 'Bar chart',
  };
  final parts = [
    for (final s in c.series)
      [
        if (s.name.trim().isNotEmpty) '${s.name.trim()}:',
        [
          for (var i = 0; i < c.labels.length && i < s.values.length; i++)
            if (s.values[i] != null) '${c.labels[i]} ${unitText(s.values[i]!, unit)}',
        ].take(24).join(', '),
      ].join(' '),
  ];
  return [title.trim().isEmpty ? kind : '$kind, ${title.trim()}', ...parts].join('. ');
}
