import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'aap.dart';

/// A paired pair of AirPods (or Beats) the phone knows.
class PairedPods {
  const PairedPods(this.name, this.address, {this.connected = false});
  final String name;
  final String address;
  final bool connected;
}

enum LinkState { unsupported, noPermission, bluetoothOff, idle, connecting, connected, failed }

/// The platform side: opens the AirPods channel and moves bytes. [ChannelPodsBackend] is the Android one;
/// tests pass a fake.
abstract class PodsBackend {
  Future<Map<String, Object?>> status();
  Future<bool> requestPermission();
  Future<void> connect(String address);
  Future<void> disconnect();
  Future<void> forget();
  Future<bool> send(Uint8List data);
  Future<void> setOptions({bool? background, bool? autoPause});

  /// `{kind: packet, data}` or `{kind: link, state, address, error}`.
  Stream<Map<Object?, Object?>> get events;
}

class ChannelPodsBackend implements PodsBackend {
  static const _m = MethodChannel('ember/airpods');
  static const _e = EventChannel('ember/airpods/events');

  @override
  Future<Map<String, Object?>> status() async =>
      Map<String, Object?>.from(await _m.invokeMethod<Map<Object?, Object?>>('status') ?? const {});
  @override
  Future<bool> requestPermission() async => await _m.invokeMethod<bool>('requestPermission') ?? false;
  @override
  Future<void> connect(String address) => _m.invokeMethod('connect', {'address': address});
  @override
  Future<void> disconnect() => _m.invokeMethod('disconnect');
  @override
  Future<void> forget() => _m.invokeMethod('forget');
  @override
  Future<bool> send(Uint8List data) async => await _m.invokeMethod<bool>('send', {'data': data}) ?? false;
  @override
  Future<void> setOptions({bool? background, bool? autoPause}) =>
      _m.invokeMethod('setOptions', {'background': ?background, 'autoPause': ?autoPause});
  @override
  Stream<Map<Object?, Object?>> get events => _e.receiveBroadcastStream().cast<Map<Object?, Object?>>();
}

/// Everything known about the AirPods, kept up to date from their messages. One for the app.
class AirPodsController extends ChangeNotifier {
  AirPodsController({PodsBackend? backend, bool? supported})
    : _backend = backend ?? ChannelPodsBackend(),
      supported = supported ?? (!kIsWeb && Platform.isAndroid);

  static AirPodsController? _instance;
  static AirPodsController get instance => _instance ??= AirPodsController();
  @visibleForTesting
  static set instance(AirPodsController c) => _instance = c;

  final PodsBackend _backend;

  /// Only Android can open the AirPods channel. Windows has no call for it.
  final bool supported;

  LinkState link = LinkState.idle;
  String? error;
  String? address;
  List<PairedPods> paired = const [];
  bool background = false;
  bool autoPause = true;

  Map<BudPart, BatteryLevel> battery = const {};
  PodPlace left = PodPlace.away;
  PodPlace right = PodPlace.away;
  bool leftPrimary = true;
  ListeningMode? mode;
  bool speaking = false;
  InfoEvent? info;

  /// Last value of each control command, by identifier.
  final controls = <int, List<int>>{};

  StreamSubscription<Map<Object?, Object?>>? _sub;
  bool _started = false;
  (PodPlace, PodPlace)? _lastEar;

  bool get connected => link == LinkState.connected;

  /// Name of the AirPods in use: what they report, else the paired name.
  String get name =>
      info?.name ?? paired.where((p) => p.address == address).map((p) => p.name).firstOrNull ?? 'AirPods';

  Future<void> start() async {
    if (_started || !supported) {
      if (!supported) link = LinkState.unsupported;
      return;
    }
    _started = true;
    try {
      _sub = _backend.events.listen(_onEvent, onError: (_) {});
      await refresh();
    } on MissingPluginException {
      link = LinkState.unsupported;
      notifyListeners();
    } on PlatformException catch (e) {
      error = e.message;
      notifyListeners();
    }
  }

  Future<void> refresh() async {
    if (!supported) return;
    final s = await _backend.status();
    background = s['background'] == true;
    autoPause = s['autoPause'] != false;
    paired = [
      for (final d in (s['devices'] as List?) ?? const [])
        if (d is Map) PairedPods('${d['name'] ?? 'AirPods'}', '${d['address']}', connected: d['connected'] == true),
    ];
    address ??= s['saved'] as String?;
    if (link != LinkState.connected && link != LinkState.connecting) {
      if (s['permission'] == false) {
        link = LinkState.noPermission;
      } else if (s['enabled'] == false) {
        link = LinkState.bluetoothOff;
      } else if (link == LinkState.noPermission || link == LinkState.bluetoothOff) {
        link = LinkState.idle;
      }
    }
    notifyListeners();
  }

  Future<void> allowBluetooth() async {
    if (await _backend.requestPermission()) {
      link = LinkState.idle;
      await refresh();
      final pick = paired.where((p) => p.connected).firstOrNull ?? paired.firstOrNull;
      if (pick != null && address == null) await connect(pick.address);
    } else {
      notifyListeners();
    }
  }

  Future<void> connect(String addr) async {
    address = addr;
    _clear();
    link = LinkState.connecting;
    error = null;
    notifyListeners();
    try {
      await _backend.connect(addr);
    } on PlatformException catch (e) {
      link = LinkState.failed;
      error = e.message;
      notifyListeners();
    }
  }

  Future<void> disconnect() => _backend.disconnect();

  Future<void> forget() async {
    await _backend.forget();
    address = null;
    _clear();
    link = LinkState.idle;
    notifyListeners();
  }

  Future<void> setBackground(bool v) async {
    background = v;
    notifyListeners();
    await _backend.setOptions(background: v);
  }

  Future<void> setAutoPause(bool v) async {
    autoPause = v;
    notifyListeners();
    await _backend.setOptions(autoPause: v);
  }

  void _clear() {
    battery = const {};
    left = right = PodPlace.away;
    mode = null;
    info = null;
    speaking = false;
    controls.clear();
    _lastEar = null;
  }

  void _onEvent(Map<Object?, Object?> e) {
    switch (e['kind']) {
      case 'link':
        final s = e['state'];
        final a = e['address'] as String?;
        if (a != null) address = a;
        error = e['error'] as String?;
        link = switch (s) {
          'connected' => LinkState.connected,
          'connecting' => LinkState.connecting,
          'failed' => LinkState.failed,
          _ => LinkState.idle,
        };
        if (link == LinkState.idle) _clear();
        notifyListeners();
      case 'packet':
        final d = e['data'];
        if (d is List<int>) apply(d);
    }
  }

  /// Applies one message from the AirPods. Public so tests can feed bytes.
  void apply(List<int> bytes) {
    final ev = Aap.parse(bytes);
    switch (ev) {
      case null:
        return;
      case BatteryEvent(:final parts, :final away):
        final next = {
          ...battery,
          ...parts,
          // Kept, but no longer said to be charging: nobody knows any more.
          for (final part in away)
            if (battery[part] case final old?) part: BatteryLevel(old.percent, lastSeen: true),
        };
        // The AirPods repeat themselves; the same again is nothing to redraw the page for.
        if (mapEquals(next, battery)) return;
        battery = next;
      case EarEvent(:final primary, :final secondary):
        if (_lastEar == (primary, secondary)) return;
        _lastEar = (primary, secondary);
        _placeBuds();
      case BudRoleEvent(leftPrimary: final lp):
        leftPrimary = lp;
        _placeBuds();
      case ControlEvent(:final id, :final values):
        if (listEquals(controls[id], values)) return;
        controls[id] = values;
        if (id == Ctl.listeningMode) mode = ListeningMode.fromByte(values.isEmpty ? 0 : values.first) ?? mode;
      case SpeakingEvent(speaking: final s):
        if (s == speaking) return;
        speaking = s;
      case InfoEvent():
        info = ev;
    }
    notifyListeners();
  }

  void _placeBuds() {
    final e = _lastEar;
    if (e == null) return;
    left = leftPrimary ? e.$1 : e.$2;
    right = leftPrimary ? e.$2 : e.$1;
  }

  // --- Settings -----------------------------------------------------------------------------------------

  /// Whether the AirPods reported this setting, so the page only shows what they support.
  bool has(int id) => controls.containsKey(id);
  int value(int id) => controls[id]?.firstOrNull ?? 0;

  /// On/off settings use 1 for on and 2 for off.
  bool isOn(int id) => value(id) == 1;

  Future<bool> setControl(int id, List<int> values) async {
    final before = (controls[id], mode);
    controls[id] = values;
    if (id == Ctl.listeningMode) mode = ListeningMode.fromByte(values.first);
    notifyListeners();
    var sent = false;
    try {
      sent = await _backend.send(Aap.control(id, values));
    } on PlatformException {
      // Same as not sent.
    }
    // Not taken: show what is really set, unless something newer came in meanwhile.
    if (!sent && identical(controls[id], values)) {
      final (old, oldMode) = before;
      if (old == null) {
        controls.remove(id);
      } else {
        controls[id] = old;
      }
      if (id == Ctl.listeningMode) mode = oldMode;
      notifyListeners();
    }
    return sent;
  }

  Future<bool> setOn(int id, bool on) => setControl(id, [on ? 1 : 2]);

  Future<bool> setMode(ListeningMode m) => setControl(Ctl.listeningMode, [m.byte]);

  /// Modes that press and hold cycles through. Always at least two.
  Set<ListeningMode> get cycle {
    final mask = value(Ctl.listeningCycle);
    if (mask == 0) return {ListeningMode.noiseCancellation, ListeningMode.transparency};
    return {
      for (final m in ListeningMode.values)
        if (mask & m.cycleBit != 0) m,
    };
  }

  Future<bool> toggleCycle(ListeningMode m) async {
    final next = {...cycle};
    if (!next.remove(m)) next.add(m);
    if (next.length < 2) return false;
    return setControl(Ctl.listeningCycle, [next.fold(0, (a, m) => a | m.cycleBit)]);
  }

  Future<bool> rename(String newName) async {
    final ok = await _backend.send(Aap.rename(newName));
    if (ok && info != null) {
      final i = info!;
      info = InfoEvent(name: Aap.clipName(newName), model: i.model, serial: i.serial, firmware: i.firmware);
      notifyListeners();
    }
    return ok;
  }

  /// One line for the AI and the Home card: "AirPods Pro: L 80%, R 78%, case 40%. Noise cancellation."
  String summary() {
    if (!supported) return 'AirPods controls only work on Android.';
    if (!connected) return '$name: not connected.';
    String b(BudPart p, String label) {
      final l = battery[p];
      return l == null ? '' : '$label ${l.percent}%${l.charging ? ' charging' : (l.lastSeen ? ' when last seen' : '')}';
    }

    final parts = [
      b(BudPart.left, 'L'),
      b(BudPart.right, 'R'),
      b(BudPart.caseBox, 'case'),
      b(BudPart.headset, 'battery'),
    ].where((s) => s.isNotEmpty).join(', ');
    return [
      '$name: ${parts.isEmpty ? 'battery not reported yet' : parts}.',
      if (mode != null) '${mode!.label}.',
      'Left ${left.label.toLowerCase()}, right ${right.label.toLowerCase()}.',
    ].join(' ');
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
