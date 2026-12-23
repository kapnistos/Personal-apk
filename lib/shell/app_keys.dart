import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/launch_actions.dart';
import '../core/lock/app_lock.dart';
import '../core/motion.dart';
import 'quick_capture.dart';
import 'search_page.dart';
import 'shell.dart';
import 'shortcuts_sheet.dart';

/// Ctrl+K opens Search from anywhere, Ctrl+/ opens the Keyboard Shortcuts sheet, Ctrl+Shift+T/N/E open quick
/// capture (new task, new note, add expense), and Ctrl+1, Ctrl+2 and on open the tabs in their order on the bar.
///
/// It sits above the navigator, so it hears the keys whatever has the focus: a page, or nothing at all after a page
/// was closed.
class AppKeys extends StatefulWidget {
  const AppKeys({super.key, required this.navigator, required this.child, this.lock});
  final GlobalKey<NavigatorState> navigator;
  final Widget child;
  final AppLock? lock;

  @override
  State<AppKeys> createState() => _AppKeysState();
}

class _AppKeysState extends State<AppKeys> {
  Route<void>? _search;

  bool _isTyping(BuildContext context) =>
      context.widget is EditableText || context.findAncestorWidgetOfExactType<EditableText>() != null;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    // AltGr counts as Ctrl+Alt on Windows, and types letters.
    if (event is! KeyDownEvent || !keys.isControlPressed || keys.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if ((widget.lock ?? AppLock.instance).locked) return KeyEventResult.ignored;
    final nav = widget.navigator.currentState;
    final focused = FocusManager.instance.primaryFocus?.context;
    if (nav == null || focused == null || !focused.mounted) return KeyEventResult.ignored;
    final route = ModalRoute.of(focused);
    // A sheet or dialog is finished first.
    if (route != null && route is! PageRoute) return KeyEventResult.ignored;

    final ctx = nav.overlay?.context;
    if (keys.isShiftPressed) {
      if (ctx == null || !ctx.mounted) return KeyEventResult.ignored;
      final action = switch (event.logicalKey) {
        LogicalKeyboardKey.keyT => LaunchAction.newTask,
        LogicalKeyboardKey.keyN => LaunchAction.newNote,
        LogicalKeyboardKey.keyE => LaunchAction.addExpense,
        _ => null,
      };
      if (action == null) return KeyEventResult.ignored;
      unawaited(openLaunchAction(ctx, action));
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.keyK) {
      if (_search?.isCurrent != true) nav.push(_search = InstantRoute(builder: (_) => const SearchPage()));
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.slash) {
      if (_isTyping(focused) || ctx == null || !ctx.mounted) return KeyEventResult.ignored;
      unawaited(showShortcutsSheet(ctx));
      return KeyEventResult.handled;
    }
    final n = event.logicalKey.keyId - LogicalKeyboardKey.digit1.keyId;
    // A page on top stays: it may hold something half typed.
    if (n < 0 || n > 8 || nav.canPop()) return KeyEventResult.ignored;
    Shell.selectByKey(n);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKey, child: widget.child);
}
