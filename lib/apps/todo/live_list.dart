import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/motion.dart';
import '../../core/theme.dart';

/// One row of a [LiveList]: a heading, or a line in a card.
class LiveRow {
  const LiveRow({required this.id, required this.child, this.card});

  /// Tells the row apart from all others in the list, also when it moves.
  final Object id;
  final Widget child;

  /// The card the row is in. Rows of one card that follow each other are drawn as one, split by thin lines. Null for a
  /// row on the page itself.
  final Object? card;
}

/// What LiveColumn and GroupCard draw together, for a list that can be long: only the rows on screen are built. A new
/// row opens up, a removed one closes behind it, and one that changes places slides there. Nothing plays when the list
/// is first built, for rows out of sight, or when so much changes at once that it would only be a blur.
class LiveList extends StatefulWidget {
  const LiveList({super.key, required this.rows, this.indent = 16});
  final List<LiveRow> rows;

  /// Where the thin lines start.
  final double indent;

  @override
  State<LiveList> createState() => _LiveListState();
}

class _Item {
  _Item(this.row, {this.play = false});
  LiveRow row;

  /// Opens up when it is first built. Taken back after the frame it joined in, so scrolling to it later plays nothing.
  bool play;
  bool leaving = false;

  /// No height left of itself, as after a swipe, so there is nothing to close.
  bool folded = false;

  /// Where it was seen in the list when the rows around it changed places, until it is painted in its new one.
  double? from;
}

class _LiveListState extends State<LiveList> {
  static const _most = 12;

  late List<_Item> _items = [for (final r in widget.rows) _Item(r)];
  late Map<Object, int> _at = _places();

  /// The rows that are built now, by id.
  final _built = <Object, _LiveRowState>{};

  Map<Object, int> _places() => {for (final (i, r) in _items.indexed) r.row.id: i};

  @override
  void didUpdateWidget(LiveList old) {
    super.didUpdateWidget(old);
    final before = {for (final r in _items) r.row.id: r};
    final now = {for (final r in widget.rows) r.id};
    final gone = _items.where((r) => !r.leaving && !now.contains(r.row.id)).length;
    final fresh = now.where((id) => !before.containsKey(id)).length;
    final still = gone + fresh > _most || Motion.reduced(context);

    // A row that leaves stays behind the one it was behind. Nobody sees one leave that is not built.
    final leaving = <Object?, List<_Item>>{};
    Object? last;
    for (final r in _items) {
      if (now.contains(r.row.id)) {
        last = r.row.id;
      } else if (!still && !r.folded && _built.containsKey(r.row.id)) {
        (leaving[last] ??= []).add(r..leaving = true);
      }
    }
    // Rows that only make room for another are pushed along by it. Sliding is for a new order.
    final kept = [
      for (final r in _items)
        if (now.contains(r.row.id)) r.row.id,
    ];
    var k = 0;
    final sorted = widget.rows.any((r) => before.containsKey(r.id) && r.id != kept[k++]);
    if (sorted && !still) {
      for (final MapEntry(key: id, value: row) in _built.entries) {
        before[id]?.from = row.seenAt;
      }
    }
    _items = [
      ...?leaving[null],
      for (final r in widget.rows) ...[
        (before[r.id] ?? _Item(r, play: !still))
          ..row = r
          ..leaving = false,
        ...?leaving[r.id],
      ],
    ];
    _at = _places();
    if (fresh > 0 || sorted) {
      final items = _items;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final r in items) {
          r
            ..play = false
            ..from = null;
        }
      });
    }
  }

  void _drop(_Item item) {
    if (!mounted || !item.leaving || !_items.contains(item)) return;
    setState(() {
      _items = [..._items]..remove(item);
      _at = _places();
    });
  }

  @override
  Widget build(BuildContext context) => SliverList(
    delegate: SliverChildBuilderDelegate(
      (context, i) {
        final item = _items[i];
        final card = item.row.card;
        return _LiveRow(
          key: ValueKey(item.row.id),
          list: this,
          item: item,
          leaving: item.leaving,
          indent: widget.indent,
          card: card == null
              ? null
              : (
                  first: i == 0 || _items[i - 1].row.card != card,
                  last: i == _items.length - 1 || _items[i + 1].row.card != card,
                ),
          child: item.row.child,
        );
      },
      childCount: _items.length,
      findChildIndexCallback: (key) => _at[(key as ValueKey<Object>).value],
      addAutomaticKeepAlives: false,
      // Each row has its own, inside what moves it.
      addRepaintBoundaries: false,
      // Nothing may come between the list and the row, which reads its place from it.
      addSemanticIndexes: false,
    ),
  );
}

typedef _Edge = ({bool first, bool last});

class _LiveRow extends StatefulWidget {
  const _LiveRow({
    super.key,
    required this.list,
    required this.item,
    required this.leaving,
    required this.indent,
    required this.card,
    required this.child,
  });
  final _LiveListState list;
  final _Item item;
  final bool leaving;
  final double indent;
  final _Edge? card;
  final Widget child;

  @override
  State<_LiveRow> createState() => _LiveRowState();
}

class _LiveRowState extends State<_LiveRow> with TickerProviderStateMixin {
  late final _open = AnimationController(vsync: this, duration: Motion.move, value: widget.item.play ? 0 : 1)
    ..addStatusListener((s) {
      if (s == AnimationStatus.dismissed && widget.leaving) widget.list._drop(widget.item);
    });
  late final _a = CurvedAnimation(parent: _open, curve: Motion.out, reverseCurve: Motion.out.flipped);
  late final _slide = AnimationController(vsync: this, duration: Motion.move, value: 1);
  double? get seenAt => (context.findRenderObject() as _RenderPlaced?)?.seenAt;

  @override
  void initState() {
    super.initState();
    widget.list._built[widget.item.row.id] = this;
    if (widget.item.play) _open.forward();
  }

  @override
  void didUpdateWidget(_LiveRow old) {
    super.didUpdateWidget(old);
    if (widget.leaving == old.leaving) return;
    widget.leaving ? _open.reverse() : _open.forward();
  }

  @override
  void dispose() {
    final list = widget.list, item = widget.item;
    if (list._built[item.row.id] == this) list._built.remove(item.row.id);
    // Scrolled out of sight before it was closed.
    if (item.leaving) WidgetsBinding.instance.addPostFrameCallback((_) => list._drop(item));
    _a.dispose();
    _open.dispose();
    _slide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Placed(
    open: Motion.reduced(context) ? kAlwaysCompleteAnimation : _a,
    slide: _slide,
    item: widget.item,
    child: FadeTransition(
      opacity: _a,
      child: IgnorePointer(
        ignoring: widget.leaving,
        child: ExcludeSemantics(
          excluding: widget.leaving,
          child: RepaintBoundary(
            child: switch (widget.card) {
              null => widget.child,
              final card => _CardPart(card: card, indent: widget.indent, child: widget.child),
            },
          ),
        ),
      ),
    ),
  );
}

/// The part of a card that one row covers: rounded at the top of the first and at the bottom of the last.
class _CardPart extends StatelessWidget {
  const _CardPart({required this.card, required this.indent, required this.child});
  final _Edge card;
  final double indent;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    const round = Radius.circular(cardRadius);
    // The same widgets around every row, so one that becomes the first or the last keeps what it was doing.
    return CustomPaint(
      painter: _CardPainter(card, fill: p.surface),
      foregroundPainter: _CardPainter(card, line: p.line),
      child: ClipRRect(
        clipBehavior: card.first || card.last ? Clip.antiAlias : Clip.none,
        borderRadius: BorderRadius.vertical(
          top: card.first ? round : Radius.zero,
          bottom: card.last ? round : Radius.zero,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Visibility(
              visible: !card.first,
              child: Divider(height: 1, indent: indent, color: p.line),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

class _CardPainter extends CustomPainter {
  const _CardPainter(this.card, {this.fill, this.line});
  final _Edge card;
  final Color? fill;
  final Color? line;

  @override
  void paint(Canvas canvas, Size size) {
    const more = cardRadius * 2;
    final whole = Rect.fromLTRB(0, card.first ? 0 : -more, size.width, card.last ? size.height : size.height + more);
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    if (fill case final c?) {
      canvas.drawRRect(RRect.fromRectAndRadius(whole, const Radius.circular(cardRadius)), Paint()..color = c);
    }
    if (line case final c?) {
      RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(cardRadius),
        side: BorderSide(color: c),
      ).paint(canvas, whole);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CardPainter old) => old.card != card || old.fill != fill || old.line != line;

  // Only paint: a tap goes to the row.
  @override
  bool? hitTest(Offset position) => false;
}

/// Takes a part of its child's height, and slides it from where it was seen before.
class _Placed extends SingleChildRenderObjectWidget {
  const _Placed({required this.open, required this.slide, required this.item, required super.child});
  final Animation<double> open;
  final AnimationController slide;
  final _Item item;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPlaced(open, slide, item);

  @override
  void updateRenderObject(BuildContext context, _RenderPlaced r) {
    r
      ..open = open
      ..item = item;
    if (item.from != null) r.markNeedsPaint();
  }
}

class _RenderPlaced extends RenderProxyBox {
  _RenderPlaced(this._open, this._slide, this.item);
  _Item item;
  final AnimationController _slide;

  /// How far from its place the row was when the slide began.
  double _away = 0;
  bool _starting = false;

  Animation<double> _open;
  set open(Animation<double> v) {
    if (v == _open) return;
    if (attached) _open.removeListener(markNeedsLayout);
    _open = v;
    if (attached) _open.addListener(markNeedsLayout);
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _open.addListener(markNeedsLayout);
    _slide.addListener(_moved);
  }

  @override
  void detach() {
    _open.removeListener(markNeedsLayout);
    _slide.removeListener(_moved);
    super.detach();
  }

  void _moved() {
    // The controller also tells when it is started from inside a paint.
    if (!_starting) markNeedsPaint();
  }

  double? get _offset => switch (parentData) {
    final SliverMultiBoxAdaptorParentData d => d.layoutOffset,
    _ => null,
  };

  double get _shift => _slide.value >= 1 ? 0 : _away * (1 - Motion.out.transform(_slide.value));

  double? get seenAt => switch (_offset) {
    final at? => at + _shift,
    null => null,
  };

  Size _part(Size full) => Size(full.width, full.height * _open.value);

  @override
  void performLayout() {
    child!.layout(constraints, parentUsesSize: true);
    item.folded = child!.size.height <= 2;
    size = constraints.constrain(_part(child!.size));
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(_part(child!.getDryLayout(constraints)));

  @override
  void paint(PaintingContext context, Offset offset) {
    if ((item.from, _offset) case (final from?, final at?)) {
      item.from = null;
      if ((from - at).abs() > 0.5) {
        _away = from - at;
        _starting = true;
        _slide.forward(from: 0);
        _starting = false;
      }
    }
    final at = offset.translate(0, _shift);
    if (_open.value >= 1) return super.paint(context, at);
    context.pushClipRect(needsCompositing, at, Offset.zero & size, super.paint);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) => transform.translateByDouble(0, _shift, 0, 1);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      super.hitTest(result, position: position.translate(0, -_shift));
}
