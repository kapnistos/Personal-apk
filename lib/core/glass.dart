import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import 'theme.dart';

/// A see-through pane for the bars that float over a page: what scrolls beneath shows through,
/// softly blurred, with a hairline edge. Used by the tab bar, Home's top buttons and its message bar.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.child, this.radius = 999, this.blur = true});
  final Widget child;
  final double radius;

  /// Every blur is drawn again each frame while the page scrolls. False where the page has already faded out
  /// underneath, so there is nothing to see through the glass: the same look without that work.
  final bool blur;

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
    if (!blur) {
      return Material(
        color: Color.alphaBlend(tint(context), Palette.of(context).background),
        shape: RoundedRectangleBorder(
          borderRadius: shape,
          side: BorderSide(color: edge(context)),
        ),
        clipBehavior: Clip.antiAlias,
        child: child,
      );
    }
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: shape,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: tint(context),
              borderRadius: shape,
              border: Border.all(color: edge(context)),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}
