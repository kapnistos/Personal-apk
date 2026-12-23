import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/settings_page.dart';

import 'widget_test.dart' show pumpWithDb;

void main() {
  /// Every accent on every background, light and dark.
  final all = [
    for (final a in accentChoices) ...[
      for (final l in lightBackgrounds.keys)
        (Brightness.light, a.id, l, lookPalette(Brightness.light, accent: a.id, light: l)),
      for (final d in darkBackgrounds.keys)
        (Brightness.dark, a.id, d, lookPalette(Brightness.dark, accent: a.id, dark: d)),
    ],
  ];

  test('text is readable in every theme, accent and background', () {
    final faint = <String>{};
    for (final (b, accent, ground, p) in all) {
      final page = {'background': p.background, 'surface': p.surface, 'raised': p.raised};
      void check(String what, Color text, Map<String, Color> grounds) {
        for (final g in grounds.entries) {
          if (contrast(text, g.value) >= 4.5) continue;
          faint.add('$ground: $what on ${g.key}${what == 'accent' ? ' ($accent)' : ''}');
        }
      }

      check('ink', p.ink, {...page, 'fill': p.fill});
      check('muted', p.muted, {...page, 'fill': p.fill});
      check('accent', p.accentText, page);
      check('danger', p.danger, page);
      check('positive', p.positive, page);
      check('button', p.onAccent, {'accent $accent': p.accent});

      // What the theme hands to widgets that don't pick a colour themselves.
      final t = buildTheme(b, accent: accent, light: ground, background: ground);
      check('snackbar', t.snackBarTheme.contentTextStyle!.color!, {'snackbar': t.snackBarTheme.backgroundColor!});
      check('snackbar action $accent', t.snackBarTheme.actionTextColor!, {
        'snackbar': t.snackBarTheme.backgroundColor!,
      });
      check('text button $accent', t.textButtonTheme.style!.foregroundColor!.resolve({})!, page);
      check('chosen chip $accent', p.ink, {'chip': t.chipTheme.selectedColor!});
    }
    // The look from before there were themes is kept exactly as it was, faint spots included. Nothing may be
    // added here: these go when the default look itself is allowed to change.
    expect(faint, {
      'white: danger on raised',
      'white: positive on background',
      'white: positive on surface',
      'white: positive on raised',
      for (final g in ['white', 'warm', 'black']) '$g: snackbar action cobalt on snackbar',
      for (final g in ['warm', 'black'])
        for (final on in ['background', 'surface', 'raised']) ...{
          '$g: accent on $on (cobalt)',
          '$g: text button cobalt on $on',
        },
    });
  });

  test('settings from before there were themes give the same colours', () {
    for (final a in accentChoices) {
      for (final (b, ground) in [
        (Brightness.light, null),
        (Brightness.dark, null),
        (Brightness.dark, 'warm'),
        (Brightness.dark, 'black'),
      ]) {
        final p = buildTheme(b, accent: a.id, background: ground ?? defaultDarkBackground).extension<Palette>()!;
        final light = b == Brightness.light;
        final reason = '${b.name} ${a.id} $ground';
        List<int> argb(List<Color> colors) => [for (final c in colors) c.toARGB32()];
        expect(
          argb([p.background, p.surface, p.raised, p.fill, p.ink, p.muted, p.line, p.danger, p.positive]),
          light
              ? [
                  0xFFFFFFFF,
                  0xFFFFFFFF,
                  0xFFF4F5F7,
                  0xFFECEEF1,
                  0xFF111315,
                  0xFF666B75,
                  0xFFE4E7EB,
                  0xFFDC2626,
                  0xFF16A34A,
                ]
              : [
                  ground == 'black' ? 0xFF000000 : 0xFF0E1012,
                  ...[0xFF14171A, 0xFF181B1F, 0xFF23272D, 0xFFF3F4F6, 0xFF9CA3AF, 0xFF2B3037, 0xFFF87171, 0xFF4ADE80],
                ],
          reason: reason,
        );
        expect(p.accent, a.forBrightness(b), reason: reason);
      }
    }
    // Blue, which is what everyone has who never chose anything, down to the last text colour.
    for (final (b, blue, other) in [
      (Brightness.light, const Color(0xFF1A63FF), const Color(0xFF2A6BF2)),
      (Brightness.dark, const Color(0xFF2A6BF2), const Color(0xFF1A63FF)),
    ]) {
      final t = buildTheme(b);
      final p = t.extension<Palette>()!;
      expect([p.accent, p.accentText, p.onAccent], [blue, blue, Colors.white]);
      expect(t.snackBarTheme.actionTextColor, other);
    }
  });

  test('ids this version does not know fall back to the default look', () {
    for (final b in Brightness.values) {
      final p = lookPalette(b, accent: 'x', light: 'y', dark: 'z'), d = lookPalette(b);
      expect([p.background, p.accent, p.accentText, p.onAccent], [d.background, d.accent, d.accentText, d.onAccent]);
    }
  });

  test('themes are made of choices that exist, and no two are alike', () {
    for (final t in lookThemes) {
      expect(accentById(t.accent).id, t.accent);
      expect(lightBackgrounds, contains(t.light));
      expect(darkBackgrounds, contains(t.dark));
    }
    expect({for (final t in lookThemes) '${t.light} ${t.dark} ${t.accent}'}, hasLength(lookThemes.length));
    final first = lookThemes.first;
    expect([first.light, first.dark, first.accent], [defaultLightBackground, defaultDarkBackground, defaultAccent]);
  });

  test('a chosen look is still there after a restart', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final before = AppSettings(db);
    await before.load();
    await before.setRaw(accentKey, 'plum');
    await before.setRaw(lightBackgroundKey, 'mist');
    await before.setRaw(darkBackgroundKey, 'navy');
    final after = AppSettings(db);
    await after.load();
    expect(
      [after.raw(accentKey), after.raw(lightBackgroundKey), after.raw(darkBackgroundKey)],
      ['plum', 'mist', 'navy'],
    );
  });

  for (final width in [320.0, 390.0, 1200.0]) {
    testWidgets('picking a theme, mixing and going back, at $width wide', (t) async {
      t.view.physicalSize = Size(width, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      Future<void> settle() async {
        for (var i = 0; i < 8; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
      }

      late AppSettings settings;
      await pumpWithDb(
        t,
        (db, s) {
          settings = s;
          return HubApp(db: db, settings: s);
        },
        (_) async {
          await t.runAsync(() => settings.setThemeMode(ThemeMode.light));
          await settle();
          navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AppearancePage()));
          await settle();
          Palette now() => Palette.of(t.element(find.byType(AppearancePage)));
          Future<void> tap(Finder f) async {
            await t.tap(f);
            await settle();
          }

          expect(now().background, Palette.light.background);
          expect(find.text('Back to default'), findsNothing);
          expect(find.text('Your own'), findsNothing);

          await tap(find.text('Warm paper').first);
          expect(now().background, const Color(0xFFFAF9F5));
          expect(now().ink, const Color(0xFF29261B));
          expect(now().accent, const Color(0xFFC96442));
          expect(find.text('Your own'), findsNothing);

          // Mixing: another accent on the same paper.
          await tap(find.byTooltip('Plum'));
          expect(now().background, const Color(0xFFFAF9F5));
          expect(now().accent, accentById('plum').light);
          expect(find.text('Your own'), findsOneWidget);

          await tap(find.byTooltip('Mist'));
          expect(now().background, lookPalette(Brightness.light, light: 'mist').background);

          await tap(find.byTooltip('Night blue'));
          await t.runAsync(() => settings.setThemeMode(ThemeMode.dark));
          await settle();
          expect(now().background, lookPalette(Brightness.dark, dark: 'navy').background);

          await tap(find.text('Back to default'));
          expect(now().background, Palette.dark.background);
          expect(now().accent, Palette.dark.accent);
          expect(find.text('Back to default'), findsNothing);
          expect(settings.themeMode, ThemeMode.dark, reason: 'only the colours go back');
          expect(t.takeException(), isNull);
        },
      );
    });
  }
}
