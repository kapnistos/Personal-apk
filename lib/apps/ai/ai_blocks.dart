import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// One laid-out answer the agent composed, drawn by the app from its own catalog.
///
/// The agent chooses the shape (a week's agenda, a few amounts, a checklist) and
/// fills it; the app owns how it looks, so a laid-out answer still reads as Ember.
class AgentBlock {
  const AgentBlock(this.kind, this.title, {this.days = const [], this.rows = const [], this.items = const []});

  /// agenda, rows or checklist.
  final String kind;
  final String title;
  final List<AgentDay> days;
  final List<AgentRow> rows;
  final List<AgentItem> items;

  static AgentBlock? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = '${j['kind'] ?? ''}';
    final title = '${j['title'] ?? ''}'.trim();
    if (title.isEmpty) return null;
    final days = [
      if (j['days'] is List)
        for (final d in j['days'] as List) ?AgentDay.fromJson(d),
    ];
    final rows = [
      if (j['rows'] is List)
        for (final r in j['rows'] as List) ?AgentRow.fromJson(r),
    ];
    final items = [
      if (j['items'] is List)
        for (final i in j['items'] as List) ?AgentItem.fromJson(i),
    ];
    final filled = switch (kind) {
      'agenda' => days.isNotEmpty,
      'rows' => rows.isNotEmpty,
      'checklist' => items.isNotEmpty,
      _ => false,
    };
    if (!filled) return null;
    return AgentBlock(kind, title, days: days, rows: rows, items: items);
  }

  Map<String, Object?> toJson() => {
    'kind': kind,
    'title': title,
    if (days.isNotEmpty) 'days': [for (final d in days) d.toJson()],
    if (rows.isNotEmpty) 'rows': [for (final r in rows) r.toJson()],
    if (items.isNotEmpty) 'items': [for (final i in items) i.toJson()],
  };
}

class AgentDay {
  const AgentDay(this.date, this.items);
  final String date;
  final List<AgentItem> items;

  static AgentDay? fromJson(Object? j) {
    if (j is! Map) return null;
    final date = '${j['date'] ?? ''}'.trim();
    if (date.isEmpty) return null;
    final items = [
      if (j['items'] is List)
        for (final i in j['items'] as List) ?AgentItem.fromJson(i),
    ];
    return items.isEmpty ? null : AgentDay(date, items);
  }

  Map<String, Object?> toJson() => {
    'date': date,
    'items': [for (final i in items) i.toJson()],
  };
}

class AgentItem {
  const AgentItem(this.title, {this.time = '', this.place = '', this.detail = '', this.done});
  final String title;
  final String time;
  final String place;
  final String detail;
  final bool? done;

  static AgentItem? fromJson(Object? j) {
    if (j is! Map) return null;
    final title = '${j['title'] ?? ''}'.trim();
    if (title.isEmpty) return null;
    return AgentItem(
      title,
      time: '${j['time'] ?? ''}'.trim(),
      place: '${j['place'] ?? ''}'.trim(),
      detail: '${j['detail'] ?? ''}'.trim(),
      done: j['done'] is bool ? j['done'] as bool : null,
    );
  }

  Map<String, Object?> toJson() => {
    'title': title,
    if (time.isNotEmpty) 'time': time,
    if (place.isNotEmpty) 'place': place,
    if (detail.isNotEmpty) 'detail': detail,
    if (done != null) 'done': done,
  };
}

class AgentRow {
  const AgentRow(this.label, this.value, {this.hint = ''});
  final String label;
  final String value;
  final String hint;

  static AgentRow? fromJson(Object? j) {
    if (j is! Map) return null;
    final label = '${j['label'] ?? ''}'.trim();
    final value = '${j['value'] ?? ''}'.trim();
    if (label.isEmpty || value.isEmpty) return null;
    return AgentRow(label, value, hint: '${j['hint'] ?? ''}'.trim());
  }

  Map<String, Object?> toJson() => {'label': label, 'value': value, if (hint.isNotEmpty) 'hint': hint};
}

/// All the blocks of one answer, in the order the agent laid them out.
class AgentBlocks extends StatelessWidget {
  const AgentBlocks({super.key, required this.blocks});
  final List<AgentBlock> blocks;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final b in blocks)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: _Block(block: b),
        ),
    ],
  );
}

class _Block extends StatelessWidget {
  const _Block({required this.block});
  final AgentBlock block;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.line),
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(block.title, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: p.muted)),
          const SizedBox(height: 6),
          switch (block.kind) {
            'agenda' => _Agenda(days: block.days),
            'rows' => _Rows(rows: block.rows),
            _ => _Checklist(items: block.items),
          },
        ],
      ),
    );
  }
}

class _Agenda extends StatelessWidget {
  const _Agenda({required this.days});
  final List<AgentDay> days;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final d in days) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 2),
            child: Text(d.date, style: Theme.of(context).textTheme.labelLarge),
          ),
          for (final item in d.items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (item.time.isNotEmpty)
                    SizedBox(
                      width: 92,
                      child: Text(
                        item.time,
                        style: TextStyle(
                          color: p.muted,
                          fontSize: 13,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 92),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        text: item.title,
                        children: [
                          if (item.place.isNotEmpty)
                            TextSpan(
                              text: '  ${item.place}',
                              style: TextStyle(color: p.muted),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

class _Rows extends StatelessWidget {
  const _Rows({required this.rows});
  final List<AgentRow> rows;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 7),
            decoration: BoxDecoration(
              border: i == 0 ? null : Border(top: BorderSide(color: p.line.withValues(alpha: 0.5))),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(rows[i].label),
                      if (rows[i].hint.isNotEmpty) Text(rows[i].hint, style: TextStyle(color: p.muted, fontSize: 12.5)),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  rows[i].value,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _Checklist extends StatelessWidget {
  const _Checklist({required this.items});
  final List<AgentItem> items;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in items)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2, right: 9),
                  child: Icon(
                    item.done == true ? Icons.check_circle_rounded : Icons.circle_outlined,
                    size: 17,
                    color: item.done == true ? p.muted : p.ink,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        style: item.done == true
                            ? TextStyle(color: p.muted, decoration: TextDecoration.lineThrough)
                            : null,
                      ),
                      if (item.detail.isNotEmpty) Text(item.detail, style: TextStyle(color: p.muted, fontSize: 12.5)),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
