import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/live_column.dart';
import 'package:hub/core/motion.dart';
import 'package:hub/core/press.dart';
import 'package:hub/core/sheet.dart';
import 'package:hub/core/theme.dart';

/// What moves can be caught, turned round and let go at any point, and goes on from where it is.
void main() {
  Widget app(Widget home, {bool still = false}) => MaterialApp(
    theme: buildTheme(Brightness.light).copyWith(platform: TargetPlatform.android),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: still),
      child: child!,
    ),
    home: home,
  );

  group('a sheet', () {
    final inside = find.byKey(const ValueKey('inside'));
    double top(WidgetTester t) => t.getTopLeft(inside).dy;

    Future<void> open(WidgetTester t, {bool still = false}) async {
      await t.pumpWidget(
        app(
          still: still,
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => const SizedBox(key: ValueKey('inside'), height: 300, width: double.infinity),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Open'));
      await t.pump();
    }

    testWidgets('is most of the way up early on, and leaves as fast', (t) async {
      await open(t);
      await t.pump(const Duration(milliseconds: 130));
      expect(top(t), lessThan(300 + 90));
      await t.pumpAndSettle();
      expect(top(t), 300);
      Navigator.of(t.element(inside)).pop();
      await t.pump();
      await t.pump(const Duration(milliseconds: 90));
      expect(top(t), greaterThan(300 + 150));
      await t.pumpAndSettle();
      expect(inside, findsNothing);
    });

    testWidgets('flicked a short way, it goes, at the speed of the finger', (t) async {
      await open(t);
      await t.pumpAndSettle();
      await t.fling(inside, const Offset(0, 50), 3000);
      final let = top(t);
      expect(let, lessThan(360));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(top(t) - let, greaterThan(60));
      await t.pumpAndSettle();
      expect(inside, findsNothing);
    });

    testWidgets('dragged a little and let go, it comes back without a jump', (t) async {
      await open(t);
      await t.pumpAndSettle();
      final g = await t.startGesture(t.getCenter(inside));
      for (var i = 0; i < 10; i++) {
        await g.moveBy(const Offset(0, 10));
        await t.pump(const Duration(milliseconds: 16));
      }
      await t.pump(const Duration(milliseconds: 200));
      final let = top(t);
      expect(let, greaterThan(370));
      await g.up();
      await t.pump();
      expect(top(t), closeTo(let, 1));
      await t.pump(const Duration(milliseconds: 16));
      expect(top(t), inExclusiveRange(310, let));
      await t.pumpAndSettle();
      expect(top(t), 300);
    });

    testWidgets('can be caught and closed while it still comes up', (t) async {
      await open(t);
      await t.pump(const Duration(milliseconds: 60));
      final at = top(t);
      expect(at, greaterThan(330));
      Navigator.of(t.element(inside)).pop();
      await t.pump();
      expect(top(t), closeTo(at, 1));
      await t.pumpAndSettle();
      expect(inside, findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('with less motion it fades in place', (t) async {
      await open(t, still: true);
      await t.pump(const Duration(milliseconds: 50));
      expect(top(t), 300);
      await t.pumpAndSettle();
      Navigator.of(t.element(inside)).pop();
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(top(t), 300);
      await t.pumpAndSettle();
      expect(inside, findsNothing);
    });
  });

  group('a page', () {
    double left(WidgetTester t) => t.getTopLeft(find.byKey(const ValueKey('page'))).dx;

    Future<void> open(WidgetTester t) async {
      await t.pumpWidget(app(const Scaffold(body: Text('Behind'))));
      final page = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(key: ValueKey('page'), body: Text('Page')),
      );
      Navigator.of(t.element(find.text('Behind'))).push(page);
      await t.pump();
    }

    testWidgets('turned round halfway, it goes back from there', (t) async {
      await open(t);
      await t.pump(const Duration(milliseconds: 60));
      final at = left(t);
      expect(at, inExclusiveRange(5, 155));
      Navigator.of(t.element(find.text('Page'))).pop();
      await t.pump();
      expect(left(t), closeTo(at, 1));
      await t.pumpAndSettle();
      expect(find.text('Page'), findsNothing);
    });

    testWidgets('follows a swipe back, which can be taken back or begun again', (t) async {
      Future<void> back(String method, [double? progress]) async {
        await t.binding.defaultBinaryMessenger.handlePlatformMessage(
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
        await t.pump();
      }

      double width() => t.getRect(find.byKey(const ValueKey('page'))).width;
      await open(t);
      await t.pumpAndSettle();
      expect(find.text('Behind'), findsNothing);
      await back('startBackGesture', 0);
      await back('updateBackGestureProgress', 1);
      expect(width(), closeTo(720, 1));
      expect(find.text('Behind'), findsOneWidget);
      await back('cancelBackGesture');
      await t.pump(const Duration(milliseconds: 60));
      final at = width();
      expect(at, inExclusiveRange(721, 799));
      // Again before it is back in its place: from there.
      await back('startBackGesture', 0);
      expect(width(), closeTo(at, 1));
      await back('cancelBackGesture');
      await t.pumpAndSettle();
      expect(width(), 800);
      expect(find.text('Behind'), findsNothing);
      await back('startBackGesture', 0.5);
      await back('commitBackGesture');
      await t.pumpAndSettle();
      expect(find.text('Page'), findsNothing);
      expect(find.text('Behind'), findsOneWidget);
    });
  });

  group('rows', () {
    Widget list(List<String> ids, {bool still = false}) => app(
      still: still,
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          child: LiveColumn(
            children: [for (final id in ids) SizedBox(key: ValueKey(id), height: 50, child: Text(id))],
          ),
        ),
      ),
    );
    double y(WidgetTester t, String id) => t.getTopLeft(find.text(id)).dy;

    testWidgets('are simply there at first, open up and close behind', (t) async {
      await t.pumpWidget(list(['a', 'b']));
      expect((y(t, 'a'), y(t, 'b')), (0, 50));
      expect(t.hasRunningAnimations, isFalse);

      await t.pumpWidget(list(['a', 'new', 'b']));
      expect(y(t, 'b'), 50);
      await t.pump(const Duration(milliseconds: 50));
      expect(y(t, 'b'), inExclusiveRange(55, 100));
      await t.pumpAndSettle();
      expect(y(t, 'b'), 100);

      await t.pumpWidget(list(['a', 'b']));
      await t.pump(const Duration(milliseconds: 50));
      final at = y(t, 'b');
      expect(at, inExclusiveRange(50, 95));
      // Brought back while it goes: from there.
      await t.pumpWidget(list(['a', 'new', 'b']));
      await t.pump();
      expect(y(t, 'b'), closeTo(at, 1));
      await t.pumpAndSettle();
      expect(y(t, 'b'), 100);
      await t.pumpWidget(list(['a', 'b']));
      await t.pumpAndSettle();
      expect(find.text('new'), findsNothing);
    });

    testWidgets('slide to a new order, and a flood or less motion changes at once', (t) async {
      await t.pumpWidget(list(['a', 'b']));
      await t.pumpWidget(list(['b', 'a']));
      expect(y(t, 'a'), 0);
      await t.pumpAndSettle();
      expect((y(t, 'b'), y(t, 'a')), (0, 50));
      final many = [for (var i = 0; i < 20; i++) 'n$i'];
      await t.pumpWidget(list([...many, 'a']));
      expect(y(t, 'a'), 1000);
      expect(find.text('b'), findsNothing);
      await t.pumpWidget(list(['a'], still: true));
      await t.pumpWidget(list(['c', 'a'], still: true));
      expect(y(t, 'a'), 50);
      await t.pumpWidget(list(['a'], still: true));
      expect((y(t, 'a'), find.text('c').evaluate().length), (0, 0));
    });

    testWidgets('in a card, one that was swiped away leaves nothing to close', (t) async {
      var ids = ['a', 'b', 'c'];
      late StateSetter set;
      await t.pumpWidget(
        app(
          Scaffold(
            body: StatefulBuilder(
              builder: (context, s) {
                set = s;
                return ListView(
                  children: [
                    GroupCard(
                      live: true,
                      children: [
                        for (final id in ids)
                          Dismissible(
                            key: ValueKey(id),
                            onDismissed: (_) => set(() => ids = [...ids]..remove(id)),
                            child: SizedBox(height: 50, width: double.infinity, child: Text(id)),
                          ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await t.drag(find.text('a'), const Offset(600, 0));
      await t.pumpAndSettle();
      expect(find.text('a'), findsNothing);
      expect(y(t, 'c') - y(t, 'b'), 51);
      expect(t.takeException(), isNull);
    });
  });

  testWidgets('the last row swiped away takes its group along', (t) async {
    var groups = {
      'Today': ['a'],
      'Later': ['b'],
    };
    late StateSetter set;
    await t.pumpWidget(
      app(
        Scaffold(
          body: StatefulBuilder(
            builder: (context, s) {
              set = s;
              return LiveColumn(
                children: [
                  for (final MapEntry(:key, :value) in groups.entries)
                    Column(
                      key: ValueKey(key),
                      children: [
                        Text(key),
                        GroupCard(
                          live: true,
                          children: [
                            for (final id in value)
                              Dismissible(
                                key: ValueKey(id),
                                onDismissed: (_) => set(() => groups = {...groups}..remove(key)),
                                child: SizedBox(height: 50, width: double.infinity, child: Text(id)),
                              ),
                          ],
                        ),
                      ],
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await t.drag(find.text('a'), const Offset(600, 0));
    await t.pumpAndSettle();
    expect(find.text('Today'), findsNothing);
    expect(t.getTopLeft(find.text('Later')).dy, 0);
    expect(t.takeException(), isNull);
  });

  testWidgets('a tick shows before it is saved, and goes by what is saved after that', (t) async {
    Widget tick(bool saved) => app(
      Ticked(
        value: saved,
        builder: (_, shown, ask) => GestureDetector(onTap: ask, child: Text(shown ? 'done' : 'open')),
      ),
    );
    await t.pumpWidget(tick(false));
    await t.tap(find.text('open'));
    await t.pump();
    expect(find.text('done'), findsOneWidget);
    await t.pumpWidget(tick(true));
    expect(find.text('done'), findsOneWidget);
    await t.pumpWidget(tick(false));
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('a mark that is sent elsewhere halfway keeps its place', (t) async {
    var at = 0.0;
    Widget mark(double to) => app(
      Glide(
        to: to,
        builder: (_, x, _) {
          at = x;
          return const SizedBox();
        },
      ),
    );
    await t.pumpWidget(mark(0));
    await t.pumpWidget(mark(3));
    await t.pump(const Duration(milliseconds: 80));
    final half = at;
    expect(half, inExclusiveRange(0.5, 2.9));
    await t.pumpWidget(mark(0));
    expect(at, closeTo(half, 0.01));
    // Still on its way there for a moment: it has to turn round.
    await t.pump(const Duration(milliseconds: 8));
    expect(at, greaterThan(half));
    await t.pumpAndSettle();
    expect(at, 0);
  });
}
