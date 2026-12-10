import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/menu_editor_page.dart';
import 'package:hub/shell/shell.dart';

import 'widget_test.dart' show pumpWithDb;

/// Sliding along the bottom bar: the mark goes with the finger, and the page changes when it lets go.
void main() {
  final bar = find.byType(NavigationBar);
  int lit(WidgetTester t) => t.widget<NavigationBar>(bar).selectedIndex;
  int page(WidgetTester t) => t.widget<IndexedStack>(find.byType(IndexedStack).first).index!;
  double mark(WidgetTester t) => t.getCenter(find.byKey(const ValueKey('bar-mark'))).dx;
  double tab(WidgetTester t, int i, {int of = 5}) {
    final r = t.getRect(bar);
    return r.left + r.width / of * (i + 0.5);
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  /// Puts a finger on tab [from] and moves it in small steps to tab [to].
  Future<TestGesture> slide(WidgetTester t, double from, double to, {int steps = 20}) async {
    final y = t.getCenter(bar).dy, w = t.getSize(bar).width / 5;
    final start = t.getRect(bar).left + w * (from + 0.5);
    final g = await t.startGesture(Offset(start, y));
    for (var i = 0; i < steps; i++) {
      await g.moveBy(Offset(w * (to - from) / steps, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    return g;
  }

  Future<void> run(WidgetTester t, Future<void> Function() body) async {
    t.view.physicalSize = const Size(1080, 2424);
    t.view.devicePixelRatio = 2.625;
    addTearDown(t.view.reset);
    await pumpWithDb(t, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(t);
      await body();
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('from one tab to another: the mark follows, the page waits for the finger', (t) async {
    final clicks = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'HapticFeedback.vibrate') clicks.add('${c.arguments}');
      return null;
    });
    await run(t, () async {
      await t.tapAt(Offset(tab(t, 1), t.getCenter(bar).dy));
      await settle(t);
      expect((lit(t), page(t)), (1, 1));
      clicks.clear();

      final g = await slide(t, 1, 3);
      await t.pump(const Duration(milliseconds: 100));
      expect(mark(t), closeTo(tab(t, 3), 1), reason: 'under the finger');
      expect((lit(t), page(t)), (3, 1));
      expect(clicks, hasLength(2), reason: 'one for each tab it came to');
      await g.up();
      await t.pump();
      expect((lit(t), page(t)), (3, 3));
      await settle(t);
      expect(mark(t), closeTo(tab(t, 3), 0.1));
    });
  });

  testWidgets('there and back opens nothing, and past the end it hardly moves', (t) async {
    await run(t, () async {
      final g = await slide(t, 0, 2);
      expect(lit(t), 2);
      for (var i = 0; i < 40; i++) {
        await g.moveBy(const Offset(-8, 0));
        await t.pump(const Duration(milliseconds: 16));
      }
      await t.pump(const Duration(milliseconds: 300));
      expect(mark(t), inExclusiveRange(tab(t, 0) - 9, tab(t, 0)));
      await g.up();
      await settle(t);
      expect((lit(t), page(t)), (0, 0));
      expect(mark(t), closeTo(tab(t, 0), 0.1));
    });
  });

  testWidgets('let go between tabs, it goes on from where it is; a swipe the phone takes picks nothing', (t) async {
    await run(t, () async {
      var g = await slide(t, 0, 1.4);
      await t.pump(const Duration(milliseconds: 300));
      final from = mark(t);
      // Still for a moment, so without speed.
      await g.up();
      await t.pump();
      await t.pump(const Duration(milliseconds: 1));
      expect(mark(t), closeTo(from, 2));
      await settle(t);
      expect(page(t), 1);

      g = await slide(t, 1, 3);
      await g.cancel();
      await settle(t);
      expect((lit(t), page(t)), (1, 1));
      expect(mark(t), closeTo(tab(t, 1), 0.1));
    });
  });

  testWidgets('holding still opens the tab picker, sliding and then waiting does not', (t) async {
    await run(t, () async {
      final g = await slide(t, 0, 0.3, steps: 5);
      await t.pump(const Duration(seconds: 1));
      expect(find.byType(MenuEditorPage), findsNothing);
      await g.up();
      await settle(t);
      await t.longPressAt(Offset(tab(t, 2), t.getCenter(bar).dy));
      await settle(t);
      expect(find.byType(MenuEditorPage), findsOneWidget);
    });
  });

  testWidgets('right to left, and with less motion', (t) async {
    t.view.physicalSize = const Size(411, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await pumpWithDb(
      t,
      (db, s) => Hub(
        db: db,
        settings: s,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: Directionality(textDirection: TextDirection.rtl, child: child!),
          ),
          home: const Shell(),
        ),
      ),
      (_) async {
        await settle(t);
        // The first tab is on the right.
        expect(mark(t), closeTo(tab(t, 4), 0.1));
        final g = await slide(t, 4, 2);
        expect(mark(t), closeTo(tab(t, 2), 0.1));
        expect(lit(t), 2);
        await g.up();
        await t.pump();
        expect(mark(t), closeTo(tab(t, 2), 0.1));
        expect(page(t), 2);
        await settle(t);
      },
    );
  });
}
