import 'package:flutter/material.dart';

/// One message at a time: a new one replaces the one showing instead of queueing behind it, so messages
/// never keep popping up one after another after the moment has passed.
extension OneSnack on ScaffoldMessengerState {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showOnly(SnackBar bar) {
    hideCurrentSnackBar();
    return showSnackBar(bar);
  }
}
