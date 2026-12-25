import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent, SwipeEdge;

import 'theme.dart';

/// One set of timings, so things that move together read as one. Motion here answers a tap or shows where something
/// went; nothing moves only because it looks nice, and nothing but a sheet takes longer than [page].
abstract final class Motion {
  /// For what appears, leaves or answers a finger: fast at once, then settles.
  static const out = Cubic(0.23, 1, 0.32, 1);

  /// For a page or a sheet coming in. What leaves uses it too, from its fast end: [Curve.flipped] where the value runs
  /// back to nothing.
  static const sheet = Cubic(0.32, 0.72, 0, 1);

  static const press = Duration(milliseconds: 160);
  static const swap = Duration(milliseconds: 200);
  static const move = Duration(milliseconds: 280);
  static const page = Duration(milliseconds: 340);
  static const pageBack = Duration(milliseconds: 260);
  static const sheetIn = Duration(milliseconds: 400);
  static const sheetOut = Duration(milliseconds: 260);

  /// For what a finger moves or may turn round: it keeps the speed it has and settles without a bounce.
  static final spring = SpringDescription.withDurationAndBounce(duration: const Duration(milliseconds: 300));

  /// The owner asked the phone for less motion: fades stay, movement goes.
  static bool reduced(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;
}

/// Crossfades its child when the child's key changes, with the new one growing a touch into place.
class SwapFade extends StatelessWidget {
  const SwapFade({super.key, required this.child, this.alignment = Alignment.center, this.scale = 0.95});
  final Widget child;
  final Alignment alignment;

  /// How small the new one starts. 1 only fades, for something as large as a page.
  final double scale;

  @override
  Widget build(BuildContext context) {
    final still = Motion.reduced(context);
    return AnimatedSwitcher(
      duration: Motion.swap,
      switchInCurve: Motion.out,
      switchOutCurve: Motion.out.flipped,
      layoutBuilder: (now, before) => Stack(alignment: alignment, children: [...before, ?now]),
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: still || scale == 1
            ? child
            : ScaleTransition(
                scale: Tween(begin: scale, end: 1.0).animate(a),
                alignment: alignment,
                child: child,
              ),
      ),
      child: child,
    );
  }
}

/// Fades and grows its child in once, when [play] is set as it is first built.
class Appear extends StatefulWidget {
  const Appear({super.key, required this.child, this.play = true});
  final Widget child;
  final bool play;

  @override
  State<Appear> createState() => _AppearState();
}

class _AppearState extends State<Appear> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: Motion.move, value: widget.play ? 0 : 1);
  late final _a = CurvedAnimation(parent: _c, curve: Motion.out);

  @override
  void initState() {
    super.initState();
    if (widget.play) _c.forward();
  }

  @override
  void dispose() {
    _a.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _a,
    child: Motion.reduced(context)
        ? widget.child
        : ScaleTransition(scale: Tween(begin: 0.95, end: 1.0).animate(_a), child: widget.child),
  );
}

/// Follows [to] on a spring. A new [to] halfway goes on from where it is, at the speed it has.
class Glide extends StatefulWidget {
  const Glide({super.key, required this.to, required this.builder, this.child});
  final double to;
  final ValueWidgetBuilder<double> builder;
  final Widget? child;

  @override
  State<Glide> createState() => _GlideState();
}

class _GlideState extends State<Glide> with SingleTickerProviderStateMixin {
  late final _c = AnimationController.unbounded(vsync: this, value: widget.to);

  @override
  void didUpdateWidget(Glide old) {
    super.didUpdateWidget(old);
    if (widget.to == old.to) return;
    if (Motion.reduced(context)) {
      _c.value = widget.to;
    } else {
      _c.animateWith(SpringSimulation(Motion.spring, _c.value, widget.to, _c.velocity, snapToEnd: true));
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    child: widget.child,
    builder: (context, child) => widget.builder(context, _c.value, child),
  );
}

/// Opens and closes room for its child as that grows and shrinks. It lays out what is around it on every frame, so
/// only for something small that others really have to move for.
class MakeRoom extends StatelessWidget {
  const MakeRoom({super.key, required this.child, this.alignment = Alignment.topCenter});
  final Widget child;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) => AnimatedSize(
    duration: Motion.reduced(context) ? Duration.zero : Motion.move,
    curve: Motion.out,
    alignment: alignment,
    child: child,
  );
}

/// Fades its child slowly out and in while something goes on.
class Breathe extends StatefulWidget {
  const Breathe({super.key, required this.child});
  final Widget child;

  @override
  State<Breathe> createState() => _BreatheState();
}

class _BreatheState extends State<Breathe> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  late final _a = Tween(begin: 1.0, end: 0.4).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    Motion.reduced(context)
        ? (_c
            ..stop()
            ..value = 0)
        : _c.repeat(reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(opacity: _a, child: widget.child);
}

/// Columns of cards of any height, each card going to the shortest column. When the order or a height changes, the
/// cards slide from where they are to where they belong, also in the middle of an earlier slide.
class Masonry extends StatefulWidget {
  const Masonry({super.key, required this.columns, this.gap = 12, this.still = false, required this.children});
  final int columns;
  final double gap;

  /// Puts the cards in their places at once.
  final bool still;

  /// Give each child a key, so it keeps its place in memory when the order changes.
  final List<Widget> children;

  @override
  State<Masonry> createState() => _MasonryState();
}

class _MasonryState extends State<Masonry> with SingleTickerProviderStateMixin {
  @override
  Widget build(BuildContext context) => _Masonry(
    columns: widget.columns,
    gap: widget.gap,
    vsync: this,
    still: widget.still || Motion.reduced(context),
    children: widget.children,
  );
}

class _Masonry extends MultiChildRenderObjectWidget {
  const _Masonry({
    required this.columns,
    required this.gap,
    required this.vsync,
    required this.still,
    required super.children,
  });
  final int columns;
  final double gap;
  final TickerProvider vsync;
  final bool still;

  @override
  RenderMasonry createRenderObject(BuildContext context) =>
      RenderMasonry(columns: columns, gap: gap, vsync: vsync, still: still);

  @override
  void updateRenderObject(BuildContext context, RenderMasonry r) => r
    ..columns = columns
    ..gap = gap
    ..still = still;
}

class MasonryParentData extends ContainerBoxParentData<RenderBox> {
  /// Where the card was when the last move began. [offset] is where it belongs. Null until it was first placed.
  Offset? from;
}

class RenderMasonry extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, MasonryParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, MasonryParentData> {
  RenderMasonry({required this._columns, required this._gap, required TickerProvider vsync, required this.still}) {
    _c = AnimationController(vsync: vsync, duration: Motion.move, value: 1)
      ..addListener(() {
        // The controller also tells when it is started from inside a layout, where the paint is coming anyway.
        if (!_placing) markNeedsPaint();
      });
  }

  late final AnimationController _c;
  bool _placing = false;
  List<RenderBox> _order = const [];
  double? _lastWidth;
  bool still;

  int _columns;
  set columns(int v) {
    if (v == _columns) return;
    _columns = v;
    markNeedsLayout();
  }

  double _gap;
  set gap(double v) {
    if (v == _gap) return;
    _gap = v;
    markNeedsLayout();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! MasonryParentData) child.parentData = MasonryParentData();
  }

  Offset _at(MasonryParentData d) {
    final from = d.from;
    return from == null || _c.value >= 1 ? d.offset : Offset.lerp(from, d.offset, Motion.out.transform(_c.value))!;
  }

  (double, double) _measure(double max) {
    final n = math.max(1, _columns);
    return ((max - _gap * (n - 1)) / n, max);
  }

  @override
  double computeMinIntrinsicWidth(double height) => 0;

  @override
  double computeMaxIntrinsicWidth(double height) => double.infinity;

  Size _place(BoxConstraints constraints, Size Function(RenderBox, BoxConstraints) size, {bool dry = false}) {
    final (w, max) = _measure(constraints.maxWidth);
    final ends = List.filled(math.max(1, _columns), 0.0);
    final each = BoxConstraints.tightFor(width: w);
    final same = _lastWidth == constraints.maxWidth;
    final places = <(MasonryParentData, Offset)>[];
    for (var child = firstChild; child != null; child = childAfter(child)) {
      final h = size(child, each).height;
      // A column must be clearly shorter to be chosen, so equal cards fill from the left.
      var col = 0;
      for (var i = 1; i < ends.length; i++) {
        if (ends[i] < ends[col] - 0.5) col = i;
      }
      places.add((child.parentData! as MasonryParentData, Offset(col * (w + _gap), ends[col])));
      ends[col] += h + _gap;
    }
    final height = ends.reduce(math.max);
    final result = constraints.constrain(Size(max, math.max(0, height - _gap)));
    if (dry) return result;
    // A card that only got taller pushes the ones below it along as it grows. Sliding is for a card that changed
    // places: a new order, or another column.
    final order = getChildrenAsList();
    final sorted = !listEquals(order, _order);
    _order = order;
    final moved =
        same &&
        !still &&
        places.any((p) => p.$1.from != null && (sorted ? p.$1.offset != p.$2 : p.$1.offset.dx != p.$2.dx));
    for (final (d, to) in places) {
      // From where it is seen now, also halfway an earlier move. A new card starts in its place.
      if (d.from == null || !same || still) {
        d.from = to;
      } else if (moved) {
        d.from = _at(d);
      }
    }
    for (final (d, to) in places) {
      d.offset = to;
    }
    _lastWidth = constraints.maxWidth;
    if (moved) {
      _placing = true;
      _c.forward(from: 0);
      _placing = false;
    }
    return result;
  }

  @override
  void performLayout() {
    size = _place(constraints, (c, b) {
      c.layout(b, parentUsesSize: true);
      return c.size;
    });
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => _place(constraints, (c, b) => c.getDryLayout(b), dry: true);

  @override
  void paint(PaintingContext context, Offset offset) {
    for (var child = firstChild; child != null; child = childAfter(child)) {
      context.paintChild(child, offset + _at(child.parentData! as MasonryParentData));
    }
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final at = _at(child.parentData! as MasonryParentData);
    transform.translateByDouble(at.dx, at.dy, 0, 1);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (var child = lastChild; child != null; child = childBefore(child)) {
      final c = child;
      final hit = result.addWithPaintOffset(
        offset: _at(c.parentData! as MasonryParentData),
        position: position,
        hitTest: (r, at) => c.hitTest(r, position: at),
      );
      if (hit) return true;
    }
    return false;
  }
}

/// Opens a page from the card it belongs to. An iPhone keeps its own transition, which the swipe back is part of.
Future<T?> openFromCard<T>(BuildContext card, WidgetBuilder page) => Navigator.of(card).push<T>(
  Theme.of(card).platform == TargetPlatform.iOS
      ? MaterialPageRoute(builder: page)
      : CardRoute(card: card, builder: page),
);

/// Opens a page out of the card that was tapped and, on the way back, returns it to that card, wherever it is by then.
class CardRoute<T> extends PageRoute<T> {
  CardRoute({required this.card, required this.builder, this.radius = 22}) : _start = _rectOf(card);

  /// The card's own context.
  final BuildContext card;
  final WidgetBuilder builder;
  final double radius;
  final Rect? _start;

  static Rect? _rectOf(BuildContext c) {
    if (!c.mounted) return null;
    final box = c.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;
  @override
  bool get maintainState => true;
  @override
  Duration get transitionDuration => Motion.page;
  @override
  Duration get reverseTransitionDuration => Motion.pageBack;

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) =>
      Semantics(scopesRoute: true, explicitChildNodes: true, child: RepaintBoundary(child: builder(context)));

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (Motion.reduced(context)) return FadeTransition(opacity: animation, child: child);
    final p = Palette.of(context);
    return _Flight(
      route: this,
      animation: animation,
      radius: radius,
      from: (full, leaving) =>
          (leaving ? _rectOf(card) : null) ??
          _start ??
          Rect.fromCenter(center: full.center, width: full.width * 0.9, height: full.height * 0.9),
      // The card itself is solid almost at once, and what is on it follows. Two see-through pages over each other
      // would be a mess.
      look: (t) {
        final fade = const Interval(0.35, 0.93).transform(t);
        return (
          solid: const Interval(0, 0.35).transform(t),
          fade: fade,
          ground: Color.lerp(p.raised, p.background, fade)!,
        );
      },
      child: child,
    );
  }
}

/// A page opened from the keyboard, which is simply there: a shortcut is used too often to wait for.
class InstantRoute<T> extends MaterialPageRoute<T> {
  InstantRoute({required super.builder});

  @override
  Duration get transitionDuration => Duration.zero;
  @override
  Duration get reverseTransitionDuration => Duration.zero;
}

/// How an ordinary page opens on Android and the desktop: it comes in from the side a short way while it fades in, and
/// leaves the same way. Android's own takes half as long again and starts slowly.
class FluidPageTransitionsBuilder extends PageTransitionsBuilder {
  const FluidPageTransitionsBuilder();

  @override
  Duration get transitionDuration => Motion.page;
  @override
  Duration get reverseTransitionDuration => Motion.pageBack;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (Motion.reduced(context)) return FadeTransition(opacity: animation, child: child);
    final ground = Palette.of(context).background;
    final side = Directionality.of(context) == TextDirection.rtl ? -0.2 : 0.2;
    return _Flight(
      route: route,
      animation: animation,
      from: (full, _) => full.shift(Offset(full.width * side, 0)),
      look: (t) => (solid: const Interval(0, 0.6).transform(t), fade: 1, ground: ground),
      child: child,
    );
  }
}

/// How see-through the page is, how much of what is on it shows, and the colour under that.
typedef _Look = ({double solid, double fade, Color ground});

/// A page on its way between somewhere and all of the screen. It can be turned round at any point, and swiped back.
class _Flight extends StatefulWidget {
  const _Flight({
    required this.route,
    required this.animation,
    required this.from,
    required this.look,
    this.radius = 0,
    required this.child,
  });
  final PageRoute<Object?> route;
  final Animation<double> animation;
  final Rect Function(Rect full, bool leaving) from;
  final _Look Function(double t) look;
  final double radius;
  final Widget child;

  @override
  State<_Flight> createState() => _FlightState();
}

class _FlightState extends State<_Flight> {
  // Fast at once in both directions.
  late final _t = CurvedAnimation(parent: widget.animation, curve: Motion.sheet, reverseCurve: Motion.sheet.flipped);

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _BackSwipe(
    route: widget.route,
    child: widget.child,
    builder: (context, swipe, child) => LayoutBuilder(
      builder: (context, box) => AnimatedBuilder(
        animation: Listenable.merge([_t, swipe]),
        child: child,
        builder: (context, child) {
          final full = Offset.zero & box.biggest;
          // Where the page is at rest: all of the screen, or a little smaller in the hand that swipes it back.
          final held = swipe.value;
          final t = _t.value;
          final r = Rect.lerp(widget.from(full, _t.status == AnimationStatus.reverse), held.rect(full), t)!;
          final still = _t.isCompleted && held.progress == 0;
          final look = widget.look(t);
          // The same tree before, during and after, so the page inside is never built anew.
          return Stack(
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(color: Colors.black.withValues(alpha: still ? 0 : 0.18 * t)),
                ),
              ),
              Positioned.fromRect(
                rect: r,
                child: Opacity(
                  opacity: look.solid,
                  child: ClipRRect(
                    clipBehavior: still ? Clip.none : Clip.antiAlias,
                    borderRadius: BorderRadius.circular(lerpDouble(widget.radius, 32 * held.progress, t)!),
                    child: ColoredBox(
                      color: look.ground,
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minWidth: full.width,
                        maxWidth: full.width,
                        minHeight: full.height,
                        maxHeight: full.height,
                        child: Transform.scale(
                          scale: full.width == 0 ? 1 : r.width / full.width,
                          alignment: Alignment.topLeft,
                          child: Opacity(opacity: look.fade, child: child),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// How far a page is swiped back, and from which side.
@immutable
class _Held {
  const _Held(this.progress, {this.left = true, this.dy = 0});
  final double progress;
  final bool left;

  /// How far the finger went up or down.
  final double dy;

  Rect rect(Rect full) {
    if (progress == 0) return full;
    final scale = 1 - 0.1 * progress;
    final w = full.width * scale, h = full.height * scale;
    // To the side the finger goes, leaving a small gap there, and a touch along with it up or down.
    final room = math.max(0.0, (full.width - w) / 2 - 8);
    final free = math.max(0.0, (full.height - h) / 2 - 8);
    final up = free == 0 ? 0.0 : free * (dy / full.height).clamp(-1.0, 1.0);
    return Rect.fromCenter(center: full.center + Offset(left ? room : -room, up), width: w, height: h);
  }
}

/// Android's swipe back: the page shrinks under the finger and shows what is behind it. Letting go sends it on its way
/// out from there; moving back to the edge keeps it.
class _BackSwipe extends StatefulWidget {
  const _BackSwipe({required this.route, required this.builder, required this.child});
  final PageRoute<Object?> route;
  final Widget Function(BuildContext context, ValueListenable<_Held> swipe, Widget child) builder;
  final Widget child;

  @override
  State<_BackSwipe> createState() => _BackSwipeState();
}

class _BackSwipeState extends State<_BackSwipe> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final _held = ValueNotifier(const _Held(0));
  late final _undo = AnimationController.unbounded(vsync: this, value: 0);
  double _startY = 0;
  bool _on = false;

  /// How far it still was from an earlier swipe when this one began.
  double _base = 0;

  /// How fast the finger takes it along, for the way back.
  double _speed = 0;
  final _since = Stopwatch();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _undo.addListener(() {
      _held.value = _Held(math.max(0, _undo.value), left: _held.value.left, dy: _held.value.dy);
    });
    _undo.addStatusListener((s) {
      if (s == AnimationStatus.completed && !_on && widget.route.isCurrent) _cover(true);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _undo.dispose();
    _held.dispose();
    super.dispose();
  }

  /// A page that fills the screen keeps the ones behind it from being drawn.
  void _cover(bool v) => widget.route.overlayEntries.first.opaque = v;

  @override
  bool handleStartBackGesture(PredictiveBackEvent e) {
    if (e.isButtonEvent || !widget.route.isCurrent || !widget.route.popGestureEnabled) return false;
    // Out of sight, under the talk panel over another app: that swipe is for the panel.
    if (!TickerMode.getValuesNotifier(context).value.enabled) return false;
    _on = true;
    _undo.stop();
    _base = _held.value.progress;
    _speed = 0;
    _startY = e.touchOffset?.dy ?? 0;
    _cover(false);
    _move(e);
    _since
      ..reset()
      ..start();
    return true;
  }

  void _move(PredictiveBackEvent e) {
    final to = _base + (1 - _base) * Curves.easeOut.transform(e.progress.clamp(0.0, 1.0));
    final seconds = _since.elapsedMicroseconds / Duration.microsecondsPerSecond;
    if (seconds > 0.004) {
      _speed = ((to - _held.value.progress) / seconds).clamp(-6.0, 6.0);
      _since.reset();
    }
    _held.value = _Held(to, left: e.swipeEdge == SwipeEdge.left, dy: (e.touchOffset?.dy ?? _startY) - _startY);
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent e) {
    if (_on) _move(e);
  }

  @override
  void handleCancelBackGesture() {
    if (!_on) return;
    _on = false;
    // A finger that stopped first has no speed left.
    final speed = _since.elapsedMilliseconds > 80 ? 0.0 : _speed;
    _undo.animateWith(SpringSimulation(Motion.spring, _held.value.progress, 0, speed, snapToEnd: true));
  }

  @override
  void handleCommitBackGesture() {
    if (!_on) return;
    _on = false;
    if (widget.route.isCurrent) widget.route.navigator?.pop();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _held, widget.child);
}
