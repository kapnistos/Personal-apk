import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/shopping/shopping_model.dart';
import 'package:hub/apps/shopping/shopping_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

ShoppingItem _item(
  int id,
  String name, {
  String quantity = '',
  String store = '',
  String category = '',
  bool done = false,
}) => ShoppingItem(
  id: id,
  name: name,
  quantity: quantity,
  store: store,
  category: category,
  done: done,
  createdAt: DateTime(2026, 12, 1),
);

void main() {
  group('formatShoppingList', () {
    test('returns empty string for empty list or when all items are done', () {
      expect(formatShoppingList(const []), '');
      expect(formatShoppingList([_item(1, 'Milk', quantity: '2L', done: true), _item(2, 'Apples', done: true)]), '');
    });

    test('groups unchecked items by aisle with quantities and skips done items', () {
      final result = formatShoppingList([
        _item(1, 'Milk', quantity: '2L'),
        _item(2, 'Apples'),
        _item(3, 'Bread', done: true),
        _item(4, 'Mystery widget', quantity: '1'),
        _item(5, 'Cheese', quantity: '200g'),
      ]);

      expect(
        result,
        'Fruit & veg\n'
        '- Apples\n\n'
        'Dairy & eggs\n'
        '- Milk (2L)\n'
        '- Cheese (200g)\n\n'
        'Other\n'
        '- Mystery widget (1)',
      );
    });

    test('omits parentheses when quantity is blank', () {
      final result = formatShoppingList([_item(1, 'Pasta', quantity: '   ')]);
      expect(result, 'Pantry\n- Pasta');
    });
  });

  group('ShoppingPage copy button', () {
    Future<AppDatabase> pumpPage(WidgetTester tester, {required Future<void> Function(AppDatabase db) seed}) async {
      final db = AppDatabase(NativeDatabase.memory());
      final settings = AppSettings(db);
      await tester.runAsync(() async {
        await settings.load();
        await seed(db);
      });
      await tester.pumpWidget(
        Hub(
          db: db,
          settings: settings,
          child: MaterialApp(theme: buildTheme(Brightness.light), home: const ShoppingPage()),
        ),
      );
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 150));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      await tester.pump(const Duration(milliseconds: 300));
      return db;
    }

    Future<void> closeDb(WidgetTester tester, AppDatabase db) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      await tester.runAsync(db.close);
    }

    testWidgets('copies formatted open items and shows confirmation SnackBar', (tester) async {
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final db = await pumpPage(
        tester,
        seed: (db) async {
          await db.addShoppingItem('Milk', quantity: '2L', category: categorize('Milk'));
          await db.addShoppingItem('Apples', category: categorize('Apples'));
          final boughtId = await db.addShoppingItem('Bread', category: categorize('Bread'));
          await db.updateShoppingItem(boughtId, done: true);
        },
      );

      final copyButton = find.byTooltip('Copy list');
      expect(copyButton, findsOneWidget);

      await tester.tap(copyButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        copied,
        'Fruit & veg\n'
        '- Apples\n\n'
        'Dairy & eggs\n'
        '- Milk (2L)',
      );
      expect(find.text('Shopping list copied'), findsOneWidget);

      await closeDb(tester, db);
    });

    testWidgets('shows Nothing left to buy when list has no open items', (tester) async {
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final db = await pumpPage(
        tester,
        seed: (db) async {
          final boughtId = await db.addShoppingItem('Bread', category: categorize('Bread'));
          await db.updateShoppingItem(boughtId, done: true);
        },
      );

      await tester.tap(find.byTooltip('Copy list'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(copied, isNull);
      expect(find.text('Nothing left to buy'), findsOneWidget);

      await closeDb(tester, db);
    });
  });
}
