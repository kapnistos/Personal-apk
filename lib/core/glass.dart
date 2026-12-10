import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import 'theme.dart';

/// A see-through pane for the bars that float over a page: what scrolls beneath shows through,
/// softly blurred, with a hairline edge. Used by the tab bar, Home's top buttons and its message bar.
/// Under one [BackdropGroup] they share a single blur of the page, instead of each making its own.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.child, this.radius = 999});
  final Widget child;
  final double radius;

  static Color tint(BuildContext context) {
    final p = Palette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return p.surface.withValues(alpha: dark ? 0.62 : 0.70);
  }

  static Color edge(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return dark ? Colors.white.withValues(alpha: 0.10) : Colors.black.withValues(alpha: 0.07);
  }

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(radius);
    return ClipRRect(
      borderRadius: shape,
      child: BackdropFilter.grouped(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tint(context),
            borderRadius: shape,
            border: Border.all(color: edge(context)),
          ),
          child: child,
        ),
      ),
    );
  }
}
