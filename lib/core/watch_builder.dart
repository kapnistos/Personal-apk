import 'package:flutter/widgets.dart';

/// A [StreamBuilder] that keeps its stream between rebuilds.
///
/// A plain `StreamBuilder(stream: db.watchTodos(), ...)` gets a brand-new stream every time its parent rebuilds
/// (a setting changes, the clock ticks, a Home widget is dragged), so it drops its subscription, subscribes again
/// and asks the database once more. This one calls [watch] once and again only when [args] changes, so put in
/// [args] whatever the query depends on (a date range, an id).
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
  late Stream<T> _stream = widget.watch();

  @override
  void didUpdateWidget(WatchBuilder<T> old) {
    super.didUpdateWidget(old);
    if (widget.args != old.args) _stream = widget.watch();
  }

  @override
  Widget build(BuildContext context) =>
      StreamBuilder<T>(stream: _stream, initialData: widget.initialData, builder: widget.builder);
}
