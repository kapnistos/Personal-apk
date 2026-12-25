import 'package:flutter/foundation.dart';

/// Counts how often Ember left its Android window: it moves between its own and the talk panel's (EmberEngine.kt). What
/// belonged to the old window is gone then: a fingerprint prompt never answers, and a web page keeps to the old window.
/// The next window is there once the app is "resumed" again.
final windowMoves = ValueNotifier<int>(0);
