import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import 'motion.dart';

/// Flutter's [showModalBottomSheet] with this app's motion. All sheets come and go the same way, can be caught by a
/// finger at any point, and leave at the speed they are flicked.
Future<T?> showSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  ShapeBorder? shape,
  Clip? clipBehavior,
  BoxConstraints? constraints,
  bool isScrollControlled = false,
  bool useRootNavigator = false,
  bool isDismissible = true,
  bool enableDrag = true,
  bool? showDragHandle,
  bool useSafeArea = false,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final words = MaterialLocalizations.of(context);
  final still = Motion.reduced(context);
  return navigator.push(
    _SheetRoute<T>(
      // On a layer of its own, so a moving sheet is not painted anew on every frame.
      builder: (context) => RepaintBoundary(child: builder(context)),
      capturedThemes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierLabel: words.scrimLabel,
      barrierOnTapHint: words.scrimOnTapHint(words.bottomSheetLabel),
      modalBarrierColor: Theme.of(context).bottomSheetTheme.modalBarrierColor,
      backgroundColor: backgroundColor,
      shape: shape,
      clipBehavior: clipBehavior,
      constraints: constraints,
      isScrollControlled: isScrollControlled,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      showDragHandle: showDragHandle,
      useSafeArea: useSafeArea,
      still: still,
      transitionAnimationController: _SheetController(vsync: navigator),
    ),
  );
}

class _SheetRoute<T> extends ModalBottomSheetRoute<T> {
  _SheetRoute({
    required super.builder,
    required super.capturedThemes,
    required super.barrierLabel,
    required super.barrierOnTapHint,
    required super.modalBarrierColor,
    required super.backgroundColor,
    required super.shape,
    required super.clipBehavior,
    required super.constraints,
    required super.isScrollControlled,
    required super.isDismissible,
    required super.enableDrag,
    required super.showDragHandle,
    required super.useSafeArea,
    required this.still,
    required super.transitionAnimationController,
  }) : super(
         // The controller does the easing, so the sheet is where its value says. With a curve here it would jump when a
         // finger catches it halfway.
         sheetAnimationStyle: still
             ? const AnimationStyle(curve: Threshold(0), reverseCurve: Threshold(0))
             : const AnimationStyle(curve: Curves.linear, reverseCurve: Curves.linear),
       );

  /// Less motion: it fades in place.
  final bool still;

  @override
  AnimationController createAnimationController() {
    final c = super.createAnimationController();
    // Made for this sheet only, so it goes with it.
    willDisposeAnimationController = true;
    return c;
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => still ? FadeTransition(opacity: animation, child: child) : child;
}

class _SheetController extends AnimationController {
  _SheetController({required super.vsync}) : super(duration: Motion.sheetIn, reverseDuration: Motion.sheetOut);

  @override
  TickerFuture forward({double? from}) {
    if (from != null) value = from;
    // Let go while open, it goes back up from there.
    return animateTo(1, duration: value == 0 ? Motion.sheetIn : Motion.sheetOut, curve: Motion.sheet);
  }

  @override
  TickerFuture reverse({double? from}) {
    if (from != null) value = from;
    if (!isAnimating) return animateBack(0, duration: Motion.sheetOut, curve: Motion.sheet);
    // Closed by a flick, or while it was still coming up: on from where it is, at the speed it has.
    return animateBackWith(
      SpringSimulation(
        Motion.spring,
        value,
        0,
        velocity,
        snapToEnd: true,
        tolerance: const Tolerance(distance: 0.002, velocity: 0.05),
      ),
    );
  }
}
