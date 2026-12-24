import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'weather_service.dart';

/// Keeps the last forecast of each place in a file on this device, so Weather has something to show right after
/// Ember starts, also without a connection. It is only a cache: not synced, not in backups, and any problem with
/// the file simply means there is nothing saved.
class WeatherStore {
  const WeatherStore({this.dir});

  /// For tests. Defaults to the app's own folder.
  final Directory? dir;

  /// An older forecast than this says too little to be worth showing.
  static const keep = Duration(days: 3);
  static const maxPlaces = 12;

  Future<File> _file() async {
    final folder = dir ?? await getApplicationSupportDirectory();
    return File('${folder.path}${Platform.pathSeparator}weather.json');
  }

  Future<Map<String, Forecast>> read({DateTime? now}) async {
    try {
      final file = await _file();
      if (!await file.exists()) return {};
      final j = jsonDecode(await file.readAsString());
      if (j is! Map) return {};
      final out = <String, Forecast>{};
      for (final MapEntry(:key, :value) in j.entries) {
        try {
          final f = Forecast.fromStored(value as Map<String, dynamic>);
          final n = now ?? DateTime.now();
          // From "later" when the device's clock was wrong: how old it really is cannot be told.
          if (n.difference(f.fetchedAt) > keep || f.fetchedAt.isAfter(n.add(const Duration(minutes: 1)))) continue;
          // Its hours have all passed, so only what was measured long ago is left.
          if (f.old && f.hoursFrom().isEmpty) continue;
          out['$key'] = f;
        } catch (_) {
          // One unreadable place does not take the others with it.
        }
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<void> write(Map<String, Forecast> forecasts, {DateTime? now}) async {
    try {
      final recent =
          forecasts.entries.where((e) => (now ?? DateTime.now()).difference(e.value.fetchedAt) <= keep).toList()
            ..sort((a, b) => b.value.fetchedAt.compareTo(a.value.fetchedAt));
      final file = await _file();
      // Written beside the old file and then swapped, so being closed halfway never leaves half a file.
      final next = File('${file.path}.new');
      await next.writeAsString(
        jsonEncode({for (final e in recent.take(maxPlaces)) e.key: e.value.toStored()}),
        flush: true,
      );
      await next.rename(file.path);
    } catch (_) {}
  }
}
