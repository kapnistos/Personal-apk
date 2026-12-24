import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import 'format.dart';
import 'plain_http.dart';
import 'theme.dart';
import 'widgets.dart';

/// A web service answered with an error code (404, 500 and so on).
class HttpStatusError implements Exception {
  const HttpStatusError(this.status);
  final int status;
  @override
  String toString() => 'HTTP $status';
}

/// An error that wraps the low-level one that caused it, so [friendlyLoadError] can look underneath. Its own
/// [toString] is used when there is no cause to explain.
abstract interface class CausedError {
  Object? get cause;
}

/// Plain words for why loading something from the internet failed. The same words on every screen.
String friendlyLoadError(Object e) {
  if (e is CausedError) {
    final cause = e.cause;
    return cause == null ? '$e' : friendlyLoadError(cause);
  }
  if (e is TimeoutException) return "The server didn't answer";
  if (PlainHttpRefused.isIt(e)) return 'That address is not encrypted';
  if (e is SocketException || e is http.ClientException || e is HandshakeException) return 'No connection';
  if (e is HttpException) return 'The service had a problem';
  if (e is HttpStatusError) {
    if (e.status == 429) return 'Too many requests. Try again in a minute';
    return 'The service had a problem';
  }
  if (e is FormatException) return "The service sent something Ember couldn't read";
  // Some older code throws a readable sentence as a plain string.
  if (e is String && e.isNotEmpty) return e;
  return 'Something went wrong';
}

/// When data was last loaded, as a phrase that follows "Showing what was loaded": "just now", "5 min ago",
/// "at 09:40", "yesterday" or "on 3 Dec".
String loadedWhen(DateTime at, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final diff = n.difference(at);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  if (dateOnly(at) == dateOnly(n)) return 'at ${DateFormat.Hm().format(at)}';
  final day = friendlyDay(at, now: n);
  return day == 'Yesterday' ? 'yesterday' : 'on $day';
}

/// The whole sentence on the banner: what failed, why, and how old the data on screen is.
String staleMessage(String what, Object error, DateTime? loadedAt, {DateTime? now}) {
  final reason = friendlyLoadError(error);
  final age = loadedAt == null ? '' : ' Showing what was loaded ${loadedWhen(loadedAt, now: now)}.';
  return "Couldn't update $what. ${reason.endsWith('.') ? reason : '$reason.'}$age";
}

/// A calm, flat line above data that could not be refreshed: says what failed in plain words, how old the data
/// below it is, and offers Try again. The old data stays on screen underneath.
class StaleBanner extends StatelessWidget {
  const StaleBanner({
    super.key,
    required this.what,
    required this.error,
    this.loadedAt,
    this.onRetry,
    this.padding = EdgeInsets.zero,
  });

  /// What could not be updated, as it reads after "Couldn't update": "the weather", "the news", "Work calendar".
  final String what;
  final Object error;

  /// When the data on screen was loaded; leave out when unknown.
  final DateTime? loadedAt;
  final VoidCallback? onRetry;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: padding,
      child: ContentWidth(
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
          constraints: const BoxConstraints(minHeight: 44),
          decoration: BoxDecoration(
            color: p.raised,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.line),
          ),
          child: Row(
            children: [
              Icon(Icons.cloud_off_rounded, size: 18, color: p.danger),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  staleMessage(what, error, loadedAt),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.3, color: p.ink),
                ),
              ),
              if (onRetry != null) TextButton(onPressed: onRetry, child: const Text('Try again')),
            ],
          ),
        ),
      ),
    );
  }
}

/// What a screen shows when loading failed and there is nothing saved to show instead.
class LoadFailedState extends StatelessWidget {
  const LoadFailedState({
    super.key,
    required this.what,
    required this.error,
    this.onRetry,
    this.icon = Icons.cloud_off_rounded,
  });

  /// What could not be loaded, as it reads after "Couldn't load": "the forecast", "the news".
  final String what;
  final Object error;
  final VoidCallback? onRetry;
  final IconData icon;

  @override
  Widget build(BuildContext context) => EmptyState(
    icon: icon,
    title: "Couldn't load $what",
    message: friendlyLoadError(error),
    action: onRetry == null ? null : OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
  );
}
