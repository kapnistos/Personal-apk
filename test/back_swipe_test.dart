import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/motion.dart';
import 'package:hub/core/theme.dart';

/// Android's swipe back on a page that grew out of a card: it follows the finger, and goes back to its card or stays.
void main() {
  Future<void> back(WidgetTester tester, String method, [double? progress]) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/backgesture',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(
          method,
          progress == null
              ? null
              : {
                  'touchOffset': [5.0, 300.0],
                  'progress': progress,
                  'swipeEdge': 0,
                },
        ),
      ),
      (_) {},
    );
    await tester.pump();
  }

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark).copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 120,
              height: 120,
              child: Builder(
                builder: (context) => GestureDetector(
                  onTap: () => openFromCard<void>(context, (_) => const Scaffold(body: Text('Inside'))),
                  child: const Text('Card'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Card'));
    await tester.pumpAndSettle();
    expect(find.text('Inside'), findsOneWidget);
    // Covered, so not drawn.
    expect(find.text('Card'), findsNothing);
  }

  Rect page(WidgetTester tester) => tester.getRect(
    find.ancestor(of: find.text('Inside', skipOffstage: false), matching: find.byType(Scaffold)).first,
  );

  testWidgets('follows the finger, stays when the swipe is taken back, and leaves when it is not', (tester) async {
    await open(tester);
    final full = page(tester);
    await back(tester, 'startBackGesture', 0);
    await back(tester, 'updateBackGestureProgress', 1);
    final held = page(tester);
    expect(held.width, closeTo(full.width * 0.9, 1));
    expect(held.left, greaterThan(full.width - held.right), reason: 'it goes along with a finger from the left');
    expect(find.text('Card'), findsOneWidget, reason: 'what is behind shows');

    await back(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(page(tester), full);
    expect(find.text('Card'), findsNothing);

    await back(tester, 'startBackGesture', 0);
    await back(tester, 'updateBackGestureProgress', 0.8);
    final from = page(tester);
    await back(tester, 'commitBackGesture');
    await tester.pump(const Duration(milliseconds: 1));
    expect((page(tester).width - from.width).abs(), lessThan(12), reason: 'it goes on from where it was');
    await tester.pumpAndSettle();
    expect(find.text('Inside', skipOffstage: false), findsNothing);
    expect(find.text('Card'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
