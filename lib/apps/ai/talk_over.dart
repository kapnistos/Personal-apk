import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/launch_actions.dart';
import '../../core/lock/app_lock.dart';
import 'talk_panel.dart';

/// Back closes the talk panel over another app, not a page of Ember that is out of sight. Registered before the app's
/// own, which would take it first.
class TalkOverBack with WidgetsBindingObserver {
  @override
  Future<bool> didPopRoute() async {
    if (!talkOver.value) return false;
    await _TalkOverState._navigator.currentState?.maybePop();
    return true;
  }

  /// The panel (or a menu or question over it) that a swipe back holds.
  PopupRoute<Object?>? _held;

  /// It gives way a little under the finger, as pages do, and is closed or comes back when the finger lets go.
  static double _open(PredictiveBackEvent e) => 1 - 0.4 * Curves.easeOut.transform(e.progress.clamp(0.0, 1.0));

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final top = _TalkOverState._routes.top;
    if (!talkOver.value || AppLock.instance.locked || backEvent.isButtonEvent) return false;
    if (top is! PopupRoute<Object?> || !top.isCurrent || !top.popGestureEnabled) return false;
    (_held = top).handleStartBackGesture(progress: _open(backEvent));
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) =>
      _held?.handleUpdateBackGestureProgress(progress: _open(backEvent));

  @override
  void handleCancelBackGesture() => _letGo((r) => r.handleCancelBackGesture());

  @override
  void handleCommitBackGesture() => _letGo((r) {
    // Closes from where the finger left it; the route's own way first jumps back to fully open.
    final nav = r.navigator;
    if (r.isCurrent) nav?.pop();
    nav?.didStopUserGesture();
  });

  void _letGo(void Function(PopupRoute<Object?> route) how) {
    final r = _held;
    _held = null;
    // Ember may have been opened meanwhile, and the panel is gone.
    if (r != null && r.isActive) how(r);
  }
}

/// Keeps what lies on top in the panel's window.
class _Top extends NavigatorObserver {
  Route<Object?>? top;

  @override
  void didPush(Route<Object?> route, Route<Object?>? previousRoute) => top = route;
  @override
  void didPop(Route<Object?> route, Route<Object?>? previousRoute) => top = previousRoute;
}

/// Done when Ember's own pages are there to open something on. Started for the panel alone they are not made until Ember
/// itself is opened, and then with the next frame.
Future<void> pagesReady() async {
  if (!talkOver.value && !_TalkOverState._built && _TalkOverState._shown) await WidgetsBinding.instance.endOfFrame;
}

/// While the talk panel lies over another app ([talkOver]), shows only the panel and nothing of Ember, so the other app
/// stays in view behind it. Ember's pages keep their place meanwhile.
class TalkOver extends StatefulWidget {
  const TalkOver({super.key, required this.child});
  final Widget child;

  @override
  State<TalkOver> createState() => _TalkOverState();
}

class _TalkOverState extends State<TalkOver> {
  /// New for every opening. Without a window Ember draws nothing, so when the panel is opened again it may never have
  /// seen the last one go, and would keep that closed one: a window with nothing in it that takes every tap.
  static var _navigator = GlobalKey<NavigatorState>();
  static var _routes = _Top();

  /// Whether Ember's own pages were made. Started for the panel over another app, Ember needs only the chat: the pages
  /// under it would load their lists for nobody, and hold up the panel. From then on they stay.
  bool _pages = !talkOver.value;

  /// The same, once they are on the screen.
  static bool _built = false;
  static bool _shown = false;

  /// Whether Ember's own pages have something for Back to close, as they last said.
  bool _pagesTakeBack = false;

  @override
  void initState() {
    super.initState();
    talkOver.addListener(_changed);
    _shown = true;
    _built = false;
    if (talkOver.value) SystemNavigator.setFrameworkHandlesBack(true);
  }

  @override
  void dispose() {
    talkOver.removeListener(_changed);
    _shown = false;
    super.dispose();
  }

  void _changed() {
    if (talkOver.value) {
      _navigator = GlobalKey<NavigatorState>();
      _routes = _Top();
    }
    SystemNavigator.setFrameworkHandlesBack(talkOver.value || _pagesTakeBack);
    setState(() {
      if (!talkOver.value) _pages = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final over = talkOver.value;
    _built = _pages;
    return Stack(
      // Hidden, Ember's pages take no room; the panel's layer must still fill the window, or taps would miss it.
      fit: StackFit.expand,
      children: [
        if (_pages)
          Offstage(
            key: const ValueKey('pages'),
            offstage: over,
            child: TickerMode(
              enabled: !over,
              child: NotificationListener<NavigationNotification>(
                onNotification: (n) {
                  _pagesTakeBack = n.canHandlePop;
                  return over;
                },
                child: widget.child,
              ),
            ),
          ),
        if (over)
          Positioned.fill(
            key: const ValueKey('panel'),
            child: NotificationListener<NavigationNotification>(
              onNotification: (_) => true,
              child: HeroControllerScope.none(
                child: Navigator(
                  key: _navigator,
                  observers: [_routes],
                  onGenerateRoute: (_) =>
                      PageRouteBuilder<void>(opaque: false, pageBuilder: (_, _, _) => const _OverPage()),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Nothing itself: opens the panel, and puts the window away when it closes.
class _OverPage extends StatefulWidget {
  const _OverPage();

  @override
  State<_OverPage> createState() => _OverPageState();
}

class _OverPageState extends State<_OverPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await showTalkPanel(context);
      await AndroidLaunchActionSource.leave();
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
