import 'package:flutter/material.dart';

/// Puts the keyboard away when another page opens, so it does not jump back up on the way back.
class DoneTyping extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute && previousRoute != null) FocusManager.instance.primaryFocus?.unfocus();
  }
}
