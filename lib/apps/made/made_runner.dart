import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/db/database.dart';
import '../../core/diagnostics.dart';
import '../../core/launch_actions.dart' show talkOver;
import '../../core/motion.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/window_moves.dart';
import 'made_background.dart';
import 'made_bridge.dart';
import 'made_follow.dart';
import 'made_model.dart';

/// Runs pages: on screen, out of sight to try them, and out of sight to update them. Swapped in tests, which have
/// no web engine.
abstract class MadeRunner {
  static MadeRunner instance = WebMadeRunner();

  Widget view({Key? key, required MadeApp app, required MadeBridge bridge});

  /// Opens [html] with [data], presses its buttons, and returns what went wrong. Nothing is saved.
  Future<List<String>> tryOut({
    required AppDatabase db,
    required AppSettings settings,
    required String uid,
    required String html,
    Map<String, Object?> data = const {},
  });

  /// Runs the app's own update. Returns whether it went through.
  Future<bool> refresh({required AppDatabase db, required AppSettings settings, required MadeApp app});
}

const madeNeverLoaded = 'The page did not finish loading. Is there a loop that never ends?';

class WebMadeRunner implements MadeRunner {
  static Future<WebViewEnvironment?>? _environment;

  /// Windows needs a folder of its own for the web engine: the default is next to the program, which may be
  /// read-only. Null elsewhere.
  static Future<WebViewEnvironment?> environment() => _environment ??= _makeEnvironment().onError((e, st) {
    // Tried again next time: the web engine may be installed by then.
    _environment = null;
    Error.throwWithStackTrace(e!, st);
  });

  static Future<WebViewEnvironment?> _makeEnvironment() async {
    if (!Platform.isWindows) return null;
    if (await WebViewEnvironment.getAvailableVersion() == null) {
      throw StateError('Microsoft Edge WebView2 is not installed on this computer.');
    }
    final dir = await getApplicationSupportDirectory();
    return WebViewEnvironment.create(
      settings: WebViewEnvironmentSettings(userDataFolder: '${dir.path}${Platform.pathSeparator}made_apps_web'),
    );
  }

  /// Gets a page ready for the next app that opens, in a quiet moment. Phones only: a computer starts one fast enough.
  static void warmUp() {
    if (MadeRunner.instance is! WebMadeRunner || !(Platform.isAndroid || Platform.isIOS)) return;
    _Warm._later?.cancel();
    _Warm._later = Timer(const Duration(milliseconds: 700), () => unawaited(_Warm.make()));
  }

  /// Everything a page does not need is off. The page policy and the sandbox already block these; this is a
  /// second lock on the same door.
  static InAppWebViewSettings settings() => InAppWebViewSettings(
    transparentBackground: true,
    // Drawn as a picture like the rest of the page, so it can move and fade without stutter.
    useHybridComposition: false,
    supportZoom: false,
    disableContextMenu: false,
    isInspectable: kDebugMode,
    incognito: true,
    cacheEnabled: false,
    domStorageEnabled: false,
    databaseEnabled: false,
    blockNetworkLoads: true,
    geolocationEnabled: false,
    allowFileAccess: false,
    allowContentAccess: false,
    allowFileAccessFromFileURLs: false,
    allowUniversalAccessFromFileURLs: false,
    javaScriptCanOpenWindowsAutomatically: false,
    supportMultipleWindows: false,
    useShouldOverrideUrlLoading: true,
    pluginScriptsForMainFrameOnly: true,
    javaScriptBridgeForMainFrameOnly: true,
    javaScriptHandlersForMainFrameOnly: true,
    useOnRenderProcessGone: true,
    allowsLinkPreview: false,
    allowsBackForwardNavigationGestures: false,
    disallowOverScroll: true,
    overScrollMode: OverScrollMode.NEVER,
    generalAutofillEnabled: false,
    passwordAutosaveEnabled: false,
  );

  static Map<String, Object?> boot(
    MadeApp? app,
    AppSettings s,
    Map<String, Object?> theme,
    Map<String, Object?> data,
  ) => {
    'app': app?.name ?? '',
    'currency': s.currency,
    'locale': PlatformDispatcher.instance.locale.toLanguageTag(),
    'userName': s.name.trim().split(' ').first,
    'theme': theme,
    'data': data,
  };

  static void connect(InAppWebViewController c, MadeBridge bridge, {required String Function() document, Size? size}) {
    final fixed = size == null ? '' : ', [${size.width}, ${size.height}]';
    bridge.onHostReady = () => c.evaluateJavascript(source: 'window.emberOpen(${jsonEncode(document())}$fixed);');
    c.addJavaScriptHandler(
      handlerName: 'ember',
      callback: (JavaScriptHandlerFunctionData call) async {
        if (!call.isMainFrame || call.args.isEmpty) return {'error': 'Ember could not do that.'};
        return bridge.handle('${call.args.first}', call.args.length > 1 ? call.args[1] : null);
      },
    );
  }

  /// Calls back once what the page has drawn is really on screen.
  static void whenPainted(InAppWebViewController c, VoidCallback then) {
    c.addJavaScriptHandler(handlerName: 'painted', callback: (_) => then());
    unawaited(
      c.evaluateJavascript(
        source: "requestAnimationFrame(() => requestAnimationFrame(() => window.flutter_inappwebview.callHandler('painted')));",
      ),
    );
  }

  static Future<void> tell(InAppWebViewController c, String event, [Object? value]) =>
      c.evaluateJavascript(source: 'window.emberTell(${jsonEncode(event)}, ${jsonEncode(value)});');

  /// The host page itself may load; nothing may navigate away from it.
  static Future<NavigationActionPolicy> stay(InAppWebViewController c, NavigationAction a) async {
    final url = a.request.url;
    return url == null || url.scheme == 'about' || url.scheme == 'data'
        ? NavigationActionPolicy.ALLOW
        : NavigationActionPolicy.CANCEL;
  }

  static Future<PermissionResponse> deny(InAppWebViewController c, PermissionRequest r) async =>
      PermissionResponse(resources: r.resources, action: PermissionResponseAction.DENY);

  @override
  Widget view({Key? key, required MadeApp app, required MadeBridge bridge}) =>
      _MadeWebView(key: key, app: app, bridge: bridge);

  /// One page at a time out of sight: each takes memory.
  static Future<void> _queue = Future.value();

  static Future<T> _hidden<T>(
    MadeBridge bridge,
    Future<String Function()> Function(MadeShell shell) prepare,
    Future<T> Function(InAppWebViewController) use, {
    void Function(InAppWebViewController)? onWeb,
  }) {
    final result = Completer<T>();
    _queue = _queue.then((_) async {
      HeadlessInAppWebView? web;
      final gone = Completer<void>();
      try {
        final shell = await MadeShell.load();
        // Only now: waiting for another page can take minutes, and what the app saved may have changed by then.
        final document = await prepare(shell);
        const size = Size(390, 780);
        web = HeadlessInAppWebView(
          webViewEnvironment: await environment(),
          initialSize: size,
          initialData: InAppWebViewInitialData(data: shell.host),
          initialSettings: settings(),
          onWebViewCreated: (c) {
            onWeb?.call(c);
            connect(c, bridge, document: document, size: size);
          },
          shouldOverrideUrlLoading: stay,
          onPermissionRequest: deny,
          onRenderProcessUnresponsive: (_, _) async => WebViewRenderProcessAction.TERMINATE,
          onRenderProcessGone: (_, _) {
            if (!gone.isCompleted) gone.complete();
          },
        );
        // An engine that never starts must not hold up every build and update after it.
        await web.run().timeout(const Duration(seconds: 40));
        result.complete(await use(web.webViewController!));
      } catch (e, st) {
        result.completeError(e, st);
      }
      // All pages share one engine process on Android, so one that loops forever blocks the others even after it is
      // closed. Going elsewhere makes the system notice, after about half a minute, and then the process is ended.
      // The answer above does not wait for that; the next page does.
      if (bridge.froze && Platform.isAndroid) {
        try {
          unawaited(web?.webViewController?.loadUrl(urlRequest: URLRequest(url: WebUri('about:blank'))));
          await gone.future.timeout(const Duration(seconds: 50));
        } catch (_) {}
      }
      try {
        await web?.dispose();
      } catch (_) {}
    });
    return result.future;
  }

  /// Waits [time], or three times as long when Ember is not in front: the system runs a page's timers once a
  /// second then, so a page that works would look stuck.
  static Future<T> _patient<T>(Future<T> f, Duration time) =>
      f.timeout(time, onTimeout: () => MadeBackground.slow ? f.timeout(time * 2) : throw TimeoutException(null));

  @override
  Future<List<String>> tryOut({
    required AppDatabase db,
    required AppSettings settings,
    required String uid,
    required String html,
    Map<String, Object?> data = const {},
  }) {
    final bridge = MadeBridge(db: db, settings: settings, uid: uid, trial: true);
    final start = boot(null, settings, madeTheme(Palette.light, dark: false), data);
    return _hidden(
      bridge,
      (shell) async =>
          () => shell.wrap(html, start),
      (c) async {
        try {
          await _patient(bridge.ready.future, const Duration(seconds: 15));
        } on TimeoutException {
          bridge.froze = true;
          return [...bridge.problems, madeNeverLoaded];
        }
        await tell(c, 'try');
        try {
          await _patient(bridge.tried.future, const Duration(seconds: 25));
        } on TimeoutException {
          bridge.froze = true;
          return [...bridge.problems, 'The page stopped responding while its buttons were pressed.'];
        }
        return [...bridge.problems];
      },
    );
  }

  @override
  Future<bool> refresh({required AppDatabase db, required AppSettings settings, required MadeApp app}) async {
    final live = _live[app.uid];
    if (live != null) return live();
    final bridge = MadeBridge(db: db, settings: settings, uid: app.uid);
    InAppWebViewController? web;
    final follow = MadeFollower(bridge, (data) {
      final c = web;
      if (c != null) unawaited(tell(c, 'data', data).catchError((_) {}));
    });
    try {
      return await _hidden(
        bridge,
        (shell) async {
          final now = await db.madeApp(app.uid) ?? app;
          await follow.start();
          return () => shell.wrap(now.html, boot(now, settings, madeTheme(Palette.light, dark: false), follow.data));
        },
        (c) async {
          try {
            await bridge.ready.future.timeout(const Duration(seconds: 15));
            return await _update(c, bridge);
          } on TimeoutException {
            // A slow website is no reason to end the engine; a page that never started is.
            bridge.froze = !bridge.ready.isCompleted;
            return false;
          }
        },
        onWeb: (c) => web = c,
      );
    } finally {
      web = null;
      follow.stop();
    }
  }

  /// Apps on screen, which update themselves right there.
  static final _live = <String, Future<bool> Function()>{};

  static Future<bool> _update(InAppWebViewController c, MadeBridge bridge) async {
    final done = bridge.refreshed = Completer<bool>();
    await tell(c, 'refresh');
    return done.future.timeout(const Duration(seconds: 60));
  }
}

/// An empty page with the web engine running, kept for the next app that opens. Starting one takes a good part of a
/// second; with this, an app loads while its card is still growing.
class _Warm {
  _Warm._(Size size, String host) {
    web = HeadlessInAppWebView(
      initialSize: size,
      initialData: InAppWebViewInitialData(data: host),
      initialSettings: WebMadeRunner.settings(),
      onWebViewCreated: (c) => c.addJavaScriptHandler(
        handlerName: 'ember',
        callback: (JavaScriptHandlerFunctionData call) async {
          if (!call.isMainFrame || call.args.isEmpty) return {'error': 'Ember could not do that.'};
          if (call.args.first == 'hostReady') {
            if (!_ready.isCompleted) _ready.complete();
            return {'value': null};
          }
          return await _bridge?.handle('${call.args.first}', call.args.length > 1 ? call.args[1] : null) ??
              {'error': 'Ember could not do that.'};
        },
      ),
      shouldOverrideUrlLoading: WebMadeRunner.stay,
      onPermissionRequest: WebMadeRunner.deny,
      onRenderProcessGone: (_, _) => _lost(),
      onWebContentProcessDidTerminate: (_) => _lost(),
    );
  }

  late final HeadlessInAppWebView web;
  final _ready = Completer<void>();
  MadeBridge? _bridge;

  static _Warm? _spare;
  static bool _making = false;
  static Timer? _later;
  static AppLifecycleListener? _life;

  static Future<void> make() async {
    // It would only cost memory while Ember is not in front.
    _life ??= AppLifecycleListener(
      onHide: () {
        _later?.cancel();
        _spare?.close();
        _spare = null;
      },
      onShow: WebMadeRunner.warmUp,
    );
    if (_spare != null || _making || !MadeBackground.inFront) return;
    _making = true;
    _Warm? w;
    try {
      final view = WidgetsBinding.instance.platformDispatcher.views.first;
      final screen = view.physicalSize / view.devicePixelRatio;
      w = _Warm._(Size(screen.width, screen.height - 100), (await MadeShell.load()).host);
      await w.web.run();
      await w._ready.future.timeout(const Duration(seconds: 15));
      MadeBackground.inFront && _spare == null ? _spare = w : w.close();
    } catch (_) {
      // Apps still open, only without the head start.
      w?.close();
    } finally {
      _making = false;
    }
  }

  static _Warm? take(MadeBridge bridge) {
    final w = _spare;
    _spare = null;
    return w?.._bridge = bridge;
  }

  Future<void> open(String document) async =>
      web.webViewController?.evaluateJavascript(source: 'window.emberOpen(${jsonEncode(document)});');

  void _lost() {
    if (_spare == this) _spare = null;
    if (_bridge == null) close();
  }

  void close() => unawaited(web.dispose().catchError((_) {}));
}

/// What a page shows until its app has drawn itself.
class MadeStandIn extends StatelessWidget {
  const MadeStandIn({super.key, required this.icon, required this.color});
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      width: 76,
      height: 76,
      decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(22)),
      child: Icon(icon, size: 36, color: color),
    ),
  );
}

class _MadeWebView extends StatefulWidget {
  const _MadeWebView({super.key, required this.app, required this.bridge});
  final MadeApp app;
  final MadeBridge bridge;

  @override
  State<_MadeWebView> createState() => _MadeWebViewState();
}

class _MadeWebViewState extends State<_MadeWebView> {
  InAppWebViewController? _web;
  MadeShell? _shell;
  WebViewEnvironment? _env;
  Object? _failed;
  Map<String, Object?> _theme = const {};
  MadeFollower? _follow;
  final _crashes = MadeCrashes();
  Timer? _slow;

  /// The page that was waiting for an app to open, if there was one.
  _Warm? _warm;

  /// Counts the engine's restarts: each needs a new web view.
  int _run = 0;

  /// The page blocked the engine, or used up its memory, and was stopped.
  bool _froze = false;

  /// Starting the web engine would make a page that is still opening stutter. With a [_Warm] page that was done
  /// before; without one it starts once the page is there. The app's icon stands in until the app has drawn itself.
  bool _landed = false;
  bool _drawn = false;
  Animation<double>? _opening;

  /// A page keeps to the Android window it was made in: moved to another one, the lists it opens and the files it asks
  /// for no longer work. So once Ember is back in its own window the page opens again, with what the app had saved.
  bool _oldWindow = false;
  void _moved() => _oldWindow = true;
  late final AppLifecycleListener _life = AppLifecycleListener(
    onResume: () {
      if (!_oldWindow || talkOver.value) return;
      _oldWindow = false;
      // One that was stopped waits for its own button.
      if (!_froze && _failed == null) _again();
    },
  );

  @override
  void initState() {
    super.initState();
    _life;
    windowMoves.addListener(_moved);
    _warm = _Warm.take(widget.bridge);
    _landed = _warm != null;
    _start();
    unawaited(
      widget.bridge.ready.future.then((_) {
        _show();
        if (mounted) WebMadeRunner._live[widget.app.uid] = _update;
      }),
    );
  }

  Future<bool> _update() async {
    final web = _web;
    if (web == null || _froze) return false;
    try {
      return await WebMadeRunner._update(web, widget.bridge);
    } on TimeoutException {
      return false;
    }
  }

  void _show() {
    final web = _web;
    // The page can be done before it has a place on screen.
    if (!mounted || _drawn || web == null || !widget.bridge.ready.isCompleted) return;
    void show() {
      if (mounted && !_drawn) setState(() => _drawn = true);
    }

    WebMadeRunner.whenPainted(web, show);
    Timer(const Duration(milliseconds: 800), show);
  }

  void _wait() {
    final a = ModalRoute.of(context)?.animation;
    if (_landed || a == _opening && a != null) return;
    _opening?.removeStatusListener(_onOpening);
    _opening = a;
    if (a == null || a.isCompleted) {
      _landed = true;
    } else {
      a.addStatusListener(_onOpening);
    }
  }

  void _onOpening(AnimationStatus s) {
    if (s != AnimationStatus.completed) return;
    _opening?.removeStatusListener(_onOpening);
    if (mounted) setState(() => _landed = true);
  }

  Future<void> _start() async {
    final run = _run;
    final follow = _follow = MadeFollower(widget.bridge, (data) {
      final web = _web ?? _warm?.web.webViewController;
      if (web != null) unawaited(WebMadeRunner.tell(web, 'data', data).catchError((_) {}));
    });
    try {
      await follow.start();
      final shell = await MadeShell.load();
      final env = await WebMadeRunner.environment();
      if (!mounted || run != _run) return;
      setState(() {
        _env = env;
        _shell = shell;
      });
      unawaited(_warm?.open(_document(shell)));
      _slow = Timer(const Duration(seconds: 15), () {
        if (!mounted || widget.bridge.ready.isCompleted) return;
        widget.bridge.handle('problem', madeNeverLoaded);
        setState(() => _drawn = true);
      });
    } catch (e, st) {
      Diagnostics.instance.record(e, st, where: 'made app view');
      if (mounted && run == _run) setState(() => _failed = e);
    }
  }

  String _document(MadeShell shell) => shell.wrap(
    widget.app.html,
    WebMadeRunner.boot(widget.app, widget.bridge.settings, _theme, _follow?.data ?? const {}),
  );

  /// The engine went away under the page.
  void _down() {
    if (!mounted) return;
    if (MadeBackground.inFront && _crashes.again(DateTime.now())) {
      return _stop('The page kept going down: it probably uses far too much memory.');
    }
    _again();
  }

  void _stop(String problem) {
    widget.bridge.handle('problem', problem);
    setState(() => _froze = true);
  }

  /// Opens the page again in a new web view. Phones end the engine of an app in the background to save memory, and
  /// another page may have taken it down.
  void _again() {
    if (!mounted) return;
    _follow?.stop();
    _slow?.cancel();
    setState(() {
      _failed = null;
      _web = null;
      _warm = null;
      _shell = null;
      _froze = false;
      _run++;
    });
    _start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _wait();
    final theme = madeTheme(Palette.of(context), dark: Theme.of(context).brightness == Brightness.dark);
    final changed = _theme.isNotEmpty && jsonEncode(theme) != jsonEncode(_theme);
    _theme = theme;
    final web = _web;
    if (changed && web != null) unawaited(WebMadeRunner.tell(web, 'theme', theme));
  }

  @override
  void dispose() {
    windowMoves.removeListener(_moved);
    _life.dispose();
    _opening?.removeStatusListener(_onOpening);
    _follow?.stop();
    if (WebMadeRunner._live[widget.app.uid] == _update) WebMadeRunner._live.remove(widget.app.uid);
    _slow?.cancel();
    if (_web == null) _warm?.close();
    // Ready for the next one, once this one is out of the way.
    WebMadeRunner.warmUp();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (_failed != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _failed is StateError ? (_failed! as StateError).message : 'This app could not be opened.',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.muted, height: 1.4),
              ),
              const SizedBox(height: 12),
              FilledButton(onPressed: _again, child: const Text('Try again')),
            ],
          ),
        ),
      );
    }
    if (_froze) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('This app got stuck and was stopped.', style: TextStyle(color: p.muted)),
            const SizedBox(height: 12),
            FilledButton(onPressed: _again, child: const Text('Open it again')),
          ],
        ),
      );
    }
    final shell = _shell;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (shell != null && _landed) _page(shell),
        IgnorePointer(
          child: AnimatedOpacity(
            opacity: _drawn ? 0 : 1,
            duration: Motion.swap,
            curve: Motion.out,
            child: ColoredBox(
              color: p.background,
              child: MadeStandIn(icon: madeIcon(widget.app.icon), color: Color(widget.app.color)),
            ),
          ),
        ),
      ],
    );
  }

  Widget _page(MadeShell shell) {
    final warm = _warm;
    return InAppWebView(
      key: ValueKey(_run),
      headlessWebView: warm?.web,
      webViewEnvironment: _env,
      initialData: InAppWebViewInitialData(data: shell.host),
      initialSettings: WebMadeRunner.settings(),
      onWebViewCreated: (c) {
        _web = c;
        WebMadeRunner.connect(c, widget.bridge, document: () => _document(shell));
        // It has its document already.
        if (warm != null) widget.bridge.onHostReady = null;
        _show();
      },
      shouldOverrideUrlLoading: WebMadeRunner.stay,
      onPermissionRequest: WebMadeRunner.deny,
      onRenderProcessUnresponsive: (_, _) async {
        widget.bridge.froze = true;
        return WebViewRenderProcessAction.TERMINATE;
      },
      onRenderProcessGone: (_, _) {
        if (!mounted) return;
        final froze = widget.bridge.froze;
        if (!froze) return _down();
        widget.bridge.froze = false;
        _stop('The page froze: a loop that never ends, or far too much work at once.');
      },
      onWebContentProcessDidTerminate: (_) => _down(),
    );
  }
}
