import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'motion.dart';
import 'settings.dart';
import 'theme.dart';

import 'package:hub/core/snack.dart';

/// Whether words are so large and the screen so narrow that a value or a button beside a title breaks both apart. It
/// then goes below the title.
bool crampedText(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 340 * MediaQuery.textScalerOf(context).scale(1);

/// Caps content width so pages read well on a wide Windows window.
class ContentWidth extends StatelessWidget {
  const ContentWidth({super.key, required this.child, this.maxWidth = 720});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}

/// A card with a small heading, used to group content on a page.
class Section extends StatelessWidget {
  const Section({super.key, required this.title, required this.child, this.trailing, this.onTap});
  final String title;
  final Widget child;
  final Widget? trailing;

  /// Opens what the section is about when the card itself is tapped, anywhere its rows do not take the tap.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        // Without a tap the card is not a stop for the keyboard either.
        canRequestFocus: onTap != null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(16, 14, trailing == null ? 16 : 6, 6),
              child: Row(
                children: [
                  Expanded(child: SectionLabel(title)),
                  ?trailing,
                ],
              ),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0.2, color: Palette.of(context).muted),
  );
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, required this.message, this.action});
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // Scrolls when the space is short (small phones, big text, keyboard open) instead of overflowing.
    final content = Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(18)),
                child: Icon(icon, size: 28, color: p.muted),
              ),
              const SizedBox(height: 16),
              Text(
                title,
                style: const TextStyle(
                  fontFamily: display,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                message,
                style: TextStyle(color: p.muted, height: 1.4),
                textAlign: TextAlign.center,
              ),
              if (action != null) ...[const SizedBox(height: 18), action!],
            ],
          ),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) => !box.maxHeight.isFinite
          ? content
          : SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: content,
              ),
            ),
    );
  }
}

/// A mini-app's mark: a softly tinted rounded square with the icon drawn in the app's colour, rather than a
/// saturated disc with a white glyph.
class AppGlyph extends StatelessWidget {
  const AppGlyph({super.key, required this.icon, required this.color, this.size = 48});
  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final p = Palette.of(context);
    // In the dark the colour is lifted a little so the icon still reads on charcoal.
    final ink = dark ? Color.lerp(color, Colors.white, 0.35)! : color;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: dark ? 0.22 : 0.12), p.surface),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Icon(icon, color: ink, size: size * 0.46),
    );
  }
}

/// A large money figure with the cents set smaller, the way bank apps show a balance. Too long for its place it gets
/// smaller: a figure cut short would read as another amount.
class BigAmount extends StatelessWidget {
  const BigAmount(this.text, {super.key, this.size = 40, this.color});
  final String text;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Palette.of(context).ink;
    final m = RegExp(r'^(.*?)([.,]\d{2})(\D*)$').firstMatch(text);
    final style = TextStyle(
      fontFamily: display,
      fontSize: size,
      fontWeight: FontWeight.w500,
      letterSpacing: -size * 0.02,
      color: c,
      height: 1.1,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: m == null
          ? Text(text, style: style, maxLines: 1)
          : Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: m[1]),
                  TextSpan(
                    text: '${m[2]}${m[3]}',
                    style: style.copyWith(fontSize: size * 0.6, letterSpacing: 0),
                  ),
                ],
              ),
              style: style,
              maxLines: 1,
            ),
    );
  }
}

/// Replaces any snackbar at once (not after it fades), so the Undo on screen is always this action's own.
void showUndo(BuildContext context, String message, VoidCallback onUndo) {
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showOnly(
      SnackBar(
        persist: false,
        content: Text(message),
        action: SnackBarAction(label: 'Undo', onPressed: onUndo),
      ),
    );
}

/// Rebuilds its builder only when the picked setting changes, not on every settings write.
class SettingSelector<T> extends StatefulWidget {
  const SettingSelector({super.key, required this.select, required this.builder});
  final T Function(AppSettings s) select;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<SettingSelector<T>> createState() => _SettingSelectorState<T>();
}

class _SettingSelectorState<T> extends State<SettingSelector<T>> {
  AppSettings? _settings;
  late T _value;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final s = context.settings;
    if (s == _settings) return;
    _settings?.removeListener(_changed);
    _settings = s..addListener(_changed);
    _value = widget.select(s);
  }

  @override
  void didUpdateWidget(SettingSelector<T> old) {
    super.didUpdateWidget(old);
    final s = _settings;
    if (s != null) _value = widget.select(s);
  }

  void _changed() {
    if (!mounted) return;
    final v = widget.select(_settings!);
    if (v != _value) setState(() => _value = v);
  }

  @override
  void dispose() {
    _settings?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value);
}

/// A row of colour dots; the chosen one gets a ring.
class ColorDots extends StatelessWidget {
  const ColorDots({
    super.key,
    required this.colors,
    required this.selected,
    required this.onSelected,
    this.labels,
    this.outlined = false,
  });
  final List<Color> colors;
  final int selected;
  final ValueChanged<int> onSelected;
  final List<String>? labels;

  /// A hairline around each colour, for backgrounds: they would vanish on the page otherwise.
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // Each takes taps on 48 by 48, the gaps included.
    return Wrap(
      spacing: 2,
      runSpacing: 2,
      children: [
        for (final (i, c) in colors.indexed)
          Tooltip(
            message: labels?[i] ?? '',
            child: Semantics(
              button: true,
              selected: i == selected,
              label: labels?[i],
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onSelected(i),
                child: AnimatedContainer(
                  duration: Motion.press,
                  curve: Motion.out,
                  width: 40,
                  height: 40,
                  margin: const EdgeInsets.all(4),
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: i == selected ? p.ink : Colors.transparent, width: 2),
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: c,
                      shape: BoxShape.circle,
                      border: outlined ? Border.all(color: p.line) : null,
                    ),
                    child: i == selected
                        ? Icon(
                            Icons.check_rounded,
                            size: 18,
                            // A white tick, except on the pale colours where it could not be seen.
                            color: contrast(Colors.white, c) >= 3 ? Colors.white : const Color(0xFF111315),
                          )
                        : null,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Grey placeholder lines shown while content loads. They stay invisible for the first
/// 250 ms, so a quick load never flashes, then fade in and breathe gently.
class Skeleton extends StatefulWidget {
  const Skeleton({super.key, this.lines = 3, this.padding = const EdgeInsets.all(16), this.leading = true});
  final int lines;
  final EdgeInsets padding;

  /// Draws a circle before each line, like a list of rows with avatars.
  final bool leading;

  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton> with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  bool _shown = false;
  Timer? _wait;

  @override
  void initState() {
    super.initState();
    _wait = Timer(const Duration(milliseconds: 250), () {
      setState(() => _shown = true);
      if (!Motion.reduced(context)) _pulse.repeat(reverse: true);
    });
  }

  @override
  void dispose() {
    _wait?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(height / 2)),
    );
    return Semantics(
      label: 'Loading',
      child: AnimatedOpacity(
        opacity: _shown ? 1 : 0,
        duration: Motion.swap,
        curve: Motion.out,
        child: FadeTransition(
          opacity: Tween(begin: 1.0, end: 0.55).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
          child: Padding(
            padding: widget.padding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < widget.lines; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        if (widget.leading) ...[
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 14),
                        ],
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, c) => Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                bar(c.maxWidth * (i.isEven ? 0.7 : 0.55), 12),
                                const SizedBox(height: 8),
                                bar(c.maxWidth * (i.isEven ? 0.4 : 0.5), 10),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A pill-shaped switch between a few options; the chosen one sits on a solid pill that slides across.
class PillToggle<T> extends StatelessWidget {
  const PillToggle({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.dense = false,
  });
  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final n = options.length;
    final index = options.indexWhere((o) => o.$1 == value);
    final way = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    return IntrinsicWidth(
      child: DecoratedBox(
        decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(999)),
        child: Stack(
          children: [
            if (index >= 0)
              Positioned.fill(
                child: FractionallySizedBox(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: 1 / n,
                  heightFactor: 1,
                  child: Glide(
                    to: index.toDouble(),
                    builder: (_, at, mark) => FractionalTranslation(translation: Offset(at * way, 0), child: mark),
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Theme.of(context).brightness == Brightness.dark ? p.fill : p.surface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: p.line),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Row(
              children: [
                for (final (i, (v, label)) in options.indexed)
                  Expanded(
                    child: Semantics(
                      button: true,
                      selected: i == index,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          if (v == value) return;
                          HapticFeedback.selectionClick();
                          onChanged(v);
                        },
                        child: ConstrainedBox(
                          constraints: BoxConstraints(minHeight: dense ? 44 : 48, minWidth: dense ? 54 : 66),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                            // A word that does not fit gets smaller: cut short, "Larger" and "Largest" are the same.
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: AnimatedDefaultTextStyle(
                                duration: Motion.swap,
                                curve: Motion.out,
                                style: TextStyle(
                                  fontFamily: 'Inter',
                                  fontSize: dense ? 14 : 14.5,
                                  fontWeight: i == index ? FontWeight.w600 : FontWeight.w500,
                                  color: i == index ? p.ink : p.muted,
                                ),
                                child: Text(label, maxLines: 1),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Shrinks its child to 95% while a finger is down, so a tap feels physical without a ripple.
/// It only listens to the pointer, so the child's own gestures (tap, hold) still win as before.
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, this.scale = 0.95});
  final Widget child;
  final double scale;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  void _set(bool v) {
    if (mounted && _down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _set(true),
    onPointerUp: (_) => _set(false),
    onPointerCancel: (_) => _set(false),
    child: AnimatedScale(
      scale: _down ? widget.scale : 1,
      duration: Motion.press,
      curve: Motion.out,
      child: widget.child,
    ),
  );
}

/// A round app button: a coloured circle with a white glyph, a label under it and an optional count badge.
/// The whole box, padding included, takes the tap, so there are no dead gaps between buttons.
class AppCircle extends StatelessWidget {
  const AppCircle({
    super.key,
    required this.icon,
    required this.color,
    required this.label,
    required this.onTap,
    this.badge = 0,
    this.dimmed = false,
    this.size = 52,
  });
  final IconData icon;
  final Color color;
  final String label;
  final VoidCallback onTap;
  final int badge;
  final bool dimmed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      button: true,
      label: badge > 0 ? '$label, $badge' : label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Pressable(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(2, 8, 2, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: size + 8,
                  height: size,
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.center,
                    children: [
                      Opacity(
                        opacity: dimmed ? 0.45 : 1,
                        child: AppGlyph(icon: icon, color: color, size: size),
                      ),
                      if (badge > 0)
                        Positioned(
                          top: -3,
                          right: -1,
                          child: Container(
                            constraints: const BoxConstraints(minWidth: 21),
                            height: 21,
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: p.danger,
                              borderRadius: BorderRadius.circular(11),
                              // A ring in the page colour lifts the badge off the circle.
                              border: Border.all(color: p.background, width: 2),
                            ),
                            child: Text(
                              badge > 99 ? '99+' : '$badge',
                              // The dot does not grow with the text, so neither does the number in it.
                              textScaler: TextScaler.noScaling,
                              style: TextStyle(
                                color: Theme.of(context).brightness == Brightness.dark
                                    ? p.background
                                    : textOn(p.danger),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                height: 1,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    letterSpacing: -0.1,
                    color: dimmed ? p.muted : p.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Rebuilds [builder] when the minute turns and when the app comes back to the front, so text such as
/// "Good morning", today's date or "next up at 11:00" never stays behind the clock.
class ClockBuilder extends StatefulWidget {
  const ClockBuilder({super.key, required this.builder});
  final Widget Function(BuildContext context, DateTime now) builder;

  @override
  State<ClockBuilder> createState() => _ClockBuilderState();
}

class _ClockBuilderState extends State<ClockBuilder> with WidgetsBindingObserver {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  /// Wakes up just after the next whole minute, rather than every minute from whenever it started.
  void _schedule() {
    _timer?.cancel();
    final now = DateTime.now();
    final next = DateTime(now.year, now.month, now.day, now.hour, now.minute + 1);
    _timer = Timer(next.difference(now) + const Duration(milliseconds: 50), () {
      if (!mounted) return;
      setState(() {});
      _schedule();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      setState(() {});
      _schedule();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, DateTime.now());
}
