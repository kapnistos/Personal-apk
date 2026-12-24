import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../core/theme.dart';

/// What an app wants on its card in the grid. A page says what to show, never how: Ember draws it, so every card
/// looks like the rest and a page cannot put anything else there. Everything is cut to a size that fits.
class MadeCard {
  const MadeCard({
    this.big = '',
    this.label = '',
    this.progress,
    this.bars = const [],
    this.cells = const [],
    this.rows = const [],
    this.photo,
    this.at,
    this.every = 0,
  });
  final String big;
  final String label;
  final double? progress;
  final List<double> bars;
  final List<({String top, String icon, String bottom})> cells;
  final List<({String text, String value, bool? done})> rows;

  /// A PNG, JPEG or WebP file.
  final Uint8List? photo;

  /// For an app that shows outside information: when it last got some, and how many minutes it goes between updates.
  /// Set by Ember, whatever the page says.
  final DateTime? at;
  final int every;

  MadeCard dated(DateTime? at, int every) => MadeCard(
    big: big,
    label: label,
    progress: progress,
    bars: bars,
    cells: cells,
    rows: rows,
    photo: photo,
    at: at,
    every: every,
  );

  /// It missed an update or more, so what it shows may no longer be true.
  bool staleAt(DateTime now) => at != null && every > 0 && now.difference(at!).inMinutes > 2 * every;

  static const maxPhoto = 150 * 1024;

  bool get isEmpty =>
      big.isEmpty &&
      label.isEmpty &&
      progress == null &&
      bars.isEmpty &&
      cells.isEmpty &&
      rows.isEmpty &&
      photo == null;

  static MadeCard? read(Object? raw) {
    if (raw is! Map) return null;
    String text(Object? v, int max) {
      final s = v is num || v is String ? '$v'.replaceAll(RegExp(r'\s+'), ' ').trim() : '';
      return s.characters.length > max ? '${s.characters.take(max - 1)}…' : s;
    }

    double? number(Object? v) {
      final n = v is num ? v.toDouble() : double.tryParse('$v');
      return n != null && n.isFinite ? n : null;
    }

    List<Map<Object?, Object?>> maps(Object? v, int max) =>
        v is List ? v.whereType<Map>().take(max).toList() : const [];
    final bars = raw['bars'] is List
        ? [for (final b in (raw['bars'] as List).take(14)) math.max(0.0, number(b) ?? 0)]
        : const <double>[];
    return MadeCard(
      big: text(raw['big'], 12),
      label: text(raw['label'], 32),
      progress: number(raw['progress'])?.clamp(0.0, 1.0),
      bars: bars.length > 1 && bars.any((b) => b > 0) ? bars : const [],
      cells: [
        for (final c in maps(raw['cells'], 5))
          (top: text(c['top'], 5), icon: text(c['icon'], 3), bottom: text(c['bottom'], 6)),
      ],
      rows: [
        for (final r in maps(raw['rows'], 3))
          if (text(r['text'], 60).isNotEmpty)
            (
              text: text(r['text'], 60),
              value: text(r['value'], 12),
              done: r['done'] is bool ? r['done']! as bool : null,
            ),
      ],
      photo: _photo(raw['image']),
      at: raw['at'] is int ? DateTime.fromMillisecondsSinceEpoch(raw['at']! as int) : null,
      every: raw['every'] is int ? raw['every']! as int : 0,
    );
  }

  static Uint8List? _photo(Object? v) {
    if (v is! String || v.length > maxPhoto * 4 ~/ 3 + 64) return null;
    final m = RegExp(r'^data:image/(png|jpeg|webp);base64,').firstMatch(v);
    if (m == null) return null;
    try {
      return base64Decode(v.substring(m.end));
    } catch (_) {
      return null;
    }
  }

  Map<String, Object?> toJson() => {
    if (big.isNotEmpty) 'big': big,
    if (label.isNotEmpty) 'label': label,
    'progress': ?progress,
    if (bars.isNotEmpty) 'bars': bars,
    if (cells.isNotEmpty)
      'cells': [
        for (final c in cells) {'top': c.top, 'icon': c.icon, 'bottom': c.bottom},
      ],
    if (rows.isNotEmpty)
      'rows': [
        for (final r in rows) {'text': r.text, if (r.value.isNotEmpty) 'value': r.value, 'done': ?r.done},
      ],
    if (photo != null) 'image': 'data:image/png;base64,${base64Encode(photo!)}',
    'at': ?at?.millisecondsSinceEpoch,
    if (every > 0) 'every': every,
  };
}

/// A card's contents, drawn small.
class CardPreview extends StatelessWidget {
  const CardPreview({super.key, required this.card, required this.color});
  final MadeCard card;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    // The app's own colour may be too dark or too pale for the card it sits on.
    final tint = Color.lerp(color, p.ink, dark ? 0.25 : 0.05)!;
    final track = Color.alphaBlend(tint.withValues(alpha: 0.16), p.raised);
    final small = TextStyle(fontSize: 12.5, color: p.muted, height: 1.25);
    final parts = <Widget>[
      if (card.photo != null)
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: AspectRatio(
            aspectRatio: 4 / 3,
            child: Image.memory(
              card.photo!,
              fit: BoxFit.cover,
              cacheWidth: 600,
              gaplessPlayback: true,
              excludeFromSemantics: true,
              errorBuilder: (_, _, _) => ColoredBox(color: track),
            ),
          ),
        ),
      if (card.big.isNotEmpty || card.label.isNotEmpty)
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (card.big.isNotEmpty)
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  card.big,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 30,
                    height: 1.15,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.6,
                    color: p.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            if (card.label.isNotEmpty) Text(card.label, maxLines: 2, overflow: TextOverflow.ellipsis, style: small),
          ],
        ),
      if (card.cells.isNotEmpty)
        Row(
          children: [
            for (final c in card.cells)
              Expanded(
                child: Column(
                  children: [
                    if (c.top.isNotEmpty) Text(c.top, maxLines: 1, softWrap: false, style: small),
                    if (c.icon.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Text(c.icon, maxLines: 1, softWrap: false, style: const TextStyle(fontSize: 19)),
                      ),
                    if (c.bottom.isNotEmpty)
                      Text(
                        c.bottom,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.ink),
                      ),
                  ],
                ),
              ),
          ],
        ),
      if (card.bars.isNotEmpty)
        SizedBox(
          height: 48,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final (i, b) in card.bars.indexed) ...[
                if (i > 0) const SizedBox(width: 3),
                Expanded(
                  child: FractionallySizedBox(
                    heightFactor: math.max(0.06, b / card.bars.reduce(math.max)),
                    alignment: Alignment.bottomCenter,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: i == card.bars.length - 1 ? tint : tint.withValues(alpha: 0.38),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      if (card.progress != null)
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(value: card.progress, minHeight: 7, color: tint, backgroundColor: track),
        ),
      if (card.rows.isNotEmpty)
        Column(
          children: [
            for (final (i, r) in card.rows.indexed)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : 6),
                child: Row(
                  children: [
                    if (r.done != null) ...[
                      Icon(
                        r.done! ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                        size: 15,
                        color: r.done! ? tint : p.muted,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Text(
                        r.text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, color: r.done ?? false ? p.muted : p.ink, height: 1.25),
                      ),
                    ),
                    if (r.value.isNotEmpty) ...[const SizedBox(width: 8), Text(r.value, maxLines: 1, style: small)],
                  ],
                ),
              ),
          ],
        ),
      if (card.staleAt(DateTime.now()))
        Text(
          'Last updated: ${relativeTime(card.at!)}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, color: p.muted, height: 1.25),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, w) in parts.indexed) ...[if (i > 0) const SizedBox(height: 10), w],
      ],
    );
  }
}
