import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/motion.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../notes/notes_page.dart';
import '../shopping/shopping_page.dart';
import '../todo/todo_page.dart';

/// The three parts of Lists.
enum ListsView { todo, notes, shopping }

/// Which half Lists opened on last time.
const listsViewKey = 'lists.view';

/// To-do, Notes and Shopping in one app: the title is the switch between them, and each keeps its own tools.
class ListsPage extends StatefulWidget {
  const ListsPage({super.key, this.initial});

  /// Opens on this half; the one used last when null.
  final ListsView? initial;

  @override
  State<ListsPage> createState() => _ListsPageState();
}

class _ListsPageState extends State<ListsPage> {
  late final ValueNotifier<ListsView> _viewNotifier;
  final Map<ListsView, Widget> _pages = {};
  late final Widget _title;
  bool _initialized = false;

  ListsView get view => _viewNotifier.value;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    final initialView =
        widget.initial ?? ListsView.values.asNameMap()[context.settings.raw(listsViewKey)] ?? ListsView.todo;
    _viewNotifier = ValueNotifier<ListsView>(initialView);
    _title = _ListsTitleHost(view: _viewNotifier, onChanged: _show);
    _pages[initialView] = _buildPage(initialView);
    _initialized = true;
  }

  @override
  void dispose() {
    if (_initialized) _viewNotifier.dispose();
    super.dispose();
  }

  Widget _buildPage(ListsView v) => switch (v) {
    ListsView.todo => TodoPage(title: _title),
    ListsView.notes => _AboveBottomInset(child: NotesPage(title: _title)),
    ListsView.shopping => _AboveBottomInset(child: ShoppingPage(title: _title)),
  };

  void _show(ListsView v) {
    if (v == view) return;
    FocusManager.instance.primaryFocus?.unfocus();
    HapticFeedback.selectionClick();
    _viewNotifier.value = v;
    setState(() => _pages.putIfAbsent(v, () => _buildPage(v)));
    // Quiet: only this page cares, and a loud write would redraw every open screen of the app.
    context.settings.setRaw(listsViewKey, v.name, quiet: true);
  }

  @override
  Widget build(BuildContext context) {
    final current = view;
    // Only visited tabs are built, and each stays alive behind RepaintBoundary + TickerMode so switching is instant.
    return IndexedStack(
      index: current.index,
      children: [
        for (final v in ListsView.values)
          if (_pages[v] case final page?)
            RepaintBoundary(
              child: TickerMode(enabled: current == v, child: page),
            )
          else
            const SizedBox.shrink(),
      ],
    );
  }
}

class _ListsTitleHost extends StatelessWidget {
  const _ListsTitleHost({required this.view, required this.onChanged});
  final ValueNotifier<ListsView> view;
  final ValueChanged<ListsView> onChanged;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ListsView>(
    valueListenable: view,
    builder: (context, v, _) => ListsTitle(value: v, onChanged: onChanged),
  );
}

/// "To-do  Notes  Shopping" as the page title: the open one in ink, the other quieter, either one a tap away.
class ListsTitle extends StatelessWidget {
  const ListsTitle({super.key, required this.value, required this.onChanged});
  final ListsView value;
  final ValueChanged<ListsView> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final base = DefaultTextStyle.of(context).style;
    // Scaled down rather than cut off when the actions leave little room, on a narrow phone or with large text.
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          for (final (i, (v, label)) in [
            (ListsView.todo, 'To-do'),
            (ListsView.notes, 'Notes'),
            (ListsView.shopping, 'Shopping'),
          ].indexed) ...[
            if (i > 0) const SizedBox(width: 12),
            Semantics(
              button: true,
              selected: v == value,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(v),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: AnimatedDefaultTextStyle(
                    duration: Motion.reduced(context) ? Duration.zero : const Duration(milliseconds: 120),
                    curve: Motion.out,
                    // The other half reads as a quieter tab next to the title.
                    style: v == value
                        ? base.copyWith(color: p.ink)
                        : base.copyWith(color: p.muted, fontSize: 19, fontWeight: FontWeight.w400, letterSpacing: -0.2),
                    child: Text(label),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Notes ends with fixed padding and floating buttons, so the bottom bar's height becomes real padding there.
class _AboveBottomInset extends StatelessWidget {
  const _AboveBottomInset({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    return ColoredBox(
      color: Palette.of(context).background,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: MediaQuery.removePadding(context: context, removeBottom: true, child: child),
      ),
    );
  }
}
