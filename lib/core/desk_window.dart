import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'settings.dart';

/// How Ember starts with Windows. The order is that of `desk::Startup` in windows/runner/desk.h.
enum WindowsStartup { off, shown, hidden }

/// The window on Windows: closing it can leave Ember running as an icon beside the clock, and Ember can start with
/// Windows out of sight. Where the window was is remembered by the Windows side itself.
class DeskWindow {
  DeskWindow({bool? here}) : here = here ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows);

  static DeskWindow instance = DeskWindow();

  final bool here;
  static const _channel = MethodChannel('app.hub.personal/window');

  void Function(String action)? _onAction;
  bool _listening = false;

  /// Called when a quick-capture item is picked from the Windows tray menu
  /// (`'task'`, `'note'`, or `'expense'`).
  void Function(String action)? get onAction => _onAction;
  set onAction(void Function(String action)? handler) {
    _onAction = handler;
    if (!here || _listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'trayAction' && call.arguments is String) {
        _onAction?.call(call.arguments as String);
      }
    });
  }

  /// Only for this computer, like every `shell.` setting.
  static const closeKey = 'shell.closeToTray';

  /// Whether closing the window keeps Ember running. On by itself on the computer the other devices sync with,
  /// which has to stay on.
  static bool closesToTray(AppSettings s) => switch (s.raw(closeKey)) {
    'on' => true,
    'off' => false,
    _ => s.syncMode == 'server',
  };

  /// Tells the window what closing does, now and after every change.
  void follow(AppSettings s) {
    if (!here) return;
    bool? told;
    void tell() {
      final on = closesToTray(s);
      if (on == told) return;
      told = on;
      unawaited(_call<void>('closeToTray', on));
    }

    s.addListener(tell);
    tell();
  }

  /// Shows the window and brings it forward.
  Future<void> show() => _call<void>('show');

  Future<WindowsStartup> startup() async {
    final i = await _call<int>('startup') ?? 0;
    return i >= 0 && i < WindowsStartup.values.length ? WindowsStartup.values[i] : WindowsStartup.off;
  }

  /// Whether Windows took it.
  Future<bool> setStartup(WindowsStartup to) async => await _call<bool>('setStartup', to.index) ?? false;

  Future<T?> _call<T>(String method, [Object? arguments]) async {
    if (!here) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
