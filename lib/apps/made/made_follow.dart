import 'dart:async';

import '../../core/db/database.dart';
import 'made_bridge.dart';
import 'made_model.dart';

/// Keeps a running page up to date with what is saved outside it: a sync, something the assistant added, or the same
/// app running on screen and out of sight at once. A page that kept old data would write it back over the new.
class MadeFollower {
  MadeFollower(this.bridge, this.tell, {this.settle = const Duration(milliseconds: 400)});
  final MadeBridge bridge;

  /// Hands the page everything that is saved now.
  final void Function(Map<String, Object?> data) tell;
  final Duration settle;

  /// What a page that starts now begins with.
  Map<String, Object?> data = const {};

  /// What the page has, by key, as JSON.
  Map<String, String> _known = const {};
  StreamSubscription<List<MadeDataData>>? _rows;
  Timer? _timer;
  bool _stopped = false;

  Future<void> start() async {
    final rows = await bridge.db.madeRows(bridge.uid);
    if (_stopped) return;
    data = decodeMadeRows(rows);
    _known = _own(rows);
    _rows = bridge.db.watchMadeRows(bridge.uid).listen((_) {
      _timer?.cancel();
      _timer = Timer(settle, check);
    });
  }

  static Map<String, String> _own(List<MadeDataData> rows) => {
    for (final r in rows)
      if (!r.key.startsWith('~')) r.key: r.value,
  };

  void _add(Map<String, String> to) => bridge.own.forEach((k, v) => v == null ? to.remove(k) : to[k] = v);

  /// Compares what is saved with what the page has.
  Future<void> check() async {
    _add(_known);
    bridge.own.clear();
    final rows = await bridge.db.madeRows(bridge.uid);
    if (_stopped) return;
    final now = _own(rows);
    // What the page saved while this was reading is newer than what was read.
    _add(now);
    _add(_known);
    if (now.length == _known.length && now.entries.every((e) => _known[e.key] == e.value)) return;
    _known = now;
    data = decodeMadeJson(now);
    tell(data);
  }

  void stop() {
    _stopped = true;
    _rows?.cancel();
    _timer?.cancel();
  }
}

/// Tells a page that keeps going down from one that was only unlucky: phones end the engine of an app in the
/// background, but one that goes down again within a minute of opening takes too much and would do so forever.
class MadeCrashes {
  DateTime? _last;

  bool again(DateTime now) {
    final last = _last;
    _last = now;
    return last != null && now.difference(last).inSeconds.abs() < 60;
  }
}
