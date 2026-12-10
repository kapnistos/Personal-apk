import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/db/database.dart';
import '../../core/diagnostics.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import 'made_bridge.dart';
import 'made_model.dart';

/// Runs pages: on screen, out of sight to try them, and out of sight to update them. Swapped in tests, which have
/// no web engine.
abstract class MadeRunner {
  static MadeRunner instance = WebMadeRunner();

  Widget view({Key? key, required MadeApp app, required MadeBridge bridge});

  /// Opens [html] with no data, presses its buttons, and returns what went wrong.
  Future<List<String>> tryOut({
    required AppDatabase db,
    required AppSettings settings,
    required String uid,
    required String html,
  });

  /// Runs the app's own update. Returns whether it went through.
  Future<bool> refresh({required AppDatabase db, required AppSettings settings, required MadeApp app});
}

const madeNeverLoaded = 'The page did not finish loading. Is there a loop that never ends?';

class WebMadeRunner implements MadeRunner {
  static Future<WebViewEnvironment?>? _environment;

  /// Windows needs a folder of its own for the web engine: the default is next to the program, which may be
  /// read-only. Null elsewhere.
  static Future<WebViewEnvironment?> environment() => _environment ??= () async {
    if (!Platform.isWindows) return null;
    if (await WebViewEnvironment.getAvailableVersion() == null) {
      throw StateError('Microsoft Edge WebView2 is not installed on this computer.');
    }
    final dir = await getApplicationSupportDirectory();
    return WebViewEnvironment.create(
      settings: WebViewEnvironmentSettings(userDataFolder: '${dir.path}${Platform.pathSeparator}made_apps_web'),
    );
  }();

  /// Everything a page does not need is off. The page policy and the sandbox already block these; this is a
  /// second lock on the same door.
  static InAppWebViewSettings settings() => InAppWebViewSettings(
    transparentBackground: true,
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

  static void connect(InAppWebViewController c, MadeBridge bridge, {required String Function() document}) {
    bridge.onHostReady = () => c.evaluateJavascript(source: 'window.emberOpen(${jsonEncode(document())});');
    c.addJavaScriptHandler(
      handlerName: 'ember',
      callback: (JavaScriptHandlerFunctionData call) async {
        if (!call.isMainFrame || call.args.isEmpty) return {'error': 'Ember could not do that.'};
        return bridge.handle('${call.args.first}', call.args.length > 1 ? call.args[1] : null);
      },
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
    Map<String, Object?> Function() bootOf,
    String html,
    Future<T> Function(InAppWebViewController) use,
  ) {
    final result = Completer<T>();
    _queue = _queue.then((_) async {
      HeadlessInAppWebView? web;
      final gone = Completer<void>();
      try {
        final shell = await MadeShell.load();
        web = HeadlessInAppWebView(
          webViewEnvironment: await environment(),
          initialSize: const Size(390, 780),
          initialData: InAppWebViewInitialData(data: shell.host),
          initialSettings: settings(),
          onWebViewCreated: (c) => connect(c, bridge, document: () => shell.wrap(html, bootOf())),
          shouldOverrideUrlLoading: stay,
          onPermissionRequest: deny,
          onRenderProcessUnresponsive: (_, _) async => WebViewRenderProcessAction.TERMINATE,
          onRenderProcessGone: (_, _) {
            if (!gone.isCompleted) gone.complete();
          },
        );
        await web.run();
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

  @override
  Future<List<String>> tryOut({
    required AppDatabase db,
    required AppSettings settings,
    required String uid,
    required String html,
  }) {
    final bridge = MadeBridge(db: db, settings: settings, uid: uid, trial: true);
    return _hidden(bridge, () => boot(null, settings, madeTheme(Palette.light, dark: false), const {}), html, (
      c,
    ) async {
      try {
        await bridge.ready.future.timeout(const Duration(seconds: 15));
      } on TimeoutException {
        bridge.froze = true;
        return [...bridge.problems, madeNeverLoaded];
      }
      await tell(c, 'try');
      try {
        await bridge.tried.future.timeout(const Duration(seconds: 25));
      } on TimeoutException {
        bridge.froze = true;
        return [...bridge.problems, 'The page stopped responding while its buttons were pressed.'];
      }
      return [...bridge.problems];
    });
  }

  @override
  Future<bool> refresh({required AppDatabase db, required AppSettings settings, required MadeApp app}) async {
    final bridge = MadeBridge(db: db, settings: settings, uid: app.uid);
    final data = await db.madeValues(app.uid);
    return _hidden(bridge, () => boot(app, settings, madeTheme(Palette.light, dark: false), data), app.html, (c) async {
      try {
        await bridge.ready.future.timeout(const Duration(seconds: 15));
        final done = bridge.refreshed = Completer<bool>();
        await tell(c, 'refresh');
        return await done.future.timeout(const Duration(seconds: 60));
      } on TimeoutException {
        // A slow website is no reason to end the engine; a page that never started is.
        bridge.froze = !bridge.ready.isCompleted;
        return false;
      }
    });
  }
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
  Map<String, Object?> _data = const {};
  Map<String, Object?> _theme = const {};
  StreamSubscription<List<MadeDataData>>? _rows;
  Timer? _settle;
  Timer? _slow;

  /// Counts the engine's restarts: each needs a new web view.
  int _run = 0;

  /// The page blocked the engine and was stopped.
  bool _froze = false;

  /// What the page has, by key, as JSON.
  final _known = <String, String>{};

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final rows = await widget.bridge.db.madeRows(widget.app.uid);
      final shell = await MadeShell.load();
      final env = await WebMadeRunner.environment();
      if (!mounted) return;
      _known.clear();
      for (final r in rows) {
        if (!r.key.startsWith('~')) _known[r.key] = r.value;
      }
      setState(() {
        _data = decodeMadeRows(rows);
        _env = env;
        _shell = shell;
      });
      _slow = Timer(const Duration(seconds: 15), () {
        if (mounted && !widget.bridge.ready.isCompleted) widget.bridge.handle('problem', madeNeverLoaded);
      });
      _rows = widget.bridge.db.watchMadeRows(widget.app.uid).listen((_) {
        _settle?.cancel();
        _settle = Timer(const Duration(milliseconds: 400), _outside);
      });
    } catch (e, st) {
      Diagnostics.instance.record(e, st, where: 'made app view');
      if (mounted) setState(() => _failed = e);
    }
  }

  /// Opens the page again in a new web view. Phones end the engine of an app in the background to save memory, and
  /// another page may have taken it down.
  void _again() {
    if (!mounted) return;
    _rows?.cancel();
    _slow?.cancel();
    setState(() {
      _web = null;
      _shell = null;
      _froze = false;
      _run++;
    });
    _start();
  }

  /// Tells the page about data that changed outside it: a sync, or something the assistant added.
  Future<void> _outside() async {
    final rows = await widget.bridge.db.madeRows(widget.app.uid);
    if (!mounted) return;
    for (final MapEntry(:key, :value) in widget.bridge.own.entries) {
      value == null ? _known.remove(key) : _known[key] = value;
    }
    widget.bridge.own.clear();
    final now = {
      for (final r in rows)
        if (!r.key.startsWith('~')) r.key: r.value,
    };
    if (mapEquals(now, _known)) return;
    _known
      ..clear()
      ..addAll(now);
    final web = _web;
    if (web != null) await WebMadeRunner.tell(web, 'data', decodeMadeRows(rows));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = madeTheme(Palette.of(context), dark: Theme.of(context).brightness == Brightness.dark);
    final changed = _theme.isNotEmpty && jsonEncode(theme) != jsonEncode(_theme);
    _theme = theme;
    final web = _web;
    if (changed && web != null) unawaited(WebMadeRunner.tell(web, 'theme', theme));
  }

  @override
  void dispose() {
    _rows?.cancel();
    _settle?.cancel();
    _slow?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (_failed != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            _failed is StateError ? (_failed! as StateError).message : 'This app could not be opened on this device.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.muted, height: 1.4),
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
    if (shell == null) return const SizedBox.expand();
    return InAppWebView(
      key: ValueKey(_run),
      webViewEnvironment: _env,
      initialData: InAppWebViewInitialData(data: shell.host),
      initialSettings: WebMadeRunner.settings(),
      onWebViewCreated: (c) {
        _web = c;
        WebMadeRunner.connect(
          c,
          widget.bridge,
          document: () =>
              shell.wrap(widget.app.html, WebMadeRunner.boot(widget.app, widget.bridge.settings, _theme, _data)),
        );
      },
      shouldOverrideUrlLoading: WebMadeRunner.stay,
      onPermissionRequest: WebMadeRunner.deny,
      onRenderProcessUnresponsive: (_, _) async {
        widget.bridge.froze = true;
        return WebViewRenderProcessAction.TERMINATE;
      },
      onRenderProcessGone: (_, _) {
        if (!mounted) return;
        if (!widget.bridge.froze) return _again();
        widget.bridge.froze = false;
        widget.bridge.handle('problem', 'The page froze: a loop that never ends, or far too much work at once.');
        setState(() => _froze = true);
      },
      onWebContentProcessDidTerminate: (_) => _again(),
    );
  }
}
