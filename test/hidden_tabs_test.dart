import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';

/// A tab that is not open stays alive, but a changed setting only redraws it once it is shown again.
void main() {
  testWidgets('a hidden part catches up with the settings when it is shown', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    var builds = 0;
    final page = Builder(
      builder: (context) {
        builds++;
        return Text(context.settings.raw('x') ?? 'none', textDirection: TextDirection.ltr);
      },
    );
    Future<void> show(bool shown) => tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: HubWhenShown(shown: shown, child: page),
      ),
    );
    Future<void> set(String v) async {
      await tester.runAsync(() => settings.setRaw('x', v));
      await tester.pump();
    }

    await show(true);
    await set('a');
    expect(find.text('a'), findsOneWidget);
    expect(builds, 2);

    await show(false);
    await set('b');
    await set('c');
    expect(builds, 2, reason: 'nobody sees it');

    await show(true);
    expect(find.text('c'), findsOneWidget);
    expect(builds, 3);

    // Going away and coming back with nothing changed costs nothing.
    await show(false);
    await show(true);
    expect(builds, 3);
    await set('d');
    expect(find.text('d'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });
}
