import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// One error the app ran into.
class LoggedError {
  LoggedError(this.at, this.message, this.stack, this.where, {this.count = 1});
  final DateTime at;
  final String message;
  final String stack;
  final String where;

  /// The same error in a row counts up instead of filling the log.
  int count;

  Map<String, Object?> toJson() => {'at': at.toIso8601String(), 'm': message, 's': stack, 'w': where, 'n': count};

  static LoggedError? fromJson(Object? j) {
    if (j is! Map) return null;
    final at = DateTime.tryParse('${j['at']}');
    if (at == null) return null;
    return LoggedError(
      at,
      '${j['m'] ?? ''}',
      '${j['s'] ?? ''}',
      '${j['w'] ?? ''}',
      count: (j['n'] as num?)?.toInt() ?? 1,
    );
  }

  /// Plain text, for copying into a bug report or a chat.
  String get report => '${at.toIso8601String()}  [$where]${count > 1 ? ' x$count' : ''}\n$message\n$stack';
}

/// The app's private error log and usage counts. Everything stays in one small file on this device: nothing is
/// sent anywhere, it's not in backups and it doesn't sync. Settings → About → Usage and errors shows it, and Search uses the
/// counts to put the places you use most first.
class Diagnostics extends ChangeNotifier {
  Diagnostics({Future<File?> Function()? file, DateTime Function()? clock})
    : _fileOf = file ?? _defaultFile,
      _clock = clock ?? DateTime.now;

  static Diagnostics instance = Diagnostics();

  static const maxErrors = 100;
  static const maxStartups = 20;

  final Future<File?> Function() _fileOf;
  final DateTime Function() _clock;
  File? _file;
  Timer? _save;

  final errors = <LoggedError>[];

  /// How often each place was opened ("app:weather", "tab:wallet", "page:automations"), and when last.
  final opens = <String, int>{};
  final lastOpened = <String, DateTime>{};

  /// Milliseconds from launch to the first frame, newest last.
  final startups = <int>[];

  /// The owner can stop the usage counts (Settings → About → Usage and errors). Errors are always kept.
  bool countUsage = true;

  static Future<File?> _defaultFile() async {
    if (kIsWeb) return null;
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}diagnostics.json');
  }

  Future<void> load() async {
    try {
      _file = await _fileOf();
      final f = _file;
      if (f == null || !await f.exists()) return;
      final j = jsonDecode(await f.readAsString());
      if (j is! Map) return;
      // The log is read while the app starts, so errors caught before it finished stay, newest first.
      final early = [...errors];
      errors
        ..clear()
        ..addAll(early)
        ..addAll([for (final e in (j['errors'] as List? ?? const [])) ?LoggedError.fromJson(e)]);
      if (errors.length > maxErrors) errors.removeRange(maxErrors, errors.length);
      opens
        ..clear()
        ..addAll({for (final e in (j['opens'] as Map? ?? const {}).entries) '${e.key}': (e.value as num).toInt()});
      lastOpened
        ..clear()
        ..addAll({
          for (final e in (j['last'] as Map? ?? const {}).entries) '${e.key}': ?DateTime.tryParse('${e.value}'),
        });
      startups
        ..clear()
        ..addAll([for (final x in (j['startups'] as List? ?? const [])) (x as num).toInt()]);
      countUsage = j['usage'] != false;
    } catch (e) {
      debugPrint('Diagnostics: could not read the log: $e');
    }
  }

  /// Catches every error Flutter or Dart reports and keeps it in the log.
  void install() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      previous?.call(details);
      record(details.exception, details.stack, where: details.library ?? 'flutter');
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      record(error, stack, where: 'background');
      return true;
    };
  }

  void record(Object error, StackTrace? stack, {String where = 'app'}) {
    final message = withoutPrivate('$error'.trim());
    final trace = _shortStack(stack);
    final last = errors.isEmpty ? null : errors.first;
    if (last != null && last.message == message && last.where == where) {
      last.count++;
    } else {
      errors.insert(0, LoggedError(_clock(), message, trace, where));
      if (errors.length > maxErrors) errors.removeRange(maxErrors, errors.length);
    }
    _changed();
  }

  /// [text] without what may be private in it: the values of a failed database command (a note, an amount), and what
  /// comes after the site in a web address (a calendar's secret link, a key). People copy this log into bug reports.
  @visibleForTesting
  static String withoutPrivate(String text) => text
      .replaceAll(RegExp(r', parameters: .*', dotAll: true), ', parameters: …')
      .replaceAllMapped(RegExp(r'''(https?://)([^\s/?#"'<>]*)([^\s"'<>,]*)'''), (m) {
        final site = '${m[1]}${m[2]!.split('@').last}';
        return m[3]!.length > 1 ? '$site/…' : site;
      });

  /// The first frames of [stack] that belong to the app, so the log stays readable.
  static String _shortStack(StackTrace? stack) {
    if (stack == null) return '';
    final lines = '$stack'.split('\n').where((l) => l.trim().isNotEmpty).toList();
    final ours = lines.where((l) => l.contains('package:hub/')).take(8).toList();
    return (ours.isEmpty ? lines.take(8) : ours).join('\n');
  }

  void opened(String id) {
    if (!countUsage) return;
    opens[id] = (opens[id] ?? 0) + 1;
    lastOpened[id] = _clock();
    _changed();
  }

  /// How much [id] is used now: opens, with the last month counting more than older ones.
  double score(String id) {
    final n = opens[id] ?? 0;
    if (n == 0) return 0;
    final last = lastOpened[id];
    final days = last == null ? 365 : _clock().difference(last).inDays;
    return n * (days < 7 ? 2 : (days < 30 ? 1.4 : 1));
  }

  /// The most used places, most first.
  List<MapEntry<String, int>> topOpens([int n = 8]) =>
      (opens.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).take(n).toList();

  void startedIn(Duration d) {
    startups.add(d.inMilliseconds);
    if (startups.length > maxStartups) startups.removeRange(0, startups.length - maxStartups);
    _changed();
  }

  /// The middle start-up time of the last few, which a single slow start doesn't skew.
  int? get typicalStartup {
    if (startups.isEmpty) return null;
    final s = [...startups]..sort();
    return s[s.length ~/ 2];
  }

  Future<void> setCountUsage(bool on) async {
    countUsage = on;
    if (!on) {
      opens.clear();
      lastOpened.clear();
    }
    _changed();
  }

  void clearErrors() {
    errors.clear();
    _changed();
  }

  void _changed() {
    notifyListeners();
    // Nothing to write to before load() found the file (tests, or a platform without one).
    if (_file == null) return;
    _save?.cancel();
    _save = Timer(const Duration(seconds: 2), flush);
  }

  Future<void> flush() async {
    _save?.cancel();
    final f = _file;
    if (f == null) return;
    try {
      await f.writeAsString(
        jsonEncode({
          'errors': [for (final e in errors) e.toJson()],
          'opens': opens,
          'last': {for (final e in lastOpened.entries) e.key: e.value.toIso8601String()},
          'startups': startups,
          'usage': countUsage,
        }),
      );
    } catch (_) {
      // A full disk or a locked file: the log is a nice-to-have, so the app carries on.
    }
  }
}
