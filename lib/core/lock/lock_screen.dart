import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../brand.dart';
import '../launch_actions.dart' show talkOver;
import '../theme.dart';
import '../window_moves.dart';
import 'app_lock.dart';

/// Back while Ember is locked leaves Ember, instead of closing the page hidden under the lock. Added to the binding
/// before the app's own observer, which would take the press first.
class LockBack with WidgetsBindingObserver {
  LockBack([AppLock? lock]) : _lock = lock ?? AppLock.instance;
  final AppLock _lock;

  @override
  Future<bool> didPopRoute() async {
    if (!_lock.locked) return false;
    await SystemNavigator.pop();
    return true;
  }
}

/// Covers the app with the lock screen while [AppLock] is locked, and tells the lock when the app goes to the
/// background and comes back.
class LockGate extends StatefulWidget {
  const LockGate({super.key, required this.child, this.lock});
  final Widget child;
  final AppLock? lock;

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> {
  late final AppLock _lock = widget.lock ?? AppLock.instance;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(
      onHide: _lock.paused,
      onShow: _lock.resumed,
      // On Android Ember can leave its window and come back in another (the talk panel, or one Android made anew). It
      // then goes straight from "detached" to "resumed", and "shown" is never said.
      onResume: _lock.resumed,
      onStateChange: _stateChanged,
    );
    _lock.addListener(_lockChanged);
    windowMoves.addListener(_moved);
  }

  /// Ember goes to another window, which knows nothing yet about who takes Back.
  void _moved() => _tellBack = true;
  bool _tellBack = false;

  /// iPhone takes its picture for the list of recent apps as Ember leaves the front, so a plain page covers it by
  /// then. Android leaves the picture out itself (see hide_in_recents.dart).
  bool _covered = false;

  void _stateChanged(AppLifecycleState state) {
    if (_tellBack && state == AppLifecycleState.resumed) {
      _tellBack = false;
      _sayBack();
    }
    final cover = defaultTargetPlatform == TargetPlatform.iOS && _lock.enabled && state != AppLifecycleState.resumed;
    if (cover != _covered) setState(() => _covered = cover);
  }

  /// Whether the app under the lock has something for Back to close, as it last said.
  bool _appTakesBack = false;
  late bool _wasLocked = _lock.locked;

  /// Android asks who takes Back before it is pressed. Locked, that is the phone, which leaves Ember; unlocked, it is
  /// again whatever the open page said.
  void _lockChanged() {
    if (_lock.locked == _wasLocked) return;
    _wasLocked = _lock.locked;
    _sayBack();
  }

  /// Over another app it is the talk panel that takes Back, whatever page is open in Ember.
  void _sayBack() => SystemNavigator.setFrameworkHandlesBack(!_lock.locked && (_appTakesBack || talkOver.value));

  bool _onNavigation(NavigationNotification n) {
    _appTakesBack = n.canHandlePop;
    return _lock.locked;
  }

  @override
  void dispose() {
    _lock.removeListener(_lockChanged);
    windowMoves.removeListener(_moved);
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _lock,
    builder: (context, child) => Stack(
      children: [
        // Kept in the tree so pages keep their place, but hidden and out of reach of taps and screen readers.
        Offstage(
          offstage: _lock.locked,
          child: TickerMode(
            enabled: !_lock.locked,
            child: NotificationListener<NavigationNotification>(onNotification: _onNavigation, child: child!),
          ),
        ),
        // Its own navigator, for the tooltips and the "Forgot PIN?" dialog: the app's sits under the cover.
        if (_lock.locked)
          Positioned.fill(
            // What this navigator says about Back stays here: said to the phone, it would still hold once unlocked.
            child: NotificationListener<NavigationNotification>(
              onNotification: (_) => true,
              child: HeroControllerScope.none(
                child: Navigator(
                  onGenerateRoute: (_) => PageRouteBuilder<void>(pageBuilder: (_, _, _) => LockScreen(lock: _lock)),
                ),
              ),
            ),
          ),
        if (_covered) Positioned.fill(child: ColoredBox(color: Theme.of(context).scaffoldBackgroundColor)),
      ],
    ),
    child: widget.child,
  );
}

/// "Ember is locked": the PIN pad, and the fingerprint, face or Windows Hello button when it's on.
class LockScreen extends StatefulWidget {
  const LockScreen({super.key, required this.lock});
  final AppLock lock;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  late final AppLifecycleListener _life;
  bool _movedWindow = false;
  void _moved() => _movedWindow = true;

  /// Ember came to another window, still locked: a prompt in the old one is gone, so it is offered here again.
  void _resumed() {
    if (!_movedWindow) return;
    _movedWindow = false;
    unawaited(widget.lock.tryBiometrics());
  }

  @override
  void dispose() {
    windowMoves.removeListener(_moved);
    _life.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _resumed);
    windowMoves.addListener(_moved);
    // Offer the fingerprint straight away, the way banking apps do.
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.lock.tryBiometrics());
  }

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: widget.lock, builder: (context, _) => _content(context));

  Widget _content(BuildContext context) {
    final lock = widget.lock;
    if (lock.unreadable) return _Unreadable(lock: lock);
    return PinEntry(
      title: '$appName is locked',
      subtitle: 'Enter your PIN',
      length: lock.pinLength,
      lock: lock,
      onPin: (pin) async => lock.tryPin(pin),
      onBiometrics: lock.biometrics && lock.biometricsAvailable ? () => lock.tryBiometrics() : null,
      onForgot: () => _forgot(context),
    );
  }

  Future<void> _forgot(BuildContext context) async {
    final lock = widget.lock;
    final ok = await lock.resetWithDevice();
    if (ok || !context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Forgot your PIN?'),
        content: const Text(
          'Unlock with your phone\'s own screen lock (or Windows Hello) to switch the app lock off and set a new '
          'PIN. If this device has no screen lock, the only way back in is to clear the app\'s data, which removes '
          'what is stored on this device. Anything synced to your computer or saved in a backup can be brought '
          'back afterwards.',
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
      ),
    );
  }
}

/// Instead of the PIN pad when the device could not give the PIN to compare with.
class _Unreadable extends StatefulWidget {
  const _Unreadable({required this.lock});
  final AppLock lock;

  @override
  State<_Unreadable> createState() => _UnreadableState();
}

class _UnreadableState extends State<_Unreadable> {
  bool _busy = false;

  Future<void> _run(Future<bool> Function() job) async {
    setState(() => _busy = true);
    await job();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final lock = widget.lock;
    return Material(
      color: p.background,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.asset('assets/icon/mark.png', width: 52, height: 52),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    '$appName is locked',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontFamily: display, fontSize: 26, fontWeight: FontWeight.w500, color: p.ink),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'This device could not read your PIN just now. Nothing is lost.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: p.muted, fontSize: 14.5),
                  ),
                  const SizedBox(height: 26),
                  FilledButton(onPressed: _busy ? null : () => _run(lock.retry), child: const Text('Try again')),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _busy ? null : () => _run(lock.unlockWithDevice),
                    child: const Text('Use this device\'s screen lock'),
                  ),
                  if (lock.canOpenAnyway)
                    TextButton(onPressed: _busy ? null : lock.openAnyway, child: const Text('Open without the PIN')),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A full-screen PIN pad in the app's paper style. Digits come from the pad or, on a PC, the keyboard.
class PinEntry extends StatefulWidget {
  const PinEntry({
    super.key,
    required this.title,
    required this.subtitle,
    required this.onPin,
    this.length,
    this.lock,
    this.onBiometrics,
    this.onForgot,
    this.onCancel,
  });

  final String title;
  final String subtitle;

  /// How many digits to wait for. Null lets the owner pick 4 to 8 and press OK (setting a new PIN).
  final int? length;

  /// For the pause after too many wrong PINs.
  final AppLock? lock;

  /// Called with a full PIN. Return false to shake and clear.
  final Future<bool> Function(String pin) onPin;
  final VoidCallback? onBiometrics;
  final VoidCallback? onForgot;
  final VoidCallback? onCancel;

  @override
  State<PinEntry> createState() => _PinEntryState();
}

class _PinEntryState extends State<PinEntry> with SingleTickerProviderStateMixin {
  String _typed = '';
  bool _busy = false;
  Timer? _tick;
  late final AnimationController _shake = AnimationController(vsync: this, duration: const Duration(milliseconds: 360));
  final _focus = FocusNode();

  int get _max => widget.length ?? 8;

  @override
  void initState() {
    super.initState();
    // Counts down the pause after too many wrong PINs, and redraws once more when it ends.
    var waiting = false;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = widget.lock?.waitUntil != null;
      if (mounted && (now || waiting)) setState(() {});
      waiting = now;
    });
  }

  @override
  void didUpdateWidget(PinEntry old) {
    super.didUpdateWidget(old);
    if (old.title != widget.title) _typed = '';
  }

  @override
  void dispose() {
    _tick?.cancel();
    _shake.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _paused => widget.lock?.waitUntil != null;

  void _digit(String d) {
    if (_busy || _paused || _typed.length >= _max) return;
    HapticFeedback.selectionClick();
    setState(() => _typed += d);
    if (widget.length != null && _typed.length == widget.length) _submit();
  }

  void _back() {
    if (_typed.isEmpty) return;
    setState(() => _typed = _typed.substring(0, _typed.length - 1));
  }

  Future<void> _submit() async {
    if (_typed.length < 4) return;
    setState(() => _busy = true);
    final ok = await widget.onPin(_typed);
    if (!mounted) return;
    if (!ok) {
      HapticFeedback.heavyImpact();
      await _shake.forward(from: 0);
    }
    if (!mounted) return;
    setState(() {
      _typed = '';
      _busy = false;
    });
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final ch = e.character;
    if (ch != null && RegExp(r'^\d$').hasMatch(ch)) {
      _digit(ch);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.backspace) {
      _back();
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) {
      if (widget.length == null) _submit();
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape && widget.onCancel != null) {
      widget.onCancel!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final wait = widget.lock?.waitUntil;
    final left = wait?.difference(DateTime.now()).inSeconds;
    final message = wait != null ? 'Too many tries. Try again in ${left! + 1} s' : widget.subtitle;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _key,
      child: Material(
        color: p.background,
        child: SafeArea(
          // Small phones and short windows get the same pad, a little smaller.
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 340, minWidth: 300),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.onCancel != null)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: IconButton(
                            tooltip: 'Cancel',
                            onPressed: widget.onCancel,
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.asset('assets/icon/mark.png', width: 52, height: 52),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        widget.title,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontFamily: display, fontSize: 26, fontWeight: FontWeight.w500, color: p.ink),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        message,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: wait != null ? p.danger : p.muted, fontSize: 14.5),
                      ),
                      const SizedBox(height: 26),
                      AnimatedBuilder(
                        animation: _shake,
                        builder: (context, child) {
                          final t = _shake.value;
                          final dx = t == 0 ? 0.0 : 10 * (1 - t) * (((t * 8).floor().isEven) ? 1 : -1);
                          return Transform.translate(offset: Offset(dx, 0), child: child);
                        },
                        child: Semantics(
                          label: '${_typed.length} digits entered',
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              for (var i = 0; i < (widget.length ?? (_typed.length < 4 ? 4 : _typed.length)); i++)
                                Container(
                                  margin: const EdgeInsets.symmetric(horizontal: 7),
                                  width: 13,
                                  height: 13,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: i < _typed.length ? p.ink : Colors.transparent,
                                    border: Border.all(color: i < _typed.length ? p.ink : p.muted, width: 1.4),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 30),
                      for (final row in const [
                        ['1', '2', '3'],
                        ['4', '5', '6'],
                        ['7', '8', '9'],
                      ])
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [for (final d in row) _Key(label: d, onTap: () => _digit(d))],
                        ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          if (widget.length == null)
                            _Key(icon: Icons.check_rounded, tooltip: 'OK', onTap: _typed.length >= 4 ? _submit : null)
                          else if (widget.onBiometrics != null)
                            _Key(
                              icon: Icons.fingerprint_rounded,
                              tooltip: 'Use fingerprint or face',
                              onTap: widget.onBiometrics,
                            )
                          else
                            const _Key(),
                          _Key(label: '0', onTap: () => _digit('0')),
                          _Key(icon: Icons.backspace_outlined, tooltip: 'Delete', onTap: _typed.isEmpty ? null : _back),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (widget.onForgot != null)
                        TextButton(onPressed: widget.onForgot, child: const Text('Forgot PIN?'))
                      else
                        const SizedBox(height: 48),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({this.label, this.icon, this.tooltip, this.onTap});
  final String? label;
  final IconData? icon;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (label == null && icon == null) return const SizedBox(width: 76, height: 76);
    final child = SizedBox(
      width: 76,
      height: 76,
      child: Material(
        color: label != null ? p.surface : Colors.transparent,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Center(
            child: label != null
                ? Text(
                    label!,
                    style: TextStyle(fontSize: 26, fontWeight: FontWeight.w400, color: p.ink),
                  )
                : Icon(icon, color: onTap == null ? p.line : p.ink, size: 26),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: tooltip == null ? child : Tooltip(message: tooltip!, child: child),
    );
  }
}

/// Asks for a new PIN twice. True when a PIN was set.
Future<bool> setUpPin(BuildContext context, {AppLock? lock}) async {
  final l = lock ?? AppLock.instance;
  final ok = await Navigator.of(context)
      .push<bool>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => _NewPinPage(lock: l)));
  return ok ?? false;
}

class _NewPinPage extends StatefulWidget {
  const _NewPinPage({required this.lock});
  final AppLock lock;

  @override
  State<_NewPinPage> createState() => _NewPinPageState();
}

class _NewPinPageState extends State<_NewPinPage> {
  String? _first;
  bool _mismatch = false;

  @override
  Widget build(BuildContext context) => PinEntry(
    title: _first == null ? 'Choose a PIN' : 'Type it again',
    subtitle: _mismatch
        ? 'Those didn\'t match. Choose a PIN'
        : _first == null
        ? '4 to 8 digits, then press OK'
        : 'To make sure it\'s right',
    length: _first?.length,
    onCancel: () => Navigator.pop(context, false),
    onPin: (pin) async {
      if (_first == null) {
        setState(() {
          _first = pin;
          _mismatch = false;
        });
        return true;
      }
      if (pin != _first) {
        setState(() {
          _first = null;
          _mismatch = true;
        });
        return false;
      }
      await widget.lock.setPin(pin);
      if (context.mounted) Navigator.pop(context, true);
      return true;
    },
  );
}

/// Before something private: true when the app lock is off, or once the owner confirms with biometrics or the
/// PIN. For Finance and anything else that wants a second check.
Future<bool> confirmOwner(BuildContext context, {String reason = 'Confirm it\'s you', AppLock? lock}) {
  final l = lock ?? AppLock.instance;
  return l.confirm(() async {
    if (!context.mounted) return false;
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (context) => PinEntry(
          title: reason,
          subtitle: 'Enter your PIN',
          length: l.pinLength,
          lock: l,
          onCancel: () => Navigator.pop(context, false),
          onPin: (pin) async {
            final ok = l.matches(pin);
            if (ok && context.mounted) Navigator.pop(context, true);
            return ok;
          },
        ),
      ),
    );
    return ok ?? false;
  }, reason: reason);
}
