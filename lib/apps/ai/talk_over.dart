import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/launch_actions.dart';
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
  static final _navigator = GlobalKey<NavigatorState>();

  /// Whether Ember's own pages have something for Back to close, as they last said.
  bool _pagesTakeBack = false;

  @override
  void initState() {
    super.initState();
    talkOver.addListener(_changed);
    if (talkOver.value) SystemNavigator.setFrameworkHandlesBack(true);
  }

  @override
  void dispose() {
    talkOver.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    SystemNavigator.setFrameworkHandlesBack(talkOver.value || _pagesTakeBack);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final over = talkOver.value;
    return Stack(
      // Hidden, Ember's pages take no room; the panel's layer must still fill the window, or taps would miss it.
      fit: StackFit.expand,
      children: [
        Offstage(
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
            child: NotificationListener<NavigationNotification>(
              onNotification: (_) => true,
              child: HeroControllerScope.none(
                child: Navigator(
                  key: _navigator,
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
