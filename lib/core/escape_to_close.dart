import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Escape closes the page on top, like its back button, on desktop and with a keyboard.
///
/// Sheets, dialogs and menus already close on Escape; pages do not, because Flutter only lets Escape dismiss
/// routes with a barrier. This catches Escape when the focus is on a pushed page and goes back, which still
/// asks the page first (unsaved changes, editors that save when closed).
class EscapeToClose extends StatelessWidget {
  const EscapeToClose({super.key, required this.child});
  final Widget child;

  static KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null || !context.mounted) return KeyEventResult.ignored;
    final route = ModalRoute.of(context);
    // Only a page on top of another: popups and sheets close themselves, and the first page has nowhere to go.
    if (route is! PageRoute || !route.isCurrent || !route.canPop) return KeyEventResult.ignored;
    Navigator.of(context).maybePop();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKey, child: child);
}
