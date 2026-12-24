// Shopping: amounts, aisles, price comparison and things bought before.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/shopping/offers.dart';
import 'package:hub/apps/shopping/shelf_prices.dart' hide Size;
import 'package:hub/apps/shopping/shopping_model.dart';
import 'package:hub/apps/shopping/shopping_page.dart';

import 'flows_test.dart' show done, pumpPage, settle;
import 'shelf_prices_test.dart' show data;

void main() {
  test('the comma of an amount does not split an item', () {
    expect(parseShoppingInput('1,5l milk, eggs'), [('milk', '1,5l'), ('eggs', '')]);
    expect(parseShoppingInput('flour 2,5 kg,sugar'), [('flour', '2,5kg'), ('sugar', '')]);
    expect(parseShoppingInput('milk,2 eggs,3 lemons'), [('milk', ''), ('eggs', '2'), ('lemons', '3')]);
    expect(parseShoppingInput('500 gram mince'), [('mince', '500gram')]);
    expect(parseShoppingInput('2 grapes'), [('grapes', '2')]);
  });

  test('items go to the aisle of the thing itself', () {
    const want = {
      'chocolate': 'Snacks & frozen',
      'Apple juice': 'Drinks',
      'appelsap': 'Drinks',
      'tomato sauce': 'Pantry',
      'potato chips': 'Snacks & frozen',
      'chicken stock': 'Pantry',
      'eggplant': 'Fruit & veg',
      'radishes': 'Fruit & veg',
      'watermelon': 'Fruit & veg',
      'mushrooms': 'Fruit & veg',
      'slagroom': 'Dairy & eggs',
      'garlic bread': 'Bakery',
      'dish soap': 'Paper & cleaning',
      'paper towels': 'Paper & cleaning',
      'coffee pads': 'Drinks',
      'frozen spinach': 'Snacks & frozen',
      'olive oil': 'Pantry',
      'shower gel': 'Personal care',
    };
    expect({for (final k in want.keys) k: categorize(k)}, want);
    expect({...aisleOrder}, {for (final c in shopCategories) c.name, otherCategory});
  });

  test('an offer and a shelf price compare per kilo', () {
    const deal = Offer(store: 'Aldi', price: 1.60, product: 'Pasta 1 kg', unitPrice: 1.60, unit: 'kg');
    const shelf = [ShelfMatch('Jumbo', ShelfProduct('Pasta', 1.00, '500 g'), 2.00, 'kg')];
    expect(betterOf(deal, shelf)!.store, 'Aldi');
    const small = Offer(store: 'Aldi', price: 0.90, product: 'Pasta 250 g', unitPrice: 3.60, unit: 'kg');
    expect(betterOf(small, shelf)!.store, 'Jumbo');
  });

  test('all items are compared in one go, and no half file is left', () async {
    final dir = await Directory.systemTemp.createTemp('shelf');
    addTearDown(() => dir.delete(recursive: true));
    final found = await ShelfPrices.compareAll(
      ['melk', 'pasta', 'tofu'],
      dir: dir,
      client: MockClient((_) async => http.Response(data(), 200)),
    );
    expect(found['melk']!.map((m) => m.shop), ['Jumbo', 'Albert Heijn']);
    expect(found['pasta'], hasLength(1));
    expect(found['tofu'], isEmpty);
    expect(dir.listSync().map((f) => f.uri.pathSegments.last), ['shelf-prices.json']);
  });

  test('suggestions follow the last part typed and leave out what is on the list', () {
    final at = DateTime(2026, 12, 1);
    final usual = {'milk': ('Milk', 5, at), 'mint': ('Mint', 1, at), 'pasta': ('Pasta', 2, at)};
    expect(suggestItems(usual, '', const []), ['Milk', 'Pasta']);
    expect(suggestItems(usual, 'eggs, mi', const []), ['Milk', 'Mint']);
    expect(suggestItems(usual, 'eggs, mi', const ['milk ']), ['Mint']);
    expect(withoutLastPart('eggs, mi'), 'eggs, ');
    expect(withoutLastPart('mi'), '');
  });

  testWidgets('a thing bought twice is offered, and one tap adds it', (t) async {
    final db = await pumpPage(
      t,
      (const Size(360, 740), false, 2.0),
      () => const ShoppingPage(),
      demo: false,
      before: (s) async {
        await countUsualItems(s, ['Milk', 'Bread']);
        await countUsualItems(s, ['Milk']);
      },
    );
    await settle(t);
    expect(find.widgetWithText(ActionChip, 'Bread'), findsNothing);
    await t.tap(find.widgetWithText(ActionChip, 'Milk'));
    await settle(t);
    expect((await t.runAsync(() => db.watchShopping().first))!.single.category, 'Dairy & eggs');
    expect(find.widgetWithText(ActionChip, 'Milk'), findsNothing);
    expect(t.takeException(), isNull);
    await done(t, db);
  });

  testWidgets('words go back in the box when adding fails', (t) async {
    final db = await pumpPage(t, (const Size(412, 915), false, 1.0), () => const ShoppingPage(), demo: false);
    await t.runAsync(
      () => db.customStatement(
        "CREATE TRIGGER full BEFORE INSERT ON shopping_items WHEN NEW.name = 'tea' BEGIN SELECT RAISE(ABORT, 'full'); END",
      ),
    );
    await t.enterText(find.byType(TextField), 'milk, tea');
    await t.tap(find.byTooltip('Add to the list'));
    await settle(t);
    expect(find.text('milk, tea'), findsOneWidget);
    expect(await t.runAsync(() => db.select(db.shoppingItems).get()), isEmpty);
    await done(t, db);
  });

  testWidgets('shops stay in place while items are ticked', (t) async {
    final db = await pumpPage(t, (const Size(412, 915), false, 1.0), () => const ShoppingPage(), demo: false);
    for (final (n, s) in [('Milk', 'Lidl'), ('Tea', 'Lidl'), ('Rice', 'Aldi')]) {
      await t.runAsync(() => db.addShoppingItem(n, store: s, category: categorize(n)));
      await settle(t, 1);
    }
    double y(String s) => t.getTopLeft(find.text(s)).dy;
    expect(y('Lidl'), lessThan(y('Aldi')));
    await t.runAsync(() => db.updateShoppingItem(1, done: true));
    await settle(t);
    await t.runAsync(() => db.addShoppingItem('Oats', store: 'Aldi', category: 'Pantry'));
    await settle(t);
    // Now one is open at Lidl and two at Aldi.
    await t.runAsync(() => db.addShoppingItem('Jam', store: 'Lidl', category: 'Pantry'));
    await settle(t);
    await t.runAsync(() => db.updateShoppingItem(2, done: true));
    await settle(t);
    expect(y('Lidl'), lessThan(y('Aldi')));
    await done(t, db);
  });

  testWidgets('ended offers are not kept', (t) async {
    final db = await pumpPage(
      t,
      (const Size(412, 915), false, 1.0),
      () => const ShoppingPage(),
      demo: false,
      before: (s) async {
        await saveOffers(s, {
          'tea': Offer(store: 'Lidl', price: 1, product: 'Tea', until: DateTime(2026, 11, 30)),
          'jam': Offer(store: 'Lidl', price: 1, product: 'Jam', until: DateTime(2026, 12, 1)),
        }, now: DateTime(2026, 12, 1, 9));
        expect(offersNow(s).keys, ['jam']);
        expect(identical(offersNow(s), offersNow(s)), isTrue);
      },
    );
    await done(t, db);
  });
}
