import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'motion.dart';

/// Every colour the app draws with. [light] and [dark] are the default look, white and blue; the themes and
/// backgrounds people pick under Appearance swap the grounds, the ink and the accent (see [lookPalette]).
class Palette extends ThemeExtension<Palette> {
  final Color background;
  final Color surface;
  final Color raised;

  /// One step darker than [raised]: icon tiles on a raised card, and what is chosen in a menu or bar.
  final Color fill;
  final Color ink;
  final Color muted;
  final Color line;
  final Color accent;
  final Color onAccent;

  /// The accent for words: the same hue, a little stronger where [accent] itself is too faint to read as text.
  final Color accentText;
  final Color danger;
  final Color positive;

  const Palette({
    required this.background,
    required this.surface,
    required this.raised,
    required this.fill,
    required this.ink,
    required this.muted,
    required this.line,
    required this.accent,
    required this.onAccent,
    required this.accentText,
    required this.danger,
    required this.positive,
  });

  static const light = Palette(
    background: Color(0xFFFFFFFF),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFF4F5F7),
    fill: Color(0xFFECEEF1),
    ink: Color(0xFF111315),
    muted: Color(0xFF666B75),
    line: Color(0xFFE4E7EB),
    accent: Color(0xFF1A63FF),
    onAccent: Color(0xFFFFFFFF),
    accentText: Color(0xFF1A63FF),
    danger: Color(0xFFDC2626),
    positive: Color(0xFF16A34A),
  );

  static const dark = Palette(
    background: Color(0xFF0E1012),
    surface: Color(0xFF14171A),
    raised: Color(0xFF181B1F),
    fill: Color(0xFF23272D),
    ink: Color(0xFFF3F4F6),
    muted: Color(0xFF9CA3AF),
    line: Color(0xFF2B3037),
    accent: Color(0xFF2A6BF2),
    onAccent: Color(0xFFFFFFFF),
    accentText: Color(0xFF2A6BF2),
    danger: Color(0xFFF87171),
    positive: Color(0xFF4ADE80),
  );

  /// The palette the current theme was built with (accent and background follow the user's choice).
  static Palette of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<Palette>() ?? (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  Palette copyWith({
    Color? background,
    Color? surface,
    Color? raised,
    Color? fill,
    Color? ink,
    Color? muted,
    Color? line,
    Color? accent,
    Color? onAccent,
    Color? accentText,
    Color? danger,
    Color? positive,
  }) => Palette(
    background: background ?? this.background,
    surface: surface ?? this.surface,
    raised: raised ?? this.raised,
    fill: fill ?? this.fill,
    ink: ink ?? this.ink,
    muted: muted ?? this.muted,
    line: line ?? this.line,
    accent: accent ?? this.accent,
    onAccent: onAccent ?? this.onAccent,
    accentText: accentText ?? this.accentText,
    danger: danger ?? this.danger,
    positive: positive ?? this.positive,
  );

  @override
  Palette lerp(Palette? other, double t) {
    if (other == null) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return Palette(
      background: l(background, other.background),
      surface: l(surface, other.surface),
      raised: l(raised, other.raised),
      fill: l(fill, other.fill),
      ink: l(ink, other.ink),
      muted: l(muted, other.muted),
      line: l(line, other.line),
      accent: l(accent, other.accent),
      onAccent: l(onAccent, other.onAccent),
      accentText: l(accentText, other.accentText),
      danger: l(danger, other.danger),
      positive: l(positive, other.positive),
    );
  }
}

/// Accent colours people can pick under Appearance. Each has a dark and a light shade.
class AccentChoice {
  const AccentChoice(this.id, this.label, this.dark, this.light);
  final String id;
  final String label;
  final Color dark;
  final Color light;

  Color forBrightness(Brightness b) => b == Brightness.dark ? dark : light;
}

const accentChoices = [
  AccentChoice('cobalt', 'Blue', Color(0xFF2A6BF2), Color(0xFF1A63FF)),
  AccentChoice('clay', 'Clay', Color(0xFFD97757), Color(0xFFC96442)),
  AccentChoice('sage', 'Sage', Color(0xFFA3B897), Color(0xFF5F7354)),
  AccentChoice('plum', 'Plum', Color(0xFFB7A6C9), Color(0xFF7C6A8F)),
  AccentChoice('ochre', 'Ochre', Color(0xFFD8B878), Color(0xFF8B6A2E)),
  AccentChoice('harbour', 'Harbour', Color(0xFF8FA9CC), Color(0xFF3D5A80)),
  AccentChoice('ink', 'Ink', Color(0xFFF3F4F6), Color(0xFF111315)),
];

/// Backgrounds for light mode, by the id saved under [lightBackgroundKey].
const lightBackgrounds = {'white': 'White', 'paper': 'Warm paper', 'stone': 'Stone', 'mist': 'Mist'};

/// Backgrounds for dark mode, by the id saved under [darkBackgroundKey]. True black lights no pixels on OLED.
const darkBackgrounds = {
  'warm': 'Slate',
  'black': 'True black',
  'charcoal': 'Charcoal',
  'moss': 'Forest',
  'navy': 'Night blue',
};

const _paper = Palette(
  background: Color(0xFFFAF9F5),
  surface: Color(0xFFFFFFFF),
  raised: Color(0xFFF3F1EA),
  fill: Color(0xFFEAE7DD),
  ink: Color(0xFF29261B),
  muted: Color(0xFF6A655B),
  line: Color(0xFFE3DFD3),
  danger: Color(0xFFB3261E),
  positive: Color(0xFF3F7048),
  accent: Color(0xFF1A63FF),
  onAccent: Color(0xFFFFFFFF),
  accentText: Color(0xFF1A63FF),
);

const _stone = Palette(
  background: Color(0xFFF5F6F2),
  surface: Color(0xFFFFFFFF),
  raised: Color(0xFFECEEE7),
  fill: Color(0xFFE2E5DB),
  ink: Color(0xFF1E231D),
  muted: Color(0xFF5B6259),
  line: Color(0xFFDBDFD4),
  danger: Color(0xFFB3261E),
  positive: Color(0xFF2F7145),
  accent: Color(0xFF1A63FF),
  onAccent: Color(0xFFFFFFFF),
  accentText: Color(0xFF1A63FF),
);

const _mist = Palette(
  background: Color(0xFFF3F6F9),
  surface: Color(0xFFFFFFFF),
  raised: Color(0xFFE9EEF3),
  fill: Color(0xFFDEE5EC),
  ink: Color(0xFF14202E),
  muted: Color(0xFF55606D),
  line: Color(0xFFD7DFE7),
  danger: Color(0xFFB4232A),
  positive: Color(0xFF1F7350),
  accent: Color(0xFF1A63FF),
  onAccent: Color(0xFFFFFFFF),
  accentText: Color(0xFF1A63FF),
);

const _charcoal = Palette(
  background: Color(0xFF262624),
  surface: Color(0xFF30302D),
  raised: Color(0xFF363632),
  fill: Color(0xFF42413C),
  ink: Color(0xFFF2EFE8),
  muted: Color(0xFFB8B2A6),
  line: Color(0xFF484740),
  danger: Color(0xFFF2938A),
  positive: Color(0xFF8FC79A),
  accent: Color(0xFF2A6BF2),
  onAccent: Color(0xFFFFFFFF),
  accentText: Color(0xFF2A6BF2),
);

const _moss = Palette(
  background: Color(0xFF161A17),
  surface: Color(0xFF1D221E),
  raised: Color(0xFF232924),
  fill: Color(0xFF2F3630),
  ink: Color(0xFFEEF1EB),
  muted: Color(0xFFA5AEA3),
  line: Color(0xFF343C35),
  danger: Color(0xFFF08A82),
  positive: Color(0xFF86C795),
  accent: Color(0xFF2A6BF2),
  onAccent: Color(0xFFFFFFFF),
  accentText: Color(0xFF2A6BF2),
);

const _navy = Palette(
  background: Color(0xFF101722),
  surface: Color(0xFF172030),
  raised: Color(0xFF1C2738),
  fill: Color(0xFF29364A),
  ink: Color(0xFFEAF0F7),
  muted: Color(0xFF9DAABB),
  line: Color(0xFF2C394D),
  danger: Color(0xFFF58B8B),
  positive: Color(0xFF74CC9C),
  accent: Color(0xFF2A6BF2),
  onAccent: Color(0xFFFFFFFF),
  accentText: Color(0xFF2A6BF2),
);

/// A ready-made look: a light background, a dark background and an accent that belong together. Picking one
/// writes those three settings, so any of them can still be changed on top.
class LookTheme {
  const LookTheme(this.label, {required this.light, required this.dark, required this.accent});
  final String label;
  final String light;
  final String dark;
  final String accent;
}

/// The first one is what the app looks like when nothing was chosen.
const lookThemes = [
  LookTheme('White and blue', light: 'white', dark: 'warm', accent: 'cobalt'),
  LookTheme('Warm paper', light: 'paper', dark: 'charcoal', accent: 'clay'),
  LookTheme('Forest', light: 'stone', dark: 'moss', accent: 'sage'),
  LookTheme('Harbour', light: 'mist', dark: 'navy', accent: 'harbour'),
  LookTheme('Black and white', light: 'white', dark: 'black', accent: 'ink'),
];

/// Text sizes on top of the phone's own font size setting.
const textSizes = {'system': ('Standard', 1.0), 'large': ('Larger', 1.12), 'larger': ('Largest', 1.25)};

/// Appearance keys kept in raw settings.
const accentKey = 'look.tint';
const lightBackgroundKey = 'look.light';
const darkBackgroundKey = 'look.dark';

/// The defaults for the keys above.
const defaultAccent = 'cobalt';
const defaultLightBackground = 'white';
const defaultDarkBackground = 'warm';

/// The one family in the app: Inter, for body text and titles alike.
const display = 'Inter';

/// The corner of every card: single cards and groups of rows alike.
const cardRadius = 22.0;
const textSizeKey = 'look.textSize';

/// How much bigger than the phone's own setting text is drawn, for the saved [textSizeKey] value.
double textSizeFactor(String? id) => textSizes[id]?.$2 ?? 1.0;

/// The phone's text scaler, made [factor] times larger. Android's own non-linear scaling (big text grows less)
/// stays as it is underneath.
class BoostedTextScaler extends TextScaler {
  const BoostedTextScaler(this.base, this.factor);
  final TextScaler base;
  final double factor;

  @override
  double scale(double fontSize) => base.scale(fontSize) * factor;

  @override
  // ignore: deprecated_member_use
  double get textScaleFactor => base.textScaleFactor * factor;

  @override
  bool operator ==(Object other) => other is BoostedTextScaler && other.base == base && other.factor == factor;

  @override
  int get hashCode => Object.hash(base, factor);
}

AccentChoice accentById(String? id) => accentChoices.firstWhere((a) => a.id == id, orElse: () => accentChoices.first);

/// How well [a] reads on [b], from 1 to 21. Text needs 4.5 or more.
double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

/// White where it can be read on [color], near-black where it can't.
Color textOn(Color color) => contrast(Colors.white, color) >= 4.5 ? Colors.white : const Color(0xFF111315);

/// [color] moved towards [ink] just far enough to be read as text on every one of [grounds].
Color _readable(Color color, Color ink, List<Color> grounds) {
  for (var t = 0.0; t < 1; t += 0.05) {
    final c = Color.lerp(color, ink, t)!;
    if (grounds.every((g) => contrast(c, g) >= 4.5)) return c;
  }
  return ink;
}

/// Blue on the first three backgrounds is the look everyone had before there were themes. It stays exactly as
/// it was, including blue words that are a little faint on dark.
bool _firstLook(String accent, String ground) =>
    accent == defaultAccent && !const {'paper', 'stone', 'mist', 'charcoal', 'moss', 'navy'}.contains(ground);

/// The colours for one combination of settings. Ids it doesn't know fall back to the default look.
Palette lookPalette(
  Brightness brightness, {
  String accent = defaultAccent,
  String light = defaultLightBackground,
  String dark = defaultDarkBackground,
}) {
  final ground = brightness == Brightness.dark ? dark : light;
  final base = switch ((brightness, ground)) {
    (Brightness.light, 'paper') => _paper,
    (Brightness.light, 'stone') => _stone,
    (Brightness.light, 'mist') => _mist,
    (Brightness.light, _) => Palette.light,
    (Brightness.dark, 'black') => Palette.dark.copyWith(background: const Color(0xFF000000)),
    (Brightness.dark, 'charcoal') => _charcoal,
    (Brightness.dark, 'moss') => _moss,
    (Brightness.dark, 'navy') => _navy,
    (Brightness.dark, _) => Palette.dark,
  };
  final choice = accentById(accent);
  final a = choice.forBrightness(brightness);
  return base.copyWith(
    accent: a,
    // On the ink accent, buttons are dark on light (or light on dark), not white on ink.
    onAccent: choice.id == 'ink' ? (brightness == Brightness.dark ? Palette.dark.background : Colors.white) : textOn(a),
    accentText: _firstLook(choice.id, ground)
        ? a
        : _readable(a, base.ink, [base.background, base.surface, base.raised]),
  );
}

final _themeCache = <String, ThemeData>{};

/// Accent colours for each mini-app tile.
class TileColors {
  // Earthy, slightly greyed tones: they sit on paper without shouting.
  static const weather = Color(0xFF4F6F94);
  static const mail = Color(0xFFB0573A);
  static const notes = Color(0xFFB08A3E);
  static const todo = Color(0xFF5F7354);
  static const finance = Color(0xFF7C6A8F);
  static const claude = Color(0xFFC96442);
}

/// The deep-blue sky of the weather card on Home, by day and by night. The same in light and dark,
/// like a window onto the weather rather than part of the page.
class SkyColors {
  static const day = [Color(0xFF55708F), Color(0xFF41586F)];
  static const night = [Color(0xFF353B4A), Color(0xFF262A33)];
}

/// The app theme. Results are cached, so rebuilding the app with the same choices hands back the same object
/// and nothing below it has to rebuild.
ThemeData buildTheme(
  Brightness brightness, {
  String accent = defaultAccent,
  String light = defaultLightBackground,
  String background = defaultDarkBackground,
}) => _themeCache.putIfAbsent(
  '${brightness.name}/$accent/${brightness == Brightness.dark ? background : light}',
  () => _build(brightness, accent, light, background),
);

ThemeData _build(Brightness brightness, String accent, String light, String dark) {
  final p = lookPalette(brightness, accent: accent, light: light, dark: dark);
  final opposite = accentById(accent).forBrightness(brightness == Brightness.dark ? Brightness.light : Brightness.dark);
  final firstLook = _firstLook(accentById(accent).id, brightness == Brightness.dark ? dark : light);
  final scheme = ColorScheme(
    brightness: brightness,
    primary: p.accent,
    onPrimary: p.onAccent,
    secondary: p.accent,
    onSecondary: p.onAccent,
    error: p.danger,
    onError: textOn(p.danger),
    surface: p.surface,
    onSurface: p.ink,
    surfaceContainerLowest: p.background,
    surfaceContainerLow: p.surface,
    surfaceContainer: p.surface,
    surfaceContainerHigh: p.raised,
    surfaceContainerHighest: p.raised,
    onSurfaceVariant: p.muted,
    outline: p.line,
    outlineVariant: p.line,
  );

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    brightness: brightness,
    fontFamily: 'Inter',
    scaffoldBackgroundColor: p.background,
    // A plain, quick ink wash: the shimmering sparkle splash is one of the things that made Hub feel generated.
    splashFactory: InkRipple.splashFactory,
    visualDensity: VisualDensity.standard,
  );

  final text = base.textTheme.apply(bodyColor: p.ink, displayColor: p.ink);
  const tabular = [FontFeature.tabularFigures()];
  TextStyle? head(TextStyle? t, double size, {double spacing = -0.4}) => t?.copyWith(
    fontFamily: display,
    fontSize: size,
    fontWeight: FontWeight.w600,
    letterSpacing: spacing,
    height: 1.18,
    fontFeatures: tabular,
  );
  final hairline = BorderSide(color: p.line);

  return base.copyWith(
    extensions: [p],
    textTheme: text.copyWith(
      displayLarge: head(text.displayLarge, 52, spacing: -1.2),
      displayMedium: head(text.displayMedium, 42, spacing: -1),
      displaySmall: head(text.displaySmall, 34, spacing: -0.6),
      headlineLarge: head(text.headlineLarge, 30, spacing: -0.5),
      headlineMedium: head(text.headlineMedium, 26, spacing: -0.4),
      headlineSmall: head(text.headlineSmall, 22, spacing: -0.3),
      titleLarge: head(text.titleLarge, 20, spacing: -0.2),
      titleMedium: text.titleMedium?.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
        fontFeatures: tabular,
      ),
      titleSmall: text.titleSmall?.copyWith(fontSize: 15, fontWeight: FontWeight.w600, fontFeatures: tabular),
      bodyLarge: text.bodyLarge?.copyWith(fontSize: 16, letterSpacing: 0, height: 1.4, fontFeatures: tabular),
      bodyMedium: text.bodyMedium?.copyWith(fontSize: 15, letterSpacing: 0, height: 1.4, fontFeatures: tabular),
      bodySmall: text.bodySmall?.copyWith(
        fontSize: 13,
        letterSpacing: 0,
        height: 1.38,
        color: p.muted,
        fontFeatures: tabular,
      ),
      labelLarge: text.labelLarge?.copyWith(fontSize: 15, fontWeight: FontWeight.w600, fontFeatures: tabular),
      labelMedium: text.labelMedium?.copyWith(fontSize: 13, fontWeight: FontWeight.w500, fontFeatures: tabular),
      labelSmall: text.labelSmall?.copyWith(fontSize: 12, letterSpacing: 0.1, fontFeatures: tabular),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: p.background,
      surfaceTintColor: Colors.transparent,
      foregroundColor: p.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: display,
        fontSize: 22,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.4,
        color: p.ink,
        fontFeatures: tabular,
      ),
    ),
    cardTheme: CardThemeData(
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(cardRadius), side: hairline),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: p.line,
      dividerHeight: 1,
      indicatorSize: TabBarIndicatorSize.label,
      indicator: UnderlineTabIndicator(borderSide: BorderSide(color: p.accent, width: 2)),
      labelColor: p.ink,
      unselectedLabelColor: p.muted,
      labelStyle: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w600),
      unselectedLabelStyle: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w500),
      overlayColor: WidgetStateProperty.all(Colors.transparent),
      splashFactory: NoSplash.splashFactory,
    ),
    dividerTheme: DividerThemeData(color: p.line, thickness: 1, space: 1),
    listTileTheme: ListTileThemeData(iconColor: p.muted, contentPadding: const EdgeInsets.symmetric(horizontal: 16)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.raised,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      hintStyle: TextStyle(fontFamily: 'Inter', color: p.muted),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: hairline),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: hairline),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: p.accent, width: 1.4),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 46),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 46),
        foregroundColor: p.ink,
        backgroundColor: p.raised,
        side: hairline,
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: p.accentText,
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w500),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: p.ink)),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: p.accent,
      foregroundColor: p.onAccent,
      elevation: 0,
      focusElevation: 0,
      hoverElevation: 0,
      highlightElevation: 0,
      shape: const StadiumBorder(),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      indicatorColor: p.fill,
      indicatorShape: const StadiumBorder(),
      overlayColor: WidgetStateProperty.all(Colors.transparent),
      elevation: 0,
      height: 60,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          fontFamily: 'Inter',
          fontSize: 11.5,
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
          color: s.contains(WidgetState.selected) ? p.ink : p.muted,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(color: s.contains(WidgetState.selected) ? p.ink : p.muted, size: 26),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: p.background,
      indicatorColor: p.raised,
      selectedIconTheme: IconThemeData(color: p.ink),
      unselectedIconTheme: IconThemeData(color: p.muted),
      selectedLabelTextStyle: TextStyle(fontFamily: 'Inter', color: p.ink, fontWeight: FontWeight.w600, fontSize: 13),
      unselectedLabelTextStyle: TextStyle(fontFamily: 'Inter', color: p.muted, fontSize: 13),
    ),
    // Chips are outlined words; the chosen one is filled in the soft clay of the study site.
    chipTheme: ChipThemeData(
      backgroundColor: Colors.transparent,
      selectedColor: Color.alphaBlend(p.accent.withValues(alpha: 0.14), p.background),
      checkmarkColor: p.accent,
      side: WidgetStateBorderSide.resolveWith(
        (s) => BorderSide(color: s.contains(WidgetState.selected) ? Colors.transparent : p.line),
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      showCheckmark: false,
      labelStyle: TextStyle(
        fontFamily: 'Inter',
        fontWeight: FontWeight.w500,
        color: WidgetStateColor.resolveWith((s) => s.contains(WidgetState.selected) ? p.ink : p.muted),
      ),
      secondaryLabelStyle: TextStyle(fontFamily: 'Inter', color: p.ink, fontWeight: FontWeight.w500),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.ink,
      elevation: 0,
      contentTextStyle: TextStyle(fontFamily: 'Inter', color: p.background),
      actionTextColor: firstLook ? opposite : _readable(opposite, p.background, [p.ink]),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      dragHandleColor: p.line,
      elevation: 0,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: TextStyle(fontFamily: display, fontSize: 20, fontWeight: FontWeight.w600, color: p.ink),
      // On a wide window a question stays a small card instead of one long line across the screen.
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 560),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: hairline),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: hairline),
    ),
    tooltipTheme: TooltipThemeData(
      // A mouse that only passes over leaves no trail of labels.
      waitDuration: const Duration(milliseconds: 400),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: p.ink, borderRadius: BorderRadius.circular(8)),
      textStyle: TextStyle(fontFamily: 'Inter', fontSize: 12.5, fontWeight: FontWeight.w500, color: p.background),
    ),
    switchTheme: SwitchThemeData(
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.transparent : p.line,
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: const CircleBorder(),
      side: BorderSide(color: p.muted, width: 1.5),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        // On Android the page also follows the finger on a swipe back, and shows what is behind it.
        TargetPlatform.android: FluidPageTransitionsBuilder(),
        TargetPlatform.windows: FluidPageTransitionsBuilder(),
        TargetPlatform.linux: FluidPageTransitionsBuilder(),
      },
    ),
  );
}
