import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'motion.dart';

/// A column whose rows come, go and change places in view: a new row opens up, a removed one closes behind it, and a
/// new order slides. Nothing plays when it is first built. Every child needs a key of its own.
class LiveColumn extends StatefulWidget {
  const LiveColumn({super.key, required this.children});
  final List<Widget> children;

  @override
  State<LiveColumn> createState() => _LiveColumnState();
}

class _LiveColumnState extends State<LiveColumn> {
  /// What is on screen: the children, and the rows that are on their way out where they were.
  late List<_Row> _rows = [for (final c in widget.children) _Row(c)];

  /// So much changed at once (a sync, another sort of list) that moving it would only be a blur.
  bool _bulk = false;
  static const _most = 12;

  @override
  void didUpdateWidget(LiveColumn old) {
    super.didUpdateWidget(old);
    final before = {for (final r in _rows) r.child.key: r};
    final now = {for (final c in widget.children) c.key};
    final gone = _rows.where((r) => !r.leaving && !now.contains(r.child.key)).length;
    final fresh = now.where((k) => !before.containsKey(k)).length;
    _bulk = gone + fresh > _most;

    // A row that leaves stays behind the one it was behind.
    final leaving = <Key?, List<_Row>>{};
    Key? last;
    for (final r in _rows) {
      if (now.contains(r.child.key)) {
        last = r.child.key;
      } else if (!_bulk && !Motion.reduced(context) && !r.folded) {
        (leaving[last] ??= []).add(r..leaving = true);
      }
    }
    _rows = [
      ...?leaving[null],
      for (final c in widget.children) ...[
        (before[c.key] ?? _Row(c, play: !_bulk))
          ..child = c
          ..leaving = false,
        ...?leaving[c.key],
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => Masonry(
    columns: 1,
    gap: 0,
    still: _bulk,
    children: [
      for (final r in _rows)
        _Live(
          key: r.child.key,
          row: r,
          leaving: r.leaving,
          onGone: () {
            if (mounted && r.leaving) setState(() => _rows = [..._rows]..remove(r));
          },
          child: r.child,
        ),
    ],
  );
}

class _Row {
  _Row(this.child, {this.play = false}) : assert(child.key != null, 'A row needs a key');
  Widget child;
  final bool play;
  bool leaving = false;

  /// It has no height left of itself, as after a swipe, so there is nothing to close.
  bool folded = false;
}

class _Live extends StatefulWidget {
  const _Live({super.key, required this.row, required this.leaving, required this.onGone, required this.child});
  final _Row row;
  final bool leaving;
  final VoidCallback onGone;
  final Widget child;

  @override
  State<_Live> createState() => _LiveState();
}

class _LiveState extends State<_Live> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: Motion.move, value: widget.row.play ? 0 : 1)
    ..addStatusListener((s) {
      if (s == AnimationStatus.dismissed && widget.leaving) widget.onGone();
    });
  late final _a = CurvedAnimation(parent: _c, curve: Motion.out, reverseCurve: Motion.out.flipped);

  @override
  void initState() {
    super.initState();
    if (widget.row.play) _c.forward();
  }

  @override
  void didUpdateWidget(_Live old) {
    super.didUpdateWidget(old);
    if (widget.leaving == old.leaving) return;
    widget.leaving ? _c.reverse() : _c.forward();
  }

  @override
  void dispose() {
    _a.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Fold(
    open: Motion.reduced(context) ? kAlwaysCompleteAnimation : _a,
    row: widget.row,
    child: FadeTransition(
      opacity: _a,
      child: IgnorePointer(
        ignoring: widget.leaving,
        child: ExcludeSemantics(
          excluding: widget.leaving,
          child: RepaintBoundary(child: widget.child),
        ),
      ),
    ),
  );
}

/// Takes a part of its child's height. The child is laid out once, at its own size.
class _Fold extends SingleChildRenderObjectWidget {
  const _Fold({required this.open, required this.row, required super.child});
  final Animation<double> open;
  final _Row row;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFold(open, row);

  @override
  void updateRenderObject(BuildContext context, _RenderFold r) => r
    ..open = open
    ..row = row;
}

class _RenderFold extends RenderProxyBox {
  _RenderFold(this._open, this.row);
  _Row row;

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
  }

  @override
  void detach() {
    _open.removeListener(markNeedsLayout);
    super.detach();
  }

  Size _part(Size full) => Size(full.width, full.height * _open.value);

  @override
  void performLayout() {
    child!.layout(constraints, parentUsesSize: true);
    row.folded = child!.size.height <= 2;
    size = constraints.constrain(_part(child!.size));
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(_part(child!.getDryLayout(constraints)));

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_open.value >= 1) return super.paint(context, offset);
    context.pushClipRect(needsCompositing, offset, Offset.zero & size, super.paint);
  }
}
