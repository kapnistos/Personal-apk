import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'live_column.dart';
import 'motion.dart';
import 'theme.dart';
import '../shell/shell.dart' show Shell;

/// Shrinks its child to [scale] while a finger is down, over 160 ms. Purely visual: it never takes the tap,
/// so it can wrap anything that already handles taps (a ListTile, an InkWell, a button).
class Press extends StatefulWidget {
  const Press({super.key, required this.child, this.enabled = true, this.scale = 0.95});
  final Widget child;
  final bool enabled;

  /// Nearer to 1 for something large: the same factor moves its edges further.
  final double scale;

  @override
  State<Press> createState() => _PressState();
}

class _PressState extends State<Press> {
  bool _down = false;
  Offset _start = Offset.zero;

  void _set(bool v) {
    if (_down != v && mounted) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return Listener(
      onPointerDown: (e) {
        _start = e.position;
        _set(true);
      },
      // A drag is a scroll, not a press.
      onPointerMove: (e) {
        if ((e.position - _start).distance > 12) _set(false);
      },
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
}

/// Shows a tick as soon as it is asked for, before the saved item comes back. The builder gets what to show and what to
/// call when the owner ticks it.
class Ticked extends StatefulWidget {
  const Ticked({super.key, required this.value, required this.builder});
  final bool value;
  final Widget Function(BuildContext context, bool shown, VoidCallback ask) builder;

  @override
  State<Ticked> createState() => _TickedState();
}

class _TickedState extends State<Ticked> {
  bool? _asked;

  @override
  void didUpdateWidget(Ticked old) {
    super.didUpdateWidget(old);
    _asked = null;
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _asked ?? widget.value, () => setState(() => _asked = !widget.value));
}

/// A 44 px round icon button on the raised surface, as in the page headers.
class RoundButton extends StatelessWidget {
  const RoundButton({super.key, required this.icon, required this.onPressed, this.tooltip, this.filled = false});
  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;

  /// Clay-filled, for the one prominent action.
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Press(
      enabled: onPressed != null,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, size: 22),
        style: IconButton.styleFrom(
          backgroundColor: filled ? p.accent : Colors.transparent,
          foregroundColor: filled ? p.onAccent : p.ink,
          fixedSize: const Size.square(44),
          minimumSize: const Size.square(44),
          padding: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: filled ? BorderSide.none : BorderSide(color: p.line),
          ),
        ),
      ),
    );
  }
}

/// The page header: round icon buttons on the raised surface, a bold title. Pushed pages get a round back
/// button and a centred title; top-level pages a big title on the left.
class HubBar extends StatelessWidget implements PreferredSizeWidget {
  const HubBar({
    super.key,
    this.title,
    this.actions,
    this.leading,
    this.titleSpacing,
    this.backgroundColor,
    this.centerTitle,
    this.automaticallyImplyLeading = true,
    this.bottom,
  });
  final Widget? title;
  final List<Widget>? actions;
  final Widget? leading;
  final double? titleSpacing;
  final Color? backgroundColor;
  final bool? centerTitle;
  final bool automaticallyImplyLeading;
  final PreferredSizeWidget? bottom;

  static const height = 64.0;

  @override
  Size get preferredSize => Size.fromHeight(height + (bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = Palette.of(context);
    final route = ModalRoute.of(context);
    final canPop = automaticallyImplyLeading && (route?.impliesAppBarDismissal ?? false);
    final pushed = leading != null || canPop;
    final hasMenu = leading == null && !canPop && Shell.hasMenu(context);
    final lead =
        leading ??
        (canPop
            ? (route is PageRoute && route.fullscreenDialog ? const CloseButton() : const BackButton())
            : hasMenu
            ? IconButton(
                tooltip: 'Menu',
                icon: const Icon(Icons.drag_handle_rounded),
                onPressed: () => Shell.openMenu(context),
              )
            : null);
    // Plain icons, no filled discs behind them: quieter, and closer to a page than to a widget kit.
    final buttonStyle = IconButton.styleFrom(
      backgroundColor: Colors.transparent,
      foregroundColor: p.ink,
      fixedSize: const Size.square(44),
      minimumSize: const Size.square(44),
      padding: EdgeInsets.zero,
      shape: const CircleBorder(),
      iconSize: 22,
    );
    return Theme(
      data: theme.copyWith(iconButtonTheme: IconButtonThemeData(style: buttonStyle)),
      child: AppBar(
        toolbarHeight: height,
        backgroundColor: backgroundColor,
        automaticallyImplyLeading: false,
        leadingWidth: pushed ? 64 : (hasMenu ? 56 : null),
        leading: lead == null
            ? null
            : Center(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Press(child: lead),
                ),
              ),
        centerTitle: centerTitle ?? pushed,
        titleSpacing: titleSpacing ?? (pushed ? 8 : (hasMenu ? 4 : 20)),
        title: title == null
            ? null
            : DefaultTextStyle.merge(
                style: pushed
                    ? const TextStyle(
                        fontFamily: display,
                        fontSize: 20,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.2,
                      )
                    : const TextStyle(
                        fontFamily: display,
                        fontSize: 30,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.5,
                      ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: title!,
              ),
        actionsPadding: const EdgeInsets.only(right: 12),
        bottom: bottom,
        actions: [
          for (final a in actions ?? const <Widget>[])
            // Spacers from before the round buttons are left out; the bar sets its own spacing.
            if (!(a is SizedBox && a.child == null))
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Press(child: a),
              ),
        ],
      ),
    );
  }
}

/// Word tabs over a hairline: the chosen one in ink with a short clay underline, as on the study site.
class PillTabs<T> extends StatelessWidget {
  const PillTabs({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.padding = EdgeInsets.zero,
  });
  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: EdgeInsets.only(left: padding.left, right: padding.right, bottom: padding.bottom),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: p.line)),
        ),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.only(top: padding.top),
            child: Row(
              children: [
                for (final (i, (v, label)) in options.indexed) ...[
                  if (i > 0) const SizedBox(width: 22),
                  Semantics(
                    button: true,
                    selected: v == value,
                    child: Press(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          if (v == value) return;
                          HapticFeedback.selectionClick();
                          onChanged(v);
                        },
                        child: AnimatedContainer(
                          duration: Motion.press,
                          curve: Motion.out,
                          constraints: const BoxConstraints(minHeight: 44),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(color: v == value ? p.accent : Colors.transparent, width: 2),
                            ),
                          ),
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: v == value ? FontWeight.w600 : FontWeight.w500,
                              color: v == value ? p.ink : p.muted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Rows grouped in one rounded card, split by thin lines.
class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.children, this.indent = 16, this.color, this.live = false});
  final List<Widget> children;

  /// Rows come and go in view. Each then needs a key.
  final bool live;

  /// Where the dividers start, so they line up with the row text after a leading circle.
  final double indent;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final line = Divider(height: 1, thickness: 0.6, indent: indent, color: p.line);
    return Material(
      color: color ?? p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: p.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: live
          ? LiveColumn(
              children: [
                for (final (i, c) in children.indexed)
                  Column(key: c.key, crossAxisAlignment: CrossAxisAlignment.stretch, children: [if (i > 0) line, c]),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, c) in children.indexed) ...[if (i > 0) line, c],
              ],
            ),
    );
  }
}

/// A muted, sentence-case label above a group.
class GroupLabel extends StatelessWidget {
  const GroupLabel(this.text, {super.key, this.trailing, this.padding = const EdgeInsets.fromLTRB(4, 18, 4, 8)});
  final String text;
  final Widget? trailing;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Palette.of(context).muted),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// Heavy, tight numerals for key numbers.
TextStyle numeralStyle(double size, {Color? color}) => TextStyle(
  fontFamily: display,
  fontSize: size,
  fontWeight: FontWeight.w500,
  letterSpacing: -size * 0.02,
  height: 1.05,
  color: color,
  fontFeatures: const [FontFeature.tabularFigures()],
);

/// A muted label with its rows in one rounded card below it. Pass [children] to split rows with thin lines. An empty
/// [title] leaves the label out.
class GroupSection extends StatelessWidget {
  const GroupSection({
    super.key,
    required this.title,
    this.child,
    this.children,
    this.trailing,
    this.note,
    this.indent = 68,
    this.live = false,
  });
  final String title;
  final Widget? child;
  final List<Widget>? children;
  final Widget? trailing;

  /// A quiet line under the card that says what the rows do.
  final String? note;
  final double indent;

  /// As in [GroupCard].
  final bool live;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty || trailing != null)
          Padding(
            padding: EdgeInsets.fromLTRB(4, 4, trailing == null ? 4 : 0, 8),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: trailing == null ? 0 : 44),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.muted),
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ),
          ),
        GroupCard(indent: indent, live: live, children: children ?? [?child]),
        if (note case final n?)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(n, style: TextStyle(fontSize: 13.5, height: 1.4, color: p.muted)),
          ),
      ],
    );
  }
}

/// A neutral round icon at the start of a settings row.
class RowIcon extends StatelessWidget {
  const RowIcon(this.icon, {super.key, this.color});
  final IconData icon;

  /// A colour circle instead of the neutral one, for items that carry a colour.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(color: color ?? p.raised, shape: BoxShape.circle),
      child: Icon(icon, size: 20, color: color == null ? p.ink : Colors.white),
    );
  }
}
