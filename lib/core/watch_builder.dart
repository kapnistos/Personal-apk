import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// A [StreamBuilder] that keeps its stream between rebuilds, and rests while nobody sees it.
///
/// A plain `StreamBuilder(stream: db.watchTodos(), ...)` gets a brand-new stream every time its parent rebuilds
/// (a setting changes, the clock ticks, a Home widget is dragged), so it drops its subscription, subscribes again
/// and asks the database once more. This one calls [watch] once and again only when [args] changes, so put in
/// [args] whatever the query depends on (a date range, an id).
///
/// In a tab that is not open, or under another page, it pauses: a change in the database then costs it nothing. It
/// keeps what it last showed and reads again when it is shown, but only if something changed in between. "Not seen"
/// is what [TickerMode] says, which also stops the animations there.
class WatchBuilder<T> extends StatefulWidget {
  const WatchBuilder({super.key, required this.watch, this.args, required this.builder, this.initialData});

  /// Opens the stream. Called on first build and whenever [args] changes.
  final Stream<T> Function() watch;

  /// What the stream depends on, compared with `==`. A record works well: `args: (from, to)`.
  final Object? args;
  final AsyncWidgetBuilder<T> builder;
  final T? initialData;

  @override
  State<WatchBuilder<T>> createState() => _WatchBuilderState<T>();
}

class _WatchBuilderState<T> extends State<WatchBuilder<T>> {
  StreamSubscription<T>? _sub;
  late AsyncSnapshot<T> _snap = switch (widget.initialData) {
    null => AsyncSnapshot<T>.nothing(),
    final T data => AsyncSnapshot<T>.withData(ConnectionState.none, data),
  };
  ValueListenable<TickerModeData>? _seen;

  @override
  void initState() {
    super.initState();
    _follow();
    _listen();
  }

  @override
  void didUpdateWidget(WatchBuilder<T> old) {
    super.didUpdateWidget(old);
    if (widget.args == old.args) return;
    _sub?.cancel();
    _listen();
  }

  @override
  void activate() {
    super.activate();
    // It may have moved to another place in the tree.
    _follow();
    _rest();
  }

  @override
  void dispose() {
    _seen?.removeListener(_rest);
    _sub?.cancel();
    super.dispose();
  }

  void _follow() {
    final seen = TickerMode.getValuesNotifier(context);
    if (seen == _seen) return;
    _seen?.removeListener(_rest);
    _seen = seen..addListener(_rest);
  }

  void _listen() {
    // As StreamBuilder does: until the new stream answers, the last answer stays.
    _snap = _snap.inState(ConnectionState.waiting);
    _sub = widget.watch().listen(
      (data) {
        // Any write to a table asks every question about that table again. The same answer needs no redraw.
        if (_snap.connectionState == ConnectionState.active && _snap.hasData && _same(_snap.data, data)) return;
        setState(() => _snap = AsyncSnapshot<T>.withData(ConnectionState.active, data));
      },
      onError: (Object e, StackTrace s) =>
          setState(() => _snap = AsyncSnapshot<T>.withError(ConnectionState.active, e, s)),
      onDone: () => setState(() => _snap = _snap.inState(ConnectionState.done)),
    );
    _rest();
  }

  static bool _same(Object? a, Object? b) => a is List && b is List && listEquals(a, b);

  /// Pauses or goes on, as [TickerMode] says.
  void _rest() {
    final sub = _sub;
    if (sub == null || sub.isPaused == !_seen!.value.enabled) return;
    sub.isPaused ? sub.resume() : sub.pause();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _snap);
}

/// [stream], resting while [context] is out of sight, as [WatchBuilder] does: for a page that listens by itself
/// because it works something out from the rows. Listen to it once.
Stream<T> whileShown<T>(BuildContext context, Stream<T> stream) {
  final seen = TickerMode.getValuesNotifier(context);
  late final StreamController<T> out;
  StreamSubscription<T>? sub;
  void rest() {
    if (sub == null || sub!.isPaused == !seen.value.enabled) return;
    sub!.isPaused ? sub!.resume() : sub!.pause();
  }

  out = StreamController<T>(
    sync: true,
    onListen: () {
      sub = stream.listen(out.add, onError: out.addError, onDone: out.close);
      seen.addListener(rest);
      rest();
    },
    onCancel: () {
      seen.removeListener(rest);
      return sub?.cancel();
    },
  );
  return out.stream;
}
